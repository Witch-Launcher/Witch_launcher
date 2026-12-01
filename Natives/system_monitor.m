#import "system_monitor.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach.h>
#import <mach/mach_host.h>
#import <mach/processor_info.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <math.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_var.h>
#import <net/if_dl.h>
#import <netdb.h>
#import <sys/socket.h>
#import <fcntl.h>
#import <poll.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import <stdio.h>
#import <time.h>

#pragma mark - Thermal sensors (IOHIDEventSystemClient)

// iOS publishes its thermal sensors as HID services (vendor usage page
// 0xff00, usage 5). The private IOHIDEventSystemClient API returns each
// reading as a kIOHIDEventTypeTemperature float in degrees Celsius; it is
// the same source used by Stats/asitop on Apple silicon and by iPhone
// sensor utilities. Only one HID event client may exist per process —
// creating a second client makes every reading come back as NaN — so the
// client below is a singleton.
//
// Sensor names are hardware data, not a stable taxonomy. Names seen in the
// wild include "PMU tdie*" (SoC die), "PMGR SOC Die Temp Sensor*",
// "SOC MTR Temp Sensor*", "ACC Temp Sensor*" and "gas gauge battery".
// "PMU tcal" is a fixed calibration constant, not a temperature, and
// unconnected channels report absurd values, so both are filtered out.

#define TM_HID_USAGE_PAGE 0xff00
#define TM_HID_USAGE_TEMPERATURE 5
#define TM_HID_EVENT_TYPE_TEMPERATURE 15
#define TM_HID_FIELD_TEMPERATURE (TM_HID_EVENT_TYPE_TEMPERATURE << 16)

typedef struct __IOHIDEventSystemClient *tm_IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *tm_IOHIDServiceClientRef;
typedef struct __IOHIDEvent *tm_IOHIDEventRef;

typedef tm_IOHIDEventSystemClientRef (*tm_HIDClientCreateFn)(CFAllocatorRef);
typedef int (*tm_HIDClientSetMatchingFn)(tm_IOHIDEventSystemClientRef, CFDictionaryRef);
typedef CFArrayRef (*tm_HIDClientCopyServicesFn)(tm_IOHIDEventSystemClientRef);
typedef CFTypeRef (*tm_HIDServiceCopyPropertyFn)(tm_IOHIDServiceClientRef, CFStringRef);
typedef tm_IOHIDEventRef (*tm_HIDServiceCopyEventFn)(tm_IOHIDServiceClientRef, int64_t, int32_t, int64_t);
typedef double (*tm_HIDEventGetFloatValueFn)(tm_IOHIDEventRef, int32_t);

static tm_HIDClientCreateFn tmHIDClientCreate;
static tm_HIDClientSetMatchingFn tmHIDClientSetMatching;
static tm_HIDClientCopyServicesFn tmHIDClientCopyServices;
static tm_HIDServiceCopyPropertyFn tmHIDServiceCopyProperty;
static tm_HIDServiceCopyEventFn tmHIDServiceCopyEvent;
static tm_HIDEventGetFloatValueFn tmHIDEventGetFloatValue;

static int tmHIDLoadState; // 0 = untried, 1 = available, -1 = unavailable
static tm_IOHIDEventSystemClientRef tmHIDClient;

static BOOL tmLoadHIDFunctions(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!ioKit) ioKit = RTLD_DEFAULT;
        tmHIDClientCreate = (tm_HIDClientCreateFn)dlsym(ioKit, "IOHIDEventSystemClientCreate");
        tmHIDClientSetMatching = (tm_HIDClientSetMatchingFn)dlsym(ioKit, "IOHIDEventSystemClientSetMatching");
        tmHIDClientCopyServices = (tm_HIDClientCopyServicesFn)dlsym(ioKit, "IOHIDEventSystemClientCopyServices");
        tmHIDServiceCopyProperty = (tm_HIDServiceCopyPropertyFn)dlsym(ioKit, "IOHIDServiceClientCopyProperty");
        tmHIDServiceCopyEvent = (tm_HIDServiceCopyEventFn)dlsym(ioKit, "IOHIDServiceClientCopyEvent");
        tmHIDEventGetFloatValue = (tm_HIDEventGetFloatValueFn)dlsym(ioKit, "IOHIDEventGetFloatValue");
        BOOL complete = tmHIDClientCreate && tmHIDClientSetMatching && tmHIDClientCopyServices &&
                        tmHIDServiceCopyProperty && tmHIDServiceCopyEvent && tmHIDEventGetFloatValue;
        tmHIDLoadState = complete ? 1 : -1;
    });
    return tmHIDLoadState > 0;
}

static tm_IOHIDEventSystemClientRef tmTemperatureHIDClient(void) {
    if (!tmLoadHIDFunctions()) return NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tmHIDClient = tmHIDClientCreate(kCFAllocatorDefault);
        if (!tmHIDClient) return;

        int page = TM_HID_USAGE_PAGE;
        int usage = TM_HID_USAGE_TEMPERATURE;
        CFNumberRef pageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
        CFNumberRef usageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
        if (pageNumber && usageNumber) {
            CFStringRef keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
            const void *values[2] = { pageNumber, usageNumber };
            CFDictionaryRef matching = CFDictionaryCreate(kCFAllocatorDefault, (const void **)keys,
                                                          values, 2, &kCFTypeDictionaryKeyCallBacks,
                                                          &kCFTypeDictionaryValueCallBacks);
            if (matching) {
                tmHIDClientSetMatching(tmHIDClient, matching);
                CFRelease(matching);
            }
        }
        if (pageNumber) CFRelease(pageNumber);
        if (usageNumber) CFRelease(usageNumber);
    });
    return tmHIDClient;
}

typedef NS_ENUM(NSInteger, tm_sensor_group_t) {
    tm_sensor_group_none = 0,
    tm_sensor_group_soc,
    tm_sensor_group_battery,
};

static tm_sensor_group_t tmSensorGroupForName(NSString *name) {
    NSString *lower = name.lowercaseString;
    if (lower.length == 0) return tm_sensor_group_none;
    // tcal is a calibration reference that never changes (e.g. 51.85 °C).
    if ([lower containsString:@"tcal"]) return tm_sensor_group_none;
    if ([lower containsString:@"gas gauge"] || [lower containsString:@"battery"]) {
        return tm_sensor_group_battery;
    }
    if ([lower containsString:@"tdie"] ||
        [lower containsString:@"soc die"] ||
        [lower containsString:@"soc mtr"] ||
        [lower containsString:@"acc temp"] ||
        [lower containsString:@"cpu"]) {
        return tm_sensor_group_soc;
    }
    return tm_sensor_group_none;
}

static BOOL tmReadHIDTemperature(tm_IOHIDServiceClientRef service, double *outCelsius) {
    if (!service || !outCelsius || !tmHIDServiceCopyEvent || !tmHIDEventGetFloatValue) return NO;
    tm_IOHIDEventRef event = tmHIDServiceCopyEvent(service, TM_HID_EVENT_TYPE_TEMPERATURE, 0, 0);
    if (!event) return NO;
    double value = tmHIDEventGetFloatValue(event, TM_HID_FIELD_TEMPERATURE);
    CFRelease(event);
    // Unconnected channels return NaN, ≤ 0, or absurd values such as −9199 °C.
    if (!isfinite(value) || value <= 0.0 || value >= 150.0) return NO;
    *outCelsius = value;
    return YES;
}

int tm_temperature_read(tm_temperature_t *out) {
    if (!out) return -1;
    out->celsius = -1.0;
    out->source = TM_TEMP_SOURCE_NONE;

    double socMax = -1.0;
    double batteryMax = -1.0;

    tm_IOHIDEventSystemClientRef client = tmTemperatureHIDClient();
    if (client && tmHIDClientCopyServices) {
        CFArrayRef services = tmHIDClientCopyServices(client);
        if (services) {
            CFIndex count = CFArrayGetCount(services);
            for (CFIndex i = 0; i < count; i++) {
                tm_IOHIDServiceClientRef service =
                    (tm_IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
                if (!service) continue;

                NSString *name = nil;
                CFTypeRef product = tmHIDServiceCopyProperty(service, CFSTR("Product"));
                if (product) {
                    if (CFGetTypeID(product) == CFStringGetTypeID()) {
                        name = (__bridge_transfer NSString *)product;
                    } else {
                        CFRelease(product);
                    }
                }

                tm_sensor_group_t group = tmSensorGroupForName(name);
                double celsius = 0.0;
                if (group != tm_sensor_group_none && tmReadHIDTemperature(service, &celsius)) {
                    if (group == tm_sensor_group_soc) {
                        socMax = MAX(socMax, celsius);
                    } else if (group == tm_sensor_group_battery) {
                        batteryMax = MAX(batteryMax, celsius);
                    }
                }
            }
            CFRelease(services);
        }
    }

    // A die sensor is the right number for a game overlay: it follows the
    // CPU/GPU load. Use the hottest one, matching what dedicated sensor
    // utilities report as the chip temperature.
    if (socMax > 0.0) {
        out->celsius = socMax;
        out->source = TM_TEMP_SOURCE_SOC;
        return 0;
    }

    // No SoC sensor on this device: fall back to the battery gauge. It does
    // not measure the chip, but it still reflects sustained heat, and it is
    // the only temperature an iPhone exposes on some models.
    double battery = MAX(batteryMax, tm_battery_temperature_celsius());
    if (battery > 0.0) {
        out->celsius = battery;
        out->source = TM_TEMP_SOURCE_BATTERY;
        return 0;
    }
    return -1;
}

int tm_temperature_available(void) {
    static int cachedAvailable = -1;
    if (cachedAvailable > 0) return 1;

    tm_temperature_t sample;
    if (tm_temperature_read(&sample) == 0) {
        cachedAvailable = 1;
        return 1;
    }
    // Do not cache a failure: sensors may not be published yet at launch.
    return 0;
}

static uint32_t *tmPrevTicks;
static size_t tmPrevTickCount;
static natural_t tmPrevCpuCount;

int tm_cpu_usage(tm_cpu_usage_t *out) {
    if (!out) return -1;

    natural_t cpuCount = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t infoCount = 0;
    // mach_host_self() creates a send right; without mach_port_deallocate it
    // leaks one port right per 1 Hz sample (PerfRecorder polls this).
    mach_port_t host = mach_host_self();
    kern_return_t kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO,
                                           &cpuCount, &info, &infoCount);
    mach_port_deallocate(mach_task_self(), host);
    if (kr != KERN_SUCCESS || cpuCount == 0 || info == NULL) {
        if (info) {
            vm_deallocate(mach_task_self(), (vm_address_t)info, infoCount * sizeof(integer_t));
        }
        return -1;
    }

    int n = MIN(cpuCount, TM_MAX_CORES);
    out->coreCount = n;
    out->total = 0;

    processor_cpu_load_info_t load = (processor_cpu_load_info_t)info;
    int stateCount = CPU_STATE_MAX;
    BOOL havePrev = (tmPrevTicks != NULL) && (tmPrevCpuCount == cpuCount) &&
                    (tmPrevTickCount == (size_t)cpuCount * (size_t)stateCount);

    for (int i = 0; i < n; i++) {
        int64_t user = load[i].cpu_ticks[CPU_STATE_USER];
        int64_t system = load[i].cpu_ticks[CPU_STATE_SYSTEM];
        int64_t nice = load[i].cpu_ticks[CPU_STATE_NICE];
        int64_t idle = load[i].cpu_ticks[CPU_STATE_IDLE];

        double totalTicks = (double)(user + system + nice + idle);
        if (havePrev && totalTicks > 0) {
            int64_t du = user - (int64_t)tmPrevTicks[i * stateCount + CPU_STATE_USER];
            int64_t ds = system - (int64_t)tmPrevTicks[i * stateCount + CPU_STATE_SYSTEM];
            int64_t dn = nice - (int64_t)tmPrevTicks[i * stateCount + CPU_STATE_NICE];
            int64_t di = idle - (int64_t)tmPrevTicks[i * stateCount + CPU_STATE_IDLE];
            int64_t dTotal = du + ds + dn + di;
            double pct = dTotal > 0 ? (double)(du + ds + dn) * 100.0 / (double)dTotal : 0.0;
            out->cores[i] = MAX(0.0, MIN(100.0, pct));
        } else {
            out->cores[i] = -1.0;
        }
        out->total += out->cores[i];
    }
    out->total = n > 0 ? out->total / n : 0.0;

    size_t ticksBytes = (size_t)cpuCount * (size_t)stateCount * sizeof(uint32_t);
    uint32_t *newTicks = malloc(ticksBytes);
    if (newTicks) {
        for (int i = 0; i < (int)cpuCount; i++) {
            for (int s = 0; s < stateCount; s++) {
                newTicks[i * stateCount + s] = load[i].cpu_ticks[s];
            }
        }
        free(tmPrevTicks);
        tmPrevTicks = newTicks;
        tmPrevTickCount = (size_t)cpuCount * (size_t)stateCount;
        tmPrevCpuCount = cpuCount;
    }

    vm_deallocate(mach_task_self(), (vm_address_t)info, infoCount * sizeof(integer_t));
    return 0;
}

double tm_cpu_usage_percent(void) {
    tm_cpu_usage_t usage;
    if (tm_cpu_usage(&usage) != 0) {
        return -1.0;
    }
    return usage.total;
}

double tm_gpu_usage_percent(void) {
    double usage = -1.0;

    io_iterator_t iterator = MACH_PORT_NULL;
    if (IOServiceGetMatchingServices(MACH_PORT_NULL, IOServiceMatching("IOGPU"), &iterator) != kIOReturnSuccess) {
        return -1.0;
    }

    for (io_registry_entry_t entry = IOIteratorNext(iterator); entry; entry = IOIteratorNext(iterator)) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, kNilOptions) == kIOReturnSuccess && props) {
            CFTypeRef perf = CFDictionaryGetValue(props, CFSTR("PerformanceStatistics"));
            if (perf && CFGetTypeID(perf) == CFDictionaryGetTypeID()) {
                CFTypeRef value = CFDictionaryGetValue((CFDictionaryRef)perf, CFSTR("Device Utilization %"));
                if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
                    CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &usage);
                }
            }
            CFRelease(props);
        }
        IOObjectRelease(entry);
        if (usage >= 0.0) {
            break;
        }
    }
    IOObjectRelease(iterator);

    if (usage < 0.0) {
        return -1.0;
    }
    return usage > 100.0 ? 100.0 : usage;
}

double tm_battery_temperature_celsius(void) {
    double celsius = -1.0;

    io_service_t service = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("AppleSmartBattery"));
    if (service == MACH_PORT_NULL) {
        return -1.0;
    }

    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, kNilOptions) == kIOReturnSuccess && props) {
        CFTypeRef value = CFDictionaryGetValue(props, CFSTR("Temperature"));
        if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
            int raw = 0;
            if (CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &raw)) {
                // Apple's PowerManagement source publishes this property in
                // centi-degrees Celsius on iOS. The old "raw > 500 means
                // centi, otherwise tenths" heuristic misread a normal pack
                // as ~298 °C (0.1 K) and then clamped it to 120 °C.
                double t = (double)raw / 100.0;
                if (t > -20.0 && t < 80.0) {
                    celsius = t;
                }
            }
        }
        CFRelease(props);
    }
    IOObjectRelease(service);

    return celsius;
}

double tm_battery_percent(void) {
    static BOOL monitoringEnabled = NO;
    if (!monitoringEnabled) {
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
        monitoringEnabled = YES;
    }
    float level = UIDevice.currentDevice.batteryLevel;
    if (level < 0.0f) {
        return -1.0;
    }
    return MIN(100.0, MAX(0.0, level * 100.0));
}

int tm_battery_is_charging(void) {
    static BOOL monitoringEnabled = NO;
    if (!monitoringEnabled) {
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
        monitoringEnabled = YES;
    }
    switch (UIDevice.currentDevice.batteryState) {
        case UIDeviceBatteryStateCharging:
        case UIDeviceBatteryStateFull:
            return 1;
        case UIDeviceBatteryStateUnplugged:
            return 0;
        default:
            return -1;
    }
}
static double tmMonotonicSeconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0.0;
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

static BOOL tmInterfaceCounts(NSString *name, unsigned int flags) {
    if (!(flags & IFF_UP) || (flags & IFF_LOOPBACK)) return NO;
    if (name.length == 0) return NO;
    if ([name hasPrefix:@"lo"] || [name hasPrefix:@"utun"] ||
        [name hasPrefix:@"ipsec"] || [name hasPrefix:@"awdl"] ||
        [name hasPrefix:@"llw"] || [name hasPrefix:@"bridge"]) {
        return NO;
    }
    return YES;
}

int tm_network_speed(tm_network_speed_t *out) {
    if (!out) return -1;
    out->download_bps = -1.0;
    out->upload_bps = -1.0;

    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return -1;

    uint64_t received = 0;
    uint64_t sent = 0;
    for (struct ifaddrs *ifa = interfaces; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK || !ifa->ifa_data) continue;
        NSString *name = ifa->ifa_name ? @(ifa->ifa_name) : @"";
        if (!tmInterfaceCounts(name, ifa->ifa_flags)) continue;
        struct if_data *data = (struct if_data *)ifa->ifa_data;
        received += data->ifi_ibytes;
        sent += data->ifi_obytes;
    }
    freeifaddrs(interfaces);

    static uint64_t previousReceived;
    static uint64_t previousSent;
    static double previousTime;
    static BOOL havePrevious;
    double now = tmMonotonicSeconds();
    if (!havePrevious || previousTime <= 0.0) {
        previousReceived = received;
        previousSent = sent;
        previousTime = now;
        havePrevious = YES;
        return -1;
    }

    double dt = now - previousTime;
    if (dt <= 0.0) return -1;
    uint64_t rxDelta = received >= previousReceived ? received - previousReceived : 0;
    uint64_t txDelta = sent >= previousSent ? sent - previousSent : 0;
    out->download_bps = (double)rxDelta / dt;
    out->upload_bps = (double)txDelta / dt;
    previousReceived = received;
    previousSent = sent;
    previousTime = now;
    return 0;
}

double tm_network_ping_ms(const char *host, int port, int timeout_ms) {
    if (!host || host[0] == '\0' || port <= 0 || port > 65535) return -1.0;
    if (timeout_ms <= 0) timeout_ms = 1000;

    char service[8];
    snprintf(service, sizeof(service), "%d", port);
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;

    struct addrinfo *results = NULL;
    if (getaddrinfo(host, service, &hints, &results) != 0 || !results) return -1.0;

    double best = -1.0;
    for (struct addrinfo *ai = results; ai; ai = ai->ai_next) {
        int fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) continue;

        int flags = fcntl(fd, F_GETFL, 0);
        if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        double started = tmMonotonicSeconds();
        int result = connect(fd, ai->ai_addr, ai->ai_addrlen);
        if (result != 0 && errno == EINPROGRESS) {
            struct pollfd pfd;
            pfd.fd = fd;
            pfd.events = POLLOUT;
            pfd.revents = 0;
            int ready = poll(&pfd, 1, timeout_ms);
            if (ready > 0) {
                int error = 0;
                socklen_t length = sizeof(error);
                if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) != 0 || error != 0) {
                    result = -1;
                } else {
                    result = 0;
                }
            } else {
                result = -1;
            }
        }

        if (result == 0) {
            double elapsed = (tmMonotonicSeconds() - started) * 1000.0;
            if (elapsed >= 0.0 && (best < 0.0 || elapsed < best)) best = elapsed;
        }
        close(fd);

        struct addrinfo *next = ai->ai_next;
        if (best >= 0.0 || !next) break;
    }

    freeaddrinfo(results);
    return best;
}

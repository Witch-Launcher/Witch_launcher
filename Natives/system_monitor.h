#ifndef SYSTEM_MONITOR_H
#define SYSTEM_MONITOR_H

#include <stdint.h>

#define TM_MAX_CORES 24

typedef struct {
    double total;                  // average CPU usage across cores, 0-100
    double cores[TM_MAX_CORES];    // per-core usage, 0-100
    int coreCount;                 // number of usable values in cores[]
} tm_cpu_usage_t;

// Origin of a temperature reading. SoC sensors react to game load; the
// battery gauge is a fallback for devices without readable die sensors.
typedef enum {
    TM_TEMP_SOURCE_NONE = 0,
    TM_TEMP_SOURCE_SOC = 1,
    TM_TEMP_SOURCE_BATTERY = 2,
} tm_temp_source_t;

typedef struct {
    double celsius;
    tm_temp_source_t source;
} tm_temperature_t;

// Samples CPU usage. Returns 0 on success, -1 on failure.
// Must be called a second time (a few hundred ms apart) for real values;
// the first call reports -1 (no data yet).
int tm_cpu_usage(tm_cpu_usage_t *out);

// Convenience wrapper returning the average usage (0-100), or -1 on failure.
double tm_cpu_usage_percent(void);

// Samples GPU utilization via IOKit IOGPU "Device Utilization %".
// Returns 0-100, or -1 when unavailable (unsupported device or GPU idle
// without a statistics entry).
double tm_gpu_usage_percent(void);

// Reads the best temperature the device exposes. SoC die sensors
// (PMU tdie*, PMGR SOC Die, ACC Temp) are preferred because they follow
// game load; the battery gauge is used when no SoC sensor can be read.
// Values are in degrees Celsius. Returns 0 on success, -1 when no sensor
// is available. One HID event client is created per process and reused.
int tm_temperature_read(tm_temperature_t *out);

// Probes for any usable temperature sensor. Returns 1 when temperature
// reporting is supported on this device, 0 otherwise. Successful probes are
// cached; failures are retried on the next call because sensors can take a
// moment to publish after launch.
int tm_temperature_available(void);

// Battery temperature only, via IOKit AppleSmartBattery "Temperature".
// Returns degrees Celsius, or -1 when unavailable. Kept separate from
// tm_temperature_read for the performance recorder's "battery temp" metric.
double tm_battery_temperature_celsius(void);

// Samples battery charge level via UIDevice. Returns 0-100, or -1 when
// unavailable.
double tm_battery_percent(void);

// Returns 1 if the device is currently charging (plugged in),
// 0 if unplugged, or -1 if battery state is unknown.
int tm_battery_is_charging(void);

typedef struct {
    double download_bps;
    double upload_bps;
} tm_network_speed_t;

// Samples aggregate non-loopback link throughput. The first call only
// establishes a baseline and returns -1; later calls return 0.
int tm_network_speed(tm_network_speed_t *out);

// Measures TCP connect latency to host:port. This is a network reachability
// RTT, not an ICMP echo (iOS does not expose raw ICMP without privileges).
// The caller should run this off the main thread because DNS and connect can
// block. Returns milliseconds, or -1 on failure/timeout.
double tm_network_ping_ms(const char *host, int port, int timeout_ms);

#endif

//
//  WitchRamDonor.m
//  Witch
//
//  The design follows MeloNX's RamDonor (GPLv3): a private AR viewer
//  extension exposes a C XPC endpoint, allocates purgeable pages, and returns
//  xpc_shmem objects. The host maps those objects over HotSpot's reserved
//  heap, then kills the extension processes. See
//  https://github.com/sojubada/MeloNX for the original implementation.
//

#import "WitchRamDonor.h"
#import "WitchRamDonorProtocol.h"

#import <mach/mach.h>
#import <mach/vm_inherit.h>
#import <os/proc.h>
#import <signal.h>
#import <stdlib.h>
#import <string.h>
#import <xpc/xpc.h>

extern kern_return_t mach_vm_allocate(vm_map_t target, mach_vm_address_t *address,
                                      mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address,
                                        mach_vm_size_t size);
extern kern_return_t mach_vm_remap(vm_map_t target, mach_vm_address_t *address,
                                   mach_vm_size_t size, mach_vm_offset_t mask, int flags,
                                   vm_map_t source, mach_vm_address_t sourceAddress,
                                   boolean_t copy, vm_prot_t *currentProtection,
                                   vm_prot_t *maxProtection, vm_inherit_t inheritance);

#ifndef VM_FLAGS_OVERWRITE
#define VM_FLAGS_OVERWRITE 0x4000
#endif

const uint64_t WitchRamDonorDefaultChunkSize = WitchRamDonorChunkSize;

@interface NSExtension : NSObject
@property (nonatomic, strong, readwrite) NSArray *preferredLanguages;
+ (instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *))callback;
- (int)pidForRequestIdentifier:(NSUUID *)identifier;
- (void)_kill:(int)signal;
- (void)setRequestCancellationBlock:(void (^)(NSUUID *uuid, NSError *error))callback;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *uuid))callback;
- (void)cancelRequestWithError:(NSError *)error;
@end

@interface WitchRamDonorChunk : NSObject
@property (nonatomic, strong) xpc_object_t shmem;
@property (nonatomic) uint64_t length;
@end

@implementation WitchRamDonorChunk
@end

@interface WitchRamDonorSlot : NSObject
@property (nonatomic, strong) xpc_connection_t connection;
@property (nonatomic) uint64_t remaining;
@property (nonatomic) BOOL failed;
@end

@implementation WitchRamDonorSlot
@end

@interface WitchRamDonor : NSObject
@property (nonatomic, strong) xpc_connection_t listener;
@property (nonatomic, strong) NSMutableArray<NSExtension *> *extensions;
@property (nonatomic, strong) NSMutableArray<xpc_connection_t> *connections;
@property (nonatomic, strong) NSMutableArray<WitchRamDonorChunk *> *chunks;
@property (nonatomic, strong) dispatch_semaphore_t connected;
@property (nonatomic) NSUInteger nextDonor;
@property (nonatomic) uint64_t preparedBytes;
@property (nonatomic) BOOL killAfterMapping;
@property (nonatomic, copy) NSString *lastError;
@end

@implementation WitchRamDonor

static WitchRamDonor *WitchSharedDonor;

+ (WitchRamDonor *)shared
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        WitchSharedDonor = [WitchRamDonor new];
    });
    return WitchSharedDonor;
}

- (instancetype)init
{
    self = [super init];
    _extensions = [NSMutableArray array];
    _connections = [NSMutableArray array];
    _chunks = [NSMutableArray array];
    _connected = dispatch_semaphore_create(0);
    _killAfterMapping = YES;
    _listener = xpc_connection_create(NULL, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));

    __weak typeof(self) weakSelf = self;
    xpc_connection_set_event_handler(_listener, ^(xpc_object_t event) {
        if (xpc_get_type(event) != XPC_TYPE_CONNECTION) {
            return;
        }
        [weakSelf acceptConnection:(xpc_connection_t)event];
    });
    xpc_connection_resume(_listener);
    return self;
}

#pragma mark - Donor discovery and startup

+ (NSString *)donorBundleIdentifier
{
    static NSString *identifier;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSURL *> *directories = [NSMutableArray array];
        NSURL *builtIn = NSBundle.mainBundle.builtInPlugInsURL;
        if (builtIn) {
            [directories addObject:builtIn];
        }
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if (bundlePath.length) {
            NSURL *fallback = [NSURL fileURLWithPath:
                [bundlePath stringByAppendingPathComponent:@"PlugIns"] isDirectory:YES];
            if (![directories containsObject:fallback]) {
                [directories addObject:fallback];
            }
        }

        NSMutableArray<NSString *> *found = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (NSURL *directory in directories) {
            NSArray<NSURL *> *contents =
                [NSFileManager.defaultManager contentsOfDirectoryAtURL:directory
                                            includingPropertiesForKeys:nil
                                                               options:0
                                                                 error:nil];
            for (NSURL *url in contents) {
                if (![url.pathExtension isEqualToString:@"appex"]) {
                    continue;
                }
                NSBundle *bundle = [NSBundle bundleWithURL:url];
                NSString *bundleIdentifier = bundle.bundleIdentifier ?: url.lastPathComponent;
                NSString *principal = bundle.infoDictionary[@"NSExtension"][@"NSExtensionPrincipalClass"];
                if (![seen containsObject:bundleIdentifier]) {
                    [seen addObject:bundleIdentifier];
                    [found addObject:bundleIdentifier];
                }
                if (!identifier && [principal isEqualToString:@"WitchRamDonorHandler"]) {
                    identifier = bundle.bundleIdentifier;
                }
            }
        }
        NSLog(identifier ? @"[RamDonor] Donor extension is %@"
                         : @"[RamDonor] No donor extension in PlugIns, found: %@",
              identifier ?: (found.count ? [found componentsJoinedByString:@", "] : @"nothing"));
    });
    return identifier;
}

- (BOOL)startOneDonorWithTimeout:(NSTimeInterval)timeout
{
    NSString *identifier = WitchRamDonor.donorBundleIdentifier;
    if (!identifier) {
        self.lastError = @"The RAM donor helper is missing from this build";
        NSLog(@"[RamDonor] %@", self.lastError);
        return NO;
    }

    NSError *error = nil;
    NSExtension *extension = [NSExtension extensionWithIdentifier:identifier error:&error];
    if (!extension) {
        self.lastError = [NSString stringWithFormat:@"Could not load %@: %@",
                          identifier, error.localizedDescription];
        NSLog(@"[RamDonor] %@", self.lastError);
        return NO;
    }

    extension.preferredLanguages = @[];
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{@"endpoint": WitchRamDonorWrapEndpoint(xpc_endpoint_create(self.listener))};

    [extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *cancelError) {
        NSLog(@"[RamDonor] Donor request cancelled: %@", cancelError);
    }];

    const NSUInteger before = self.liveDonorCount;
    __block BOOL started = NO;
    __block NSUUID *requestIdentifier = nil;
    dispatch_semaphore_t spawned = dispatch_semaphore_create(0);

    [extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *uuid) {
        requestIdentifier = uuid;
        started = uuid != nil;
        dispatch_semaphore_signal(spawned);
    }];

    if (dispatch_semaphore_wait(spawned,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) != 0 || !started) {
        self.lastError = @"The donor extension request was rejected";
        NSLog(@"[RamDonor] %@", self.lastError);
        [extension _kill:SIGKILL];
        return NO;
    }

    NSLog(@"[RamDonor] Donor spawned, pid %d, waiting for handshake",
          [extension pidForRequestIdentifier:requestIdentifier]);

    const NSTimeInterval deadline = NSDate.timeIntervalSinceReferenceDate + timeout;
    while (self.liveDonorCount <= before) {
        const NSTimeInterval remaining = deadline - NSDate.timeIntervalSinceReferenceDate;
        if (remaining <= 0) {
            self.lastError = @"The donor spawned, but its XPC handshake timed out";
            NSLog(@"[RamDonor] %@", self.lastError);
            [extension _kill:SIGKILL];
            return NO;
        }
        dispatch_semaphore_wait(self.connected,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)));
    }

    @synchronized (self) {
        [self.extensions addObject:extension];
    }
    return YES;
}

- (void)acceptConnection:(xpc_connection_t)connection
{
    __weak typeof(self) weakSelf = self;
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR) {
            [weakSelf forgetConnection:connection];
        }
    });
    xpc_connection_resume(connection);

    @synchronized (self) {
        [self.connections addObject:connection];
    }
    dispatch_semaphore_signal(self.connected);
}

- (void)forgetConnection:(xpc_connection_t)connection
{
    @synchronized (self) {
        [self.connections removeObjectIdenticalTo:connection];
    }
    NSLog(@"[RamDonor] A donor went away, %lu left",
          (unsigned long)self.liveDonorCount);
}

- (NSUInteger)liveDonorCount
{
    @synchronized (self) {
        return self.connections.count;
    }
}

#pragma mark - Donor RPC

- (xpc_object_t)send:(const char *)op
                  to:(xpc_connection_t)donor
                size:(uint64_t)size
             timeout:(NSTimeInterval)timeout
{
    xpc_object_t request = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(request, WitchRamDonorKeyOp, op);
    if (size) {
        xpc_dictionary_set_uint64(request, WitchRamDonorKeySize, size);
    }

    __block xpc_object_t answer = nil;
    dispatch_semaphore_t replied = dispatch_semaphore_create(0);
    xpc_connection_send_message_with_reply(donor, request,
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(xpc_object_t reply) {
            if (xpc_get_type(reply) == XPC_TYPE_DICTIONARY) {
                answer = reply;
            }
            dispatch_semaphore_signal(replied);
        });

    if (dispatch_semaphore_wait(replied,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) != 0) {
        return nil;
    }
    return answer;
}

- (WitchRamDonorSlot *)slotForLength:(uint64_t)length
                               slots:(NSMutableArray<WitchRamDonorSlot *> *)slots
{
    for (NSUInteger i = 0; i < slots.count; i++) {
        WitchRamDonorSlot *slot = slots[self.nextDonor++ % slots.count];
        if (!slot.failed && slot.remaining >= length) {
            return slot;
        }
    }

    if (slots.count >= 8) {
        return nil;
    }

    if (![self startOneDonorWithTimeout:10.0]) {
        return nil;
    }

    xpc_connection_t connection = nil;
    @synchronized (self) {
        NSMutableArray<xpc_connection_t> *spare = [self.connections mutableCopy];
        for (WitchRamDonorSlot *slot in slots) {
            [spare removeObjectIdenticalTo:slot.connection];
        }
        connection = spare.firstObject;
    }
    if (!connection) {
        return nil;
    }

    WitchRamDonorSlot *slot = [WitchRamDonorSlot new];
    slot.connection = connection;
    slot.remaining = UINT64_MAX;
    [slots addObject:slot];
    return slot;
}

- (WitchRamDonorChunk *)createChunkOfLength:(uint64_t)length
                                    fromSlot:(WitchRamDonorSlot *)slot
{
    xpc_object_t reply = [self send:WitchRamDonorOpCreate to:slot.connection
                               size:length timeout:30.0];
    if (!reply) {
        self.lastError = [NSString stringWithFormat:@"A donor did not answer while asking for %llu MB",
                          length / (1024 * 1024)];
        NSLog(@"[RamDonor] %@", self.lastError);
        slot.failed = YES;
        return nil;
    }

    const char *donorError = xpc_dictionary_get_string(reply, WitchRamDonorKeyError);
    if (donorError) {
        self.lastError = [NSString stringWithFormat:@"Donor could not supply %llu MB: %s",
                          length / (1024 * 1024), donorError];
        NSLog(@"[RamDonor] %@", self.lastError);
        slot.failed = YES;
        return nil;
    }

    xpc_object_t shmem = xpc_dictionary_get_value(reply, WitchRamDonorKeyShmem);
    if (!shmem || xpc_get_type(shmem) != XPC_TYPE_SHMEM) {
        self.lastError = @"A donor reply carried no shared memory";
        NSLog(@"[RamDonor] %@", self.lastError);
        slot.failed = YES;
        return nil;
    }

    WitchRamDonorChunk *chunk = [WitchRamDonorChunk new];
    chunk.shmem = shmem;
    chunk.length = length;
    slot.remaining -= length;
    return chunk;
}

#pragma mark - Public entry points

- (BOOL)prepareBytes:(uint64_t)bytes
{
    if (bytes == 0) {
        return NO;
    }

    NSLog(@"[RamDonor] Preparing %llu MB for %@ (PlugIns: %@)",
          bytes / (1024 * 1024),
          NSBundle.mainBundle.bundlePath,
          NSBundle.mainBundle.builtInPlugInsURL.path ?: @"nil");

    // LiveContainer only forwards NSExtension requests when the guest app was
    // launched with helper processes enabled. Fail before spawning so the
    // caller reports the setting instead of a generic spawn timeout.
    if (WitchRamDonorIsRunningInLiveContainer() &&
        WitchRamDonorLiveContainerHelperSupportKnown() &&
        !WitchRamDonorLiveContainerHelperSupportEnabled()) {
        self.lastError = @"LiveContainer: enable helper processes for Witch to use the RAM donation helper";
        NSLog(@"[RamDonor] %@", self.lastError);
        return NO;
    }

    @synchronized (self) {
        if (self.preparedBytes >= bytes) {
            return YES;
        }
        [self releasePreparedLocked];
        [self killDonorsLocked];
        self.lastError = nil;
    }

    // Do not hold @synchronized(self) while waiting for donor connections:
    // acceptConnection: runs on the XPC queue and needs the same lock to
    // publish the connection that signals `connected`.
    NSMutableArray<WitchRamDonorSlot *> *slots = [NSMutableArray array];
    NSMutableArray<WitchRamDonorChunk *> *chunks = [NSMutableArray array];
    uint64_t total = 0;

    while (total < bytes) {
        const uint64_t length = MIN(WitchRamDonorChunkSize, bytes - total);
        WitchRamDonorSlot *slot = [self slotForLength:length slots:slots];
        if (!slot) {
            @synchronized (self) {
                NSString *cause = self.lastError;
                self.lastError = cause.length
                    ? [NSString stringWithFormat:
                        @"Only %llu MB of the requested %llu MB could be prepared: %@",
                        total / (1024 * 1024), bytes / (1024 * 1024), cause]
                    : [NSString stringWithFormat:
                        @"Only %llu MB of the requested %llu MB could be prepared",
                        total / (1024 * 1024), bytes / (1024 * 1024)];
                NSLog(@"[RamDonor] %@", self.lastError);
            }
            break;
        }

        WitchRamDonorChunk *chunk = [self createChunkOfLength:length fromSlot:slot];
        if (!chunk) {
            continue;
        }
        [chunks addObject:chunk];
        total += length;
    }

    if (total < bytes) {
        [chunks removeAllObjects];
        [self killDonors];
        return NO;
    }

    @synchronized (self) {
        self.chunks = chunks;
        self.preparedBytes = total;
        self.lastError = nil;
        NSLog(@"[RamDonor] Prepared %llu MB across %lu donor(s)",
              total / (1024 * 1024), (unsigned long)self.liveDonorCount);
    }
    return YES;
}

- (void)releasePreparedLocked
{
    [self.chunks removeAllObjects];
    self.preparedBytes = 0;
}

- (BOOL)overlayAt:(uintptr_t)address length:(uint64_t)length
{
    @synchronized (self) {
        if (address == 0 || length == 0 || length > self.preparedBytes || self.chunks.count == 0) {
            self.lastError = @"No prepared donation can cover this reservation";
            return NO;
        }

        uint64_t offset = 0;
        for (WitchRamDonorChunk *chunk in self.chunks) {
            if (offset >= length) {
                break;
            }
            const uint64_t want = MIN(chunk.length, length - offset);
            void *scratch = NULL;
            size_t mapped = xpc_shmem_map(chunk.shmem, &scratch);
            if (!scratch || mapped < want) {
                self.lastError = [NSString stringWithFormat:
                    @"xpc_shmem_map returned %zu of %llu bytes", mapped, want];
                NSLog(@"[RamDonor] %@", self.lastError);
                if (scratch) {
                    mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)scratch, mapped);
                }
                return NO;
            }

            mach_vm_address_t destination = (mach_vm_address_t)(address + offset);
            vm_prot_t current = VM_PROT_NONE;
            vm_prot_t maximum = VM_PROT_NONE;
            kern_return_t kr = mach_vm_remap(mach_task_self(), &destination, want, 0,
                                             VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE,
                                             mach_task_self(), (mach_vm_address_t)scratch,
                                             false, &current, &maximum, VM_INHERIT_NONE);
            mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)scratch, mapped);

            if (kr != KERN_SUCCESS) {
                self.lastError = [NSString stringWithFormat:
                    @"Could not remap a donated chunk: %s", mach_error_string(kr)];
                NSLog(@"[RamDonor] %@", self.lastError);
                return NO;
            }
            offset += want;
        }

        NSLog(@"[RamDonor] Remapped %llu MB over 0x%llx",
              offset / (1024 * 1024), (unsigned long long)address);
        if (self.killAfterMapping) {
            // XNU charges the pages to the donor-owned VM object until the
            // donor dies. Kill it only after the host has remapped every
            // chunk, so the donation no longer counts against the app or the
            // donor extension for Jetsam purposes.
            [self killDonorsLocked];
        }
        return offset > 0;
    }
}

- (void)killDonorsLocked
{
    NSArray<NSExtension *> *extensions = [self.extensions copy];
    [self.extensions removeAllObjects];

    for (NSExtension *extension in extensions) {
        [extension _kill:SIGKILL];
    }
    @synchronized (self) {
        [self.connections removeAllObjects];
    }

    if (extensions.count) {
        NSLog(@"[RamDonor] Killed %lu donor(s)", (unsigned long)extensions.count);
    }
}

- (void)releasePrepared
{
    @synchronized (self) {
        [self releasePreparedLocked];
    }
}

- (void)killDonors
{
    @synchronized (self) {
        [self killDonorsLocked];
    }
}

- (void)shutdown
{
    @synchronized (self) {
        [self releasePreparedLocked];
        [self killDonorsLocked];
    }
    xpc_connection_cancel(self.listener);
}

- (NSString *)statusText
{
    @synchronized (self) {
        return [NSString stringWithFormat:@"%llu MB prepared, %lu donor(s)%@",
                self.preparedBytes / (1024 * 1024),
                (unsigned long)self.liveDonorCount,
                self.lastError.length ? [NSString stringWithFormat:@": %@", self.lastError] : @""];
    }
}

@end

#pragma mark - C API

BOOL WitchRamDonorPrepare(uint64_t bytes)
{
    return [[WitchRamDonor shared] prepareBytes:bytes];
}

void WitchRamDonorReleasePrepared(void)
{
    [[WitchRamDonor shared] releasePrepared];
}

BOOL WitchRamDonorOverlayAt(uintptr_t address, uint64_t length)
{
    return [[WitchRamDonor shared] overlayAt:address length:length];
}

void WitchRamDonorKillDonors(void)
{
    [[WitchRamDonor shared] killDonors];
}

void WitchRamDonorSetKillAfterMapping(BOOL killAfterMapping)
{
    [WitchRamDonor shared].killAfterMapping = killAfterMapping;
}

uint64_t WitchRamDonorPreparedBytes(void)
{
    return [WitchRamDonor shared].preparedBytes;
}

NSUInteger WitchRamDonorLiveCount(void)
{
    return [[WitchRamDonor shared] liveDonorCount];
}

BOOL WitchRamDonorHasPreparedMemory(void)
{
    return [WitchRamDonor shared].preparedBytes > 0;
}

BOOL WitchRamDonorIsAvailable(void)
{
    return [WitchRamDonor donorBundleIdentifier] != nil;
}

static NSString *WitchLiveContainerAppInfoPath(void)
{
    NSString *bundlePath = NSBundle.mainBundle.bundlePath;
    if (bundlePath.length == 0) {
        return nil;
    }
    NSString *path = [bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"];
    return [NSFileManager.defaultManager fileExistsAtPath:path] ? path : nil;
}

BOOL WitchRamDonorIsRunningInLiveContainer(void)
{
    const char *home = getenv("LC_HOME_PATH");
    if (home && home[0]) {
        return YES;
    }
    if ([NSBundle.mainBundle.bundlePath containsString:@"LiveContainer"]) {
        return YES;
    }
    return WitchLiveContainerAppInfoPath() != nil;
}

BOOL WitchRamDonorLiveContainerHelperSupportKnown(void)
{
    return WitchLiveContainerAppInfoPath() != nil;
}

BOOL WitchRamDonorLiveContainerHelperSupportEnabled(void)
{
    NSString *path = WitchLiveContainerAppInfoPath();
    if (!path) {
        return NO;
    }
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:path];
    return [info[@"helperProcessesSupport"] boolValue];
}

NSString *WitchRamDonorStatusText(void)
{
    return [[WitchRamDonor shared] statusText];
}

NSString *WitchRamDonorLastError(void)
{
    return [WitchRamDonor shared].lastError;
}

void WitchRamDonorShutdown(void)
{
    [[WitchRamDonor shared] shutdown];
}

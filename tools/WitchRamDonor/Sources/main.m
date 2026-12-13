//
//  main.m
//  WitchRamDonor
//
//  The donor half of Witch's RAM donation. It never maps memory into Witch;
//  it only allocates purgeable pages and hands their xpc_shmem objects back.
//  The host kills this process after it has remapped the chunks.
//

@import Foundation;

#import <mach/mach.h>
#import <objc/runtime.h>
#import <os/proc.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <xpc/xpc.h>

#import "WitchRamDonorProtocol.h"

extern kern_return_t mach_vm_allocate(vm_map_t target, mach_vm_address_t *address,
                                      mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address,
                                        mach_vm_size_t size);

#ifndef VM_FLAGS_PURGABLE
#define VM_FLAGS_PURGABLE 0x2
#endif

static NSMutableArray<NSValue *> *gRegions;

static void WitchReleaseRegions(void)
{
    for (NSUInteger i = 0; i + 1 < gRegions.count; i += 2) {
        const mach_vm_address_t base = (mach_vm_address_t)(uintptr_t)gRegions[i].pointerValue;
        const mach_vm_size_t size = (mach_vm_size_t)(uintptr_t)gRegions[i + 1].pointerValue;
        mach_vm_deallocate(mach_task_self(), base, size);
    }
    [gRegions removeAllObjects];
}

static xpc_object_t WitchCreateRegion(uint64_t size, NSString **error)
{
    if (size == 0) {
        *error = @"Refusing to create a zero sized region";
        return nil;
    }

    mach_vm_address_t address = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &address, size,
                                        VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE);
    if (kr != KERN_SUCCESS) {
        *error = [NSString stringWithFormat:@"mach_vm_allocate failed: %s",
                  mach_error_string(kr)];
        return nil;
    }

    xpc_object_t shmem = xpc_shmem_create((void *)address, (size_t)size);
    if (!shmem) {
        mach_vm_deallocate(mach_task_self(), address, size);
        *error = @"xpc_shmem_create returned NULL";
        return nil;
    }

    gRegions = gRegions ?: [NSMutableArray array];
    [gRegions addObject:[NSValue valueWithPointer:(void *)(uintptr_t)address]];
    [gRegions addObject:[NSValue valueWithPointer:(void *)(uintptr_t)size]];
    return shmem;
}

static uint64_t WitchMemoryFootprint(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
        return 0;
    }
    return (uint64_t)info.phys_footprint;
}

static void WitchHandleMessage(xpc_connection_t channel, xpc_object_t message)
{
    if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) {
        return;
    }

    const char *op = xpc_dictionary_get_string(message, WitchRamDonorKeyOp);
    if (!op) {
        return;
    }

    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (!reply) {
        return;
    }

    if (strcmp(op, WitchRamDonorOpCreate) == 0) {
        NSString *error = nil;
        xpc_object_t shmem = WitchCreateRegion(
            xpc_dictionary_get_uint64(message, WitchRamDonorKeySize), &error);
        if (shmem) {
            xpc_dictionary_set_value(reply, WitchRamDonorKeyShmem, shmem);
        } else {
            xpc_dictionary_set_string(reply, WitchRamDonorKeyError, error.UTF8String);
            NSLog(@"[RamDonor] Could not create a region: %@", error);
        }
    } else if (strcmp(op, WitchRamDonorOpRelease) == 0) {
        WitchReleaseRegions();
    } else if (strcmp(op, WitchRamDonorOpAvailable) == 0) {
        xpc_dictionary_set_uint64(reply, WitchRamDonorKeyAvailable,
                                  (uint64_t)os_proc_available_memory());
    } else if (strcmp(op, WitchRamDonorOpPhysMem) == 0) {
        xpc_dictionary_set_uint64(reply, WitchRamDonorKeyPhysMem, WitchMemoryFootprint());
    } else {
        xpc_dictionary_set_string(reply, WitchRamDonorKeyError, "Unknown operation");
    }

    xpc_connection_send_message(channel, reply);
}

static void WitchDoNothing(void) {}

__attribute__((constructor))
static void WitchAllowEndpointDecoding(void)
{
    Class decoder = NSClassFromString(@"NSXPCDecoder");
    SEL selector = NSSelectorFromString(@"_validateAllowedClass:forKey:allowingInvocations:");
    Method method = class_getInstanceMethod(decoder, selector);
    if (method) {
        method_setImplementation(method, (IMP)WitchDoNothing);
        NSLog(@"[RamDonor] Loaded in pid %d, decoder validation disabled", getpid());
    } else {
        NSLog(@"[RamDonor] Loaded in pid %d, NSXPCDecoder validation hook not found", getpid());
    }
}

@interface WitchRamDonorHandler : NSObject <NSExtensionRequestHandling>
@end

@implementation WitchRamDonorHandler
{
    xpc_connection_t _channel;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context
{
    NSExtensionItem *item = (NSExtensionItem *)context.inputItems.firstObject;
    id wrapper = item.userInfo[@"endpoint"];
    if (wrapper && ![wrapper isKindOfClass:NSXPCListenerEndpoint.class]) {
        wrapper = nil;
    }

    xpc_endpoint_t endpoint = WitchRamDonorUnwrapEndpoint(wrapper);
    if (!endpoint) {
        NSLog(@"[RamDonor] Started, but the request carried no usable endpoint");
        return;
    }

    _channel = xpc_connection_create_from_endpoint(endpoint);
    xpc_connection_set_event_handler(_channel, ^(xpc_object_t event) {
        if (xpc_get_type(event) == XPC_TYPE_ERROR) {
            NSLog(@"[RamDonor] Channel error: %s",
                  xpc_dictionary_get_string(event, XPC_ERROR_KEY_DESCRIPTION));
            exit(0);
        }
        WitchHandleMessage(self->_channel, event);
    });
    xpc_connection_resume(_channel);

    xpc_object_t hello = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(hello, WitchRamDonorKeyOp, "hello");
    xpc_connection_send_message(_channel, hello);
    NSLog(@"[RamDonor] Ready, pid %d", getpid());
}

@end

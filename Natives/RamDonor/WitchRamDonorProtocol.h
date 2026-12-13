//
//  WitchRamDonorProtocol.h
//  Witch
//
//  Wire protocol shared by the app and the RAM donor extension.
//  The donor allocates purgeable memory and returns it as an xpc_shmem object;
//  the app maps that object into its own task with mach_vm_remap. The donor
//  never maps anything into the app's address space itself.
//

#ifndef WitchRamDonorProtocol_h
#define WitchRamDonorProtocol_h

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <xpc/xpc.h>

#define WitchRamDonorChunkSize (256ull * 1024ull * 1024ull)

#define WitchRamDonorKeyOp        "op"
#define WitchRamDonorKeySize      "size"
#define WitchRamDonorKeyShmem     "shmem"
#define WitchRamDonorKeyError     "error"
#define WitchRamDonorKeyAvailable "available"
#define WitchRamDonorKeyPhysMem   "phys_footprint"

#define WitchRamDonorOpCreate     "create"
#define WitchRamDonorOpRelease    "release"
#define WitchRamDonorOpAvailable  "available"
#define WitchRamDonorOpPhysMem    "phys_footprint"

NS_ASSUME_NONNULL_BEGIN

@interface NSXPCListenerEndpoint (WitchRamDonorPrivate)
@property (nonatomic, strong, setter=_setEndpoint:) xpc_object_t _endpoint;
@end

static inline NSXPCListenerEndpoint *WitchRamDonorWrapEndpoint(xpc_endpoint_t endpoint)
{
    NSXPCListenerEndpoint *wrapper = [NSXPCListenerEndpoint new];
    wrapper._endpoint = endpoint;
    return wrapper;
}

static inline xpc_endpoint_t _Nullable WitchRamDonorUnwrapEndpoint(NSXPCListenerEndpoint *_Nullable wrapper)
{
    xpc_object_t inner = wrapper._endpoint;
    if (!inner || xpc_get_type(inner) != XPC_TYPE_ENDPOINT) {
        return nil;
    }
    return (xpc_endpoint_t)inner;
}

NS_ASSUME_NONNULL_END

#endif /* WitchRamDonorProtocol_h */

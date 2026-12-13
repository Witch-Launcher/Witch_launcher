//
//  WitchRamDonor.h
//  Witch
//
//  Host-side RAM donation manager. Donor extensions allocate purgeable
//  memory and hand back xpc_shmem objects; this process remaps those objects
//  over HotSpot's PROT_NONE heap reservation. Once a donor is killed, the
//  backing VM objects are disowned to the kernel task and no longer count
//  against either process's Jetsam limit.
//

#ifndef WitchRamDonor_h
#define WitchRamDonor_h

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const uint64_t WitchRamDonorDefaultChunkSize;

/// Creates enough donor chunks to cover `bytes`. When kill-after-mapping is
/// enabled the donor processes are killed after the host remaps the chunks.
/// Returns NO if the full amount could not be obtained; partial chunks are
/// released.
FOUNDATION_EXPORT BOOL WitchRamDonorPrepare(uint64_t bytes);

/// Releases chunks that were prepared but never consumed.
FOUNDATION_EXPORT void WitchRamDonorReleasePrepared(void);

/// Remaps up to `length` bytes of the prepared donation over `address`.
/// Safe to call again for a second HotSpot reservation attempt; the same
/// shared-memory objects are re-mapped without allocating new donor memory.
FOUNDATION_EXPORT BOOL WitchRamDonorOverlayAt(uintptr_t address, uint64_t length);

/// Kills the donor app-extension processes. The shared-memory objects stay
/// valid because this process holds references to them.
FOUNDATION_EXPORT void WitchRamDonorKillDonors(void);

FOUNDATION_EXPORT void WitchRamDonorSetKillAfterMapping(BOOL killAfterMapping);
FOUNDATION_EXPORT uint64_t WitchRamDonorPreparedBytes(void);
FOUNDATION_EXPORT NSUInteger WitchRamDonorLiveCount(void);
FOUNDATION_EXPORT BOOL WitchRamDonorHasPreparedMemory(void);
FOUNDATION_EXPORT BOOL WitchRamDonorIsAvailable(void);
FOUNDATION_EXPORT BOOL WitchRamDonorIsRunningInLiveContainer(void);
/// YES when LiveContainer's LCAppInfo.plist is present, so the helper-process
/// setting can be checked. Returns NO on a normal (non-LiveContainer) launch.
FOUNDATION_EXPORT BOOL WitchRamDonorLiveContainerHelperSupportKnown(void);
/// Reads helperProcessesSupport from LiveContainer's LCAppInfo.plist. Returns
/// NO when the key is absent or false, or when running outside LiveContainer.
FOUNDATION_EXPORT BOOL WitchRamDonorLiveContainerHelperSupportEnabled(void);
FOUNDATION_EXPORT NSString *WitchRamDonorStatusText(void);
FOUNDATION_EXPORT NSString *_Nullable WitchRamDonorLastError(void);
FOUNDATION_EXPORT void WitchRamDonorShutdown(void);

/// Installs the dyld image callback that rebinds libjvm's mmap GOT entry.
/// Must be called before libjvm.dylib is loaded for the callback to see it.
FOUNDATION_EXPORT void WitchRamDonorInstallJVMBridge(void);

/// Arms the heap reservation hook. `maxMapBytes` must be at least the largest
/// mmap length HotSpot can request for the heap (heap + alignment slack).
/// If an overlay fails, `fallbackJetsamMB` is applied before the hook disarms
/// so the JVM can continue with its reservation owned by this process.
FOUNDATION_EXPORT void WitchRamDonorArmHeap(uint64_t heapBytes, uint64_t maxMapBytes,
                                            NSInteger fallbackJetsamMB);
FOUNDATION_EXPORT void WitchRamDonorDisarmHeap(void);

/// YES once the current arm has replaced a HotSpot heap reservation with donor
/// pages. Used by the launcher watchdog to detect a reservation that never
/// arrived (for example because the JVM reserved its heap before arming).
FOUNDATION_EXPORT BOOL WitchRamDonorJVMBridgeDidOverlayHeap(void);

NS_ASSUME_NONNULL_END

#endif /* WitchRamDonor_h */

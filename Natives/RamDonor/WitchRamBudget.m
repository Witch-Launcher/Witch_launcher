//
//  WitchRamBudget.m
//  Witch
//

#import "WitchRamBudget.h"

#import "LauncherPreferences.h"
#import "utils.h"

#import <errno.h>
#import <os/proc.h>
#import <string.h>
#import <sys/types.h>
#import <unistd.h>

#define WITCH_MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT 6

extern int memorystatus_control(uint32_t command, int32_t pid, uint32_t flags,
                                void *buffer, size_t buffersize);

static const NSInteger kWitchMinNativeMB = 704;
static const NSInteger kWitchMinHeapMB = 384;
static const double kWitchMaxTotalRatio = 0.90;
static const double kWitchWarnTotalRatio = 0.80;
static const double kWitchHeapEffectiveRatio = 0.89;

static NSInteger WitchPhysicalMemoryMB(void)
{
    NSInteger physical = (NSInteger)(NSProcessInfo.processInfo.physicalMemory / 1048576ull);
    return MAX(physical, (NSInteger)1024);
}

static BOOL WitchHasExtendedMemoryEntitlement(void)
{
    return getEntitlementValue(@"com.apple.developer.kernel.increased-memory-limit") ||
           getEntitlementValue(@"com.apple.private.memorystatus");
}

NSInteger WitchDefaultNativeMemoryMB(void)
{
    return 832;
}

NSInteger WitchMaxHeapMBForNative(NSInteger nativeMB)
{
    const NSInteger physical = WitchPhysicalMemoryMB();
    NSInteger maxHeap = (NSInteger)((double)physical * kWitchMaxTotalRatio) - nativeMB;
    return MAX(maxHeap, kWitchMinHeapMB);
}

NSInteger WitchSafeHeapMBForNative(NSInteger nativeMB)
{
    const NSInteger physical = WitchPhysicalMemoryMB();
    const size_t availableBytes = os_proc_available_memory();
    const size_t availableMB = availableBytes ? availableBytes / (1024 * 1024) : 0;
    const BOOL extended = WitchHasExtendedMemoryEntitlement();

    double budget;
    if (availableMB > 0) {
        const double physShare = extended ? 0.68 : 0.50;
        budget = MIN((double)availableMB * 0.88, (double)physical * physShare);
    } else {
        budget = (double)physical * (extended ? 0.45 : 0.35);
    }

    NSInteger usableHeap = (NSInteger)budget - nativeMB;
    if (usableHeap < kWitchMinHeapMB) {
        usableHeap = kWitchMinHeapMB;
    }
    NSInteger maxHeap = (NSInteger)((double)usableHeap / kWitchHeapEffectiveRatio);
    return MIN(maxHeap, WitchMaxHeapMBForNative(nativeMB));
}

NSInteger WitchAutoHeapMBForNative(NSInteger nativeMB)
{
    const NSInteger physical = WitchPhysicalMemoryMB();
    NSInteger total = (NSInteger)((double)physical * 0.60);
    total = MAX(total, nativeMB + 768);
    total = MIN(total, (NSInteger)((double)physical * kWitchMaxTotalRatio));
    NSInteger heap = total - nativeMB;
    heap = MAX(heap, kWitchMinHeapMB);
    return MIN(heap, WitchMaxHeapMBForNative(nativeMB));
}

uint64_t WitchRamDonationPoolBytesForHeapMB(NSInteger heapMB)
{
    // HotSpot may request size + 1 GiB alignment slack; keep one extra page.
    return ((uint64_t)MAX(heapMB, (NSInteger)0) + 1024ull + 16ull) * 1024ull * 1024ull;
}

WitchRamPlan WitchResolveRamPlan(void)
{
    WitchRamPlan plan = {0};
    plan.physicalMB = WitchPhysicalMemoryMB();

    NSInteger nativeMB = getPrefInt(@"java.native_memory");
    if (nativeMB <= 0) {
        nativeMB = WitchDefaultNativeMemoryMB();
    }
    const NSInteger maxNative = MAX(kWitchMinNativeMB, (NSInteger)((double)plan.physicalMB * 0.35));
    nativeMB = MIN(MAX(nativeMB, kWitchMinNativeMB), maxNative);
    plan.nativeMB = nativeMB;

    plan.autoHeap = getPrefBool(@"java.auto_ram");
    plan.maxHeapMB = WitchMaxHeapMBForNative(nativeMB);

    NSInteger heapMB;
    if (plan.autoHeap) {
        heapMB = WitchAutoHeapMBForNative(nativeMB);
    } else {
        heapMB = getPrefInt(@"java.heap_memory");
        if (heapMB <= 0) {
            heapMB = getPrefInt(@"java.allocated_memory") - nativeMB;
        }
        if (heapMB <= 0) {
            heapMB = (NSInteger)((double)plan.physicalMB * 0.25);
        }
    }
    plan.heapMB = MIN(MAX(heapMB, kWitchMinHeapMB), plan.maxHeapMB);
    plan.totalMB = plan.heapMB + plan.nativeMB;
    plan.safeHeapMB = WitchSafeHeapMBForNative(nativeMB);
    plan.needsDonation = plan.heapMB > plan.safeHeapMB;
    plan.totalWarns = (double)plan.totalMB > (double)plan.physicalMB * kWitchWarnTotalRatio;
    return plan;
}

void WitchStoreRamPlan(WitchRamPlan plan)
{
    setPrefInt(@"java.native_memory", plan.nativeMB);
    setPrefInt(@"java.heap_memory", plan.heapMB);
    setPrefInt(@"java.allocated_memory", plan.heapMB + plan.nativeMB);
}

NSInteger WitchJetsamFootprintMB(void)
{
    WitchRamPlan plan = WitchResolveRamPlan();
    return plan.totalMB + 1024;
}

void WitchSetJetsamLimitMB(NSInteger limitMB)
{
    if (!getEntitlementValue(@"com.apple.private.memorystatus")) {
        return;
    }

    int limit = (int)MAX(limitMB, (NSInteger)1024);
    if (memorystatus_control(WITCH_MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT,
                             getpid(), limit, NULL, 0) == -1) {
        NSLog(@"[RamBudget] Failed to set Jetsam limit %d MB: %s", limit, strerror(errno));
    } else {
        NSLog(@"[RamBudget] Jetsam task limit set to %d MB", limit);
    }
}

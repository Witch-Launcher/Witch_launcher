//
//  WitchRamBudget.h
//  Witch
//
//  Shared RAM policy for the launcher and Settings. Heap and native are
//  separate budgets; their sum is the total the UI shows and the value used
//  for non-donated Jetsam control.
//

#ifndef WitchRamBudget_h
#define WitchRamBudget_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    NSInteger physicalMB;
    NSInteger nativeMB;
    NSInteger heapMB;
    NSInteger totalMB;
    NSInteger safeHeapMB;
    NSInteger maxHeapMB;
    BOOL autoHeap;
    BOOL needsDonation;
    BOOL totalWarns;
} WitchRamPlan;

FOUNDATION_EXPORT NSInteger WitchDefaultNativeMemoryMB(void);
FOUNDATION_EXPORT NSInteger WitchMaxHeapMBForNative(NSInteger nativeMB);
FOUNDATION_EXPORT NSInteger WitchSafeHeapMBForNative(NSInteger nativeMB);
FOUNDATION_EXPORT NSInteger WitchAutoHeapMBForNative(NSInteger nativeMB);
FOUNDATION_EXPORT uint64_t WitchRamDonationPoolBytesForHeapMB(NSInteger heapMB);

/// Resolves stored preferences into one consistent plan. This is the single
/// source of truth for Settings, the launcher and Jetsam control.
FOUNDATION_EXPORT WitchRamPlan WitchResolveRamPlan(void);

/// Applies the plan to the preference store so `java.allocated_memory`
/// always equals heap + native. Call after a slider or Auto RAM change.
FOUNDATION_EXPORT void WitchStoreRamPlan(WitchRamPlan plan);

/// Non-donated footprint (total + launcher headroom).
FOUNDATION_EXPORT NSInteger WitchJetsamFootprintMB(void);

/// Sets the per-process Jetsam limit when the memorystatus entitlement is
/// present. No-op otherwise.
FOUNDATION_EXPORT void WitchSetJetsamLimitMB(NSInteger limitMB);

NS_ASSUME_NONNULL_END

#endif /* WitchRamBudget_h */

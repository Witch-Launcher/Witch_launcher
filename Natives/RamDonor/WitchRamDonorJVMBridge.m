//
//  WitchRamDonorJVMBridge.m
//  Witch
//
//  Rebinds libjvm's mmap import to watch for HotSpot's PROT_NONE heap
//  reservation. The reservation is replaced in place with donor-backed pages
//  via mach_vm_remap. Only libjvm is rebound, never the launcher itself.
//

#import "WitchRamDonor.h"
#import "WitchRamBudget.h"

#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <pthread.h>
#import <stdatomic.h>
#import <string.h>
#import <sys/mman.h>

#import "fishhook.h"

static void *(*g_witch_original_mmap)(void *, size_t, int, int, int, off_t);
static _Atomic(uint64_t) g_witch_heap_bytes;
static _Atomic(uint64_t) g_witch_max_map_bytes;
static _Atomic(int) g_witch_armed;
static _Atomic(int) g_witch_overlays;
static _Atomic(int) g_witch_heap_overlaid;
static _Atomic(int) g_witch_installed;
static _Atomic(int) g_witch_fallback_jetsam_mb;

static pthread_mutex_t g_witch_rebind_lock = PTHREAD_MUTEX_INITIALIZER;
static const struct mach_header *g_witch_rebound_headers[8];
static size_t g_witch_rebound_count;

static BOOL WitchMarkHeaderRebound(const struct mach_header *header)
{
    BOOL first = NO;
    pthread_mutex_lock(&g_witch_rebind_lock);
    for (size_t i = 0; i < g_witch_rebound_count; i++) {
        if (g_witch_rebound_headers[i] == header) {
            pthread_mutex_unlock(&g_witch_rebind_lock);
            return NO;
        }
    }
    if (g_witch_rebound_count < sizeof(g_witch_rebound_headers) / sizeof(g_witch_rebound_headers[0])) {
        g_witch_rebound_headers[g_witch_rebound_count++] = header;
        first = YES;
    }
    pthread_mutex_unlock(&g_witch_rebind_lock);
    return first;
}

#define WITCH_HEAP_ALIGNMENT (1ull << 30)
#define WITCH_HEAP_LENGTH_SLACK (64ull << 20)

// HotSpot first reserves the heap at the requested size, then (if the base is
// not aligned) releases it and retries with one alignment unit of slack. Do
// not accept every PROT_NONE reservation in [heap, pool]: the 1 GiB compressed
// class space is also PROT_NONE and must never be replaced by heap pages.
static BOOL WitchLengthLooksLikeHeap(uint64_t len, uint64_t heapBytes, int overlays)
{
    // The plain reservation is unambiguous for heap sizes other than exactly
    // 1 GiB: below it the heap window is below the 1 GiB class space, above it
    // the window starts above the class space. At exactly 1 GiB the heap and
    // class space have the same length; HotSpot reserves the heap first, so
    // accept the first match and only the +1 GiB retry afterwards.
    const BOOL exactAlignment = heapBytes == WITCH_HEAP_ALIGNMENT;
    const BOOL allowPlain = !exactAlignment || overlays == 0;
    // The compressed class space is exactly 1 GiB. A heap just below 1 GiB
    // can have the 1 GiB length inside its +64 MB plain window, so exclude
    // that length unless the heap itself is exactly 1 GiB (the heap comes
    // first, and only the first 1 GiB match is accepted).
    const BOOL classSpaceLength = len == WITCH_HEAP_ALIGNMENT && !exactAlignment;
    const BOOL plain = allowPlain && !classSpaceLength &&
        len >= heapBytes && len <= heapBytes + WITCH_HEAP_LENGTH_SLACK;
    const uint64_t retry = heapBytes + WITCH_HEAP_ALIGNMENT;
    const BOOL retried = len + WITCH_HEAP_LENGTH_SLACK >= retry &&
        len <= retry + WITCH_HEAP_LENGTH_SLACK;
    return plain || retried;
}

static const char *WitchImagePathForHeader(const struct mach_header *header)
{
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) == header) {
            return _dyld_get_image_name(i);
        }
    }

    Dl_info info;
    if (dladdr(header, &info) && info.dli_fname) {
        return info.dli_fname;
    }
    return NULL;
}

static void *WitchMmapHook(void *addr, size_t len, int prot, int flags, int fd, off_t offset)
{
    void *result = g_witch_original_mmap(addr, len, prot, flags, fd, offset);
    if (result == MAP_FAILED) {
        return result;
    }

    if (!atomic_load_explicit(&g_witch_armed, memory_order_acquire)) {
        return result;
    }

    const uint64_t heapBytes = atomic_load_explicit(&g_witch_heap_bytes, memory_order_relaxed);
    const uint64_t maxBytes = atomic_load_explicit(&g_witch_max_map_bytes, memory_order_relaxed);

    // HotSpot reserves the Java heap with an anonymous PROT_NONE mapping and
    // then commits it with mprotect. Match its requested length (or the
    // +1 GiB alignment retry), not every PROT_NONE mapping: the compressed
    // class space is also 1 GiB and must stay owned by HotSpot.
    const int overlaysSoFar = atomic_load_explicit(&g_witch_overlays, memory_order_relaxed);
    if (addr != NULL || fd != -1 || !(flags & MAP_ANON) || (flags & MAP_FIXED) ||
        prot != PROT_NONE || len > maxBytes ||
        !WitchLengthLooksLikeHeap(len, heapBytes, overlaysSoFar)) {
        return result;
    }

    if (!WitchRamDonorOverlayAt((uintptr_t)result, len)) {
        NSLog(@"[RamDonor] JVM heap reservation at %p (%zu MB) could not be overlaid: %@",
              result, len / (1024 * 1024), WitchRamDonorLastError());
        const int fallback = atomic_load_explicit(&g_witch_fallback_jetsam_mb,
                                                  memory_order_relaxed);
        if (fallback > 0) {
            NSLog(@"[RamDonor] Raising Jetsam limit to %d MB after overlay failure", fallback);
            WitchSetJetsamLimitMB(fallback);
        }
        atomic_store_explicit(&g_witch_armed, 0, memory_order_release);
        // The JVM keeps its own reservation now. Release the unused donors so
        // they do not hold physical memory for the rest of the session; the
        // launcher watchdog repeats this as a harmless no-op if it fires.
        WitchRamDonorReleasePrepared();
        WitchRamDonorKillDonors();
        return result;
    }

    int overlays = atomic_fetch_add_explicit(&g_witch_overlays, 1, memory_order_relaxed) + 1;
    atomic_store_explicit(&g_witch_heap_overlaid, 1, memory_order_release);
    NSLog(@"[RamDonor] JVM heap reservation at %p (%zu MB) is donor-backed",
          result, len / (1024 * 1024));

    // A 1 GiB-aligned base is the normal final HotSpot reservation. If it is
    // not aligned, reserve_memory_aligned may release it and retry once with
    // extra alignment slack; keep the hook armed for that second attempt.
    const BOOL aligned = (((uintptr_t)result & (WITCH_HEAP_ALIGNMENT - 1)) == 0);
    if (aligned || overlays >= 2) {
        atomic_store_explicit(&g_witch_armed, 0, memory_order_release);
    }
    return result;
}

static void WitchRebindLibjvm(const struct mach_header *header, intptr_t slide)
{
    const char *path = WitchImagePathForHeader(header);
    if (!path || !strstr(path, "libjvm.dylib")) {
        return;
    }
    // _dyld_register_func_for_add_image reports already-loaded images too,
    // and InstallJVMBridge also scans them. Never rebind the same image twice:
    // the second pass would save our hook as the "original" mmap. Key by
    // header so a different JRE image can still be hooked later.
    if (!WitchMarkHeaderRebound(header)) {
        return;
    }

    struct rebinding rebindings[] = {
        {"mmap", (void *)WitchMmapHook, (void **)&g_witch_original_mmap},
    };
    if (rebind_symbols_image((void *)header, slide, rebindings, 1) == 0) {
        NSLog(@"[RamDonor] mmap hook installed in %s", path);
    } else {
        NSLog(@"[RamDonor] Could not rebind mmap in %s", path);
    }
}

static void WitchImageAdded(const struct mach_header *header, intptr_t slide)
{
    WitchRebindLibjvm(header, slide);
}

void WitchRamDonorInstallJVMBridge(void)
{
    if (atomic_exchange_explicit(&g_witch_installed, 1, memory_order_acq_rel)) {
        return;
    }

    _dyld_register_func_for_add_image(WitchImageAdded);

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        WitchRebindLibjvm(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
    }
}

void WitchRamDonorArmHeap(uint64_t heapBytes, uint64_t maxMapBytes,
                          NSInteger fallbackJetsamMB)
{
    if (maxMapBytes < heapBytes) {
        maxMapBytes = heapBytes;
    }
    atomic_store_explicit(&g_witch_heap_bytes, heapBytes, memory_order_relaxed);
    atomic_store_explicit(&g_witch_max_map_bytes, maxMapBytes, memory_order_relaxed);
    atomic_store_explicit(&g_witch_fallback_jetsam_mb,
                          (int)MAX(fallbackJetsamMB, (NSInteger)0),
                          memory_order_relaxed);
    atomic_store_explicit(&g_witch_overlays, 0, memory_order_relaxed);
    atomic_store_explicit(&g_witch_heap_overlaid, 0, memory_order_relaxed);
    atomic_store_explicit(&g_witch_armed, 1, memory_order_release);
    NSLog(@"[RamDonor] Armed heap hook for %llu MB (accepting up to %llu MB)",
          heapBytes / (1024 * 1024), maxMapBytes / (1024 * 1024));
}

void WitchRamDonorDisarmHeap(void)
{
    atomic_store_explicit(&g_witch_armed, 0, memory_order_release);
    atomic_store_explicit(&g_witch_fallback_jetsam_mb, 0, memory_order_relaxed);
}

BOOL WitchRamDonorJVMBridgeDidOverlayHeap(void)
{
    return atomic_load_explicit(&g_witch_heap_overlaid, memory_order_acquire) != 0;
}

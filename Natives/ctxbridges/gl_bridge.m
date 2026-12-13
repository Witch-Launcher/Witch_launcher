#import <Foundation/Foundation.h>
#import "SurfaceViewController.h"
#import "LauncherPreferences.h"
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <os/proc.h>
#include "bridge_tbl.h"
#include "environ.h"
#include "gl_bridge.h"
#include "utils.h"

static EGLDisplay g_EglDisplay;
static egl_library handle;
static void* ltw_handle;
static void* g_mgl_handle = NULL;  // MobileGL handle for direct GL resolution

// SimpleFPEWrapper lifecycle. The wrapper exports eglMakeCurrent/eglSwapBuffers
// itself; the bridge must call those (not the backend's) so batched immediate
// geometry is submitted before the context switches or the frame is presented.
static void* g_sfpew_handle = NULL;
static PFNEGLMAKECURRENTPROC g_sfpew_make_current = NULL;
static PFNEGLSWAPBUFFERSPROC g_sfpew_swap_buffers = NULL;

bool PLSimpleFPELoad(void) {
    static bool attempted = false;
    if (attempted) {
        return g_sfpew_make_current != NULL && g_sfpew_swap_buffers != NULL;
    }
    attempted = true;

    const char *eglPath = getenv("SFPEW_EGL");
    if (!eglPath || eglPath[0] == '\0') {
        return false;
    }
    NSString *wrapperPath = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@ RENDERER_NAME_SIMPLEFPE];
    g_sfpew_handle = dlopen(wrapperPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL);
    if (!g_sfpew_handle) {
        NSLog(@"[SimpleFPE] dlopen %@ failed: %s", wrapperPath, dlerror());
        return false;
    }
    g_sfpew_make_current = (PFNEGLMAKECURRENTPROC)dlsym(g_sfpew_handle, "eglMakeCurrent");
    g_sfpew_swap_buffers = (PFNEGLSWAPBUFFERSPROC)dlsym(g_sfpew_handle, "eglSwapBuffers");
    if (!g_sfpew_make_current || !g_sfpew_swap_buffers) {
        NSLog(@"[SimpleFPE] wrapper is missing eglMakeCurrent/eglSwapBuffers");
        return false;
    }
    NSLog(@"[SimpleFPE] lifecycle hooks loaded (SFPEW_EGL=%s)", eglPath);
    return true;
}

EGLBoolean PLSimpleFPEMakeCurrent(EGLDisplay dpy, EGLSurface draw,
                                  EGLSurface read, EGLContext ctx) {
    if (!g_sfpew_make_current && !PLSimpleFPELoad()) return EGL_FALSE;
    return g_sfpew_make_current(dpy, draw, read, ctx);
}

EGLBoolean PLSimpleFPESwapBuffers(EGLDisplay dpy, EGLSurface surface) {
    if (!g_sfpew_swap_buffers && !PLSimpleFPELoad()) return EGL_FALSE;
    return g_sfpew_swap_buffers(dpy, surface);
}

// MTLCompileOptions.mathMode / mathFloatingPointFunctions exist only on
// iOS 18+. ANGLE binaries built with minos 18+ call setMathMode: unconditionally
// (the @available guard compiles out), which raises NSInvalidArgumentException
// on iOS 16/17 inside newLibraryWithSource: during EGL_Initialize.
// Belt-and-braces alongside the minos-16.0 ANGLE rebuild: if the selectors are
// missing at runtime, install harmless no-ops so ANY present-or-future ANGLE
// binary degrades to default (safe) math mode instead of crashing.
// Getters return 0 == MTLMathModeSafe / precise-functions default.
static void mathModeNoOp(id self, SEL _cmd, NSInteger value) {
    (void)self; (void)_cmd; (void)value;
}
static NSInteger mathModeZero(id self, SEL _cmd) {
    (void)self; (void)_cmd; return 0;
}

static void installMetalMathModeCompat(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    // Private subclass first (the actual runtime class on iOS 16/17), then the
    // public superclass so subclass instances inherit via the normal chain.
    const char *classNames[] = { "MTLCompileOptionsInternal", "MTLCompileOptions" };
    const char *setSels[] = { "setMathMode:", "setMathFloatingPointFunctions:" };
    const char *getSels[] = { "mathMode", "mathFloatingPointFunctions" };
    for (size_t c = 0; c < sizeof(classNames) / sizeof(classNames[0]); c++) {
        Class cls = objc_getClass(classNames[c]);
        if (!cls) continue;
        for (size_t i = 0; i < sizeof(setSels) / sizeof(setSels[0]); i++) {
            SEL sel = NSSelectorFromString(@(setSels[i]));
            if (![cls instancesRespondToSelector:sel]) {
                class_addMethod(cls, sel, (IMP)mathModeNoOp, "v@:q");
                NSLog(@"[EGLBridge] installed no-op %@ on %@ (iOS <18 compat)",
                      @(setSels[i]), @(classNames[c]));
            }
        }
        for (size_t i = 0; i < sizeof(getSels) / sizeof(getSels[0]); i++) {
            SEL sel = NSSelectorFromString(@(getSels[i]));
            if (![cls instancesRespondToSelector:sel]) {
                class_addMethod(cls, sel, (IMP)mathModeZero, "q@:");
            }
        }
    }
}

// Exported for egl_bridge.m: gl4es's constructor now initializes the Metal
// ANGLE display during the renderer preload (GetHardwareExtensions' pbuffer
// probe), so the iOS <18 math-mode compat must be installed before that
// eglInitialize, not only from gl_init().
void PLInstallMetalMathModeCompat(void) {
    installMetalMathModeCompat();
}

// dlopen with a one-line success/failure log. ANGLE/MoltenVK/MobileGL
// mismatches are silent by default (NULL handle + later 0x300B), so every
// backend load must be visible in latestlog.txt.
static void* checked_dlopen(NSString *path, int mode, const char *label) {
    if (!path) {
        NSLog(@"[EGLBridge] dlopen %s: nil path, skipped", label);
        return NULL;
    }
    void *h = dlopen(path.UTF8String, mode);
    if (h) {
        NSLog(@"[EGLBridge] dlopen %s OK: %@", label, path.lastPathComponent);
    } else {
        NSLog(@"[EGLBridge] dlopen %s FAILED: %@ (%s)", label, path, dlerror());
    }
    return h;
}

static NSString* preferredMoltenVKPath(void) {
    NSString *frameworks = NSBundle.mainBundle.privateFrameworksPath;
    id ver = getPrefObject(@"video.moltenvk_version");
    NSString *version = (ver && [ver isKindOfClass:[NSString class]]) ? (NSString *)ver : @"1.4";
    if ([version isEqualToString:@"1.2"]) {
        NSString *p12 = [frameworks stringByAppendingPathComponent:@"libMoltenVK12.dylib"];
        if ([NSFileManager.defaultManager fileExistsAtPath:p12]) {
            return p12;
        }
        NSLog(@"[EGLBridge] libMoltenVK12.dylib missing, falling back to libMoltenVK.dylib (check video.moltenvk_version pref)");
    }
    return [frameworks stringByAppendingPathComponent:@"libMoltenVK.dylib"];
}

// Render-log gate (Developer option "Render error logging", default OFF).
// When OFF, all per-frame diagnostics (glReadPixels readbacks, swap logs,
// layer/window dumps) are skipped so logging can never throttle the
// CPU/GPU or pollute the GL error state mid-frame.
static BOOL EGLRenderLogEnabled(void) {
    static BOOL checked = NO;
    static BOOL enabled = NO;
    if (!checked) {
        checked = YES;
        const char *v = getenv("AMETHYST_RENDER_LOG");
        enabled = (v && v[0] == '1');
    }
    return enabled;
}

// Destructive present calibration (paints the default framebuffer magenta and
// leaves the app clear colour changed for several seconds). Must never run
// just because render logging is enabled; it is explicit opt-in only.
static BOOL EGLPresentTestEnabled(void) {
    static BOOL checked = NO;
    static BOOL enabled = NO;
    if (!checked) {
        checked = YES;
        const char *v = getenv("AMETHYST_PRESENT_TEST");
        enabled = (v && v[0] == '1');
    }
    return enabled;
}

static void* resolve_egl(void* from, void* fallback, const char* name) {
    void* fn = from ? dlsym(from, name) : NULL;
    if (!fn && fallback && fallback != from) fn = dlsym(fallback, name);
    if (!fn) fn = dlsym(RTLD_DEFAULT, name);
    return fn;
}

// Resolve a GL function, preferring MobileGL's own symbol to avoid
// flat_namespace collision with MobileGlues/libtinygl4angle.
static void* resolve_gl(const char* name) {
    if (g_mgl_handle) {
        void* fn = dlsym(g_mgl_handle, name);
        if (fn) return fn;
    }
    return handle.eglGetProcAddress ? handle.eglGetProcAddress(name) : NULL;
}

// Exported for the GL sync shim (ctxbridges/gl_sync_shim.m). Resolves a GL
// entry point only through the active EGL implementation (no dlsym fallback
// onto a sibling GLES image), so callers always get the instance that owns
// the current context.
void* PLResolveGLEntryPreferred(const char* name) {
    if (!name) return NULL;
    if (g_mgl_handle) {
        void* fn = dlsym(g_mgl_handle, name);
        if (fn) return fn;
    }
    return handle.eglGetProcAddress ? handle.eglGetProcAddress(name) : NULL;
}

// Exported for the GL sync shim (ctxbridges/gl_sync_shim.m). LWJGL resolves
// GL entry points with dlsym() on the renderer handle, which finds whatever
// copy of the function the dynamic linker happens to see — not necessarily
// the EGL/GLES instance that created the current context (fence calls then
// fail with "no context"). eglGetProcAddress() of the active EGL always
// returns the entry point of the instance that owns the context.
void* g_gl4esEglHandle = NULL;  // Metal EGL image used by the GL4ES renderer

// GL4ES's prebuilt Apple binary resolves every entry point lazily with
// dlsym(RTLD_NEXT). libgl4es links the shared ANGLE framework pair as
// dependencies, so that lookup can hand out the Vulkan libGLESv2 instance —
// which does not own the current EGL context. Calls then run on an ANGLE
// instance without a context and FBO queries return 0 (Minecraft 1.12.2:
// "glCheckFramebufferStatus returned unknown status:0").
// Route GL4ES's lookups through the EGL implementation that created the
// context instead: EGL names from the Metal EGL image, GL names from its
// eglGetProcAddress.
// Exported for ctxbridges/gl_sync_shim.m, which interposes dlsym() inside
// libgl4es so the raw dlsym(RTLD_NEXT, "gl...") paths are covered too.
void* PLResolveGL4ESEntry(const char* name) {
    if (!name) return NULL;
    if (strncmp(name, "egl", 3) == 0) {
        if (!g_gl4esEglHandle) {
            // Safety net for lookups that fire before pojavInitOpenGL
            // publishes the handle: RTLD_NOLOAD only returns the image that is
            // already loaded, it never loads a second copy.
            static BOOL tried = NO;
            if (!tried) {
                tried = YES;
                NSString* fw = NSBundle.mainBundle.privateFrameworksPath;
                g_gl4esEglHandle = dlopen([fw stringByAppendingPathComponent:@"libEGL_angle_metal"].UTF8String,
                                          RTLD_LAZY | RTLD_NOLOAD);
                if (g_gl4esEglHandle) {
                    NSLog(@"[EGLBridge] GL4ES EGL handle recovered late via RTLD_NOLOAD");
                }
            }
        }
        if (g_gl4esEglHandle) {
            void* fn = dlsym(g_gl4esEglHandle, name);
            if (fn) return fn;
        }
        // Never hand back NULL for an EGL name: gl4es calls each pointer right
        // after LOAD_EGL (GetHardwareExtensions) and a NULL call is the
        // "Fatal signal 11 pc=0x0" crash. The Metal ANGLE pair is RTLD_GLOBAL,
        // so RTLD_DEFAULT resolves it even when the handle is missing.
        return dlsym(RTLD_DEFAULT, name);
    }
    void* fn = PLResolveGLEntryPreferred(name);
    if (fn) return fn;

    // initialize_gl4es -> GetHardwareExtensions runs from the renderer preload,
    // before gl_init() fills handle.eglGetProcAddress. It creates its own EGL
    // pbuffer context (eglGetDisplay/eglInitialize/eglCreateContext/
    // eglMakeCurrent) through the egl* branch above, so its GL lookups must be
    // served by that same Metal EGL. Falling through to dlsym() would hand out
    // another image's entry point: the dlsym interposer calls the real dlsym
    // from this app image, so RTLD_NEXT no longer starts at libgl4es (the
    // construction-time probe then hits Apple's OpenGLES, which has no current
    // context and returns NULL -> strstr(NULL) crash in GetHardwareExtensions).
    static void* (*metal_get_proc)(const char*) = NULL;
    static BOOL triedProc = NO;
    if (!triedProc && g_gl4esEglHandle) {
        triedProc = YES;
        metal_get_proc = (void* (*)(const char*))dlsym(g_gl4esEglHandle, "eglGetProcAddress");
        Dl_info eglInfo;
        const char *eglImage = (dladdr(g_gl4esEglHandle, &eglInfo) && eglInfo.dli_fname)
            ? eglInfo.dli_fname : "active ANGLE EGL";
        NSLog(@"[EGLBridge] GL4ES pre-init GL lookups -> %s eglGetProcAddress (%p)", eglImage, metal_get_proc);
    }
    return metal_get_proc ? metal_get_proc(name) : NULL;
}

void* PLResolveGLEntry(const char* name) {
    if (!name) return NULL;
    void* fn = resolve_gl(name);
    if (fn) return fn;

    // Fallback: the renderer's own GLES library exports entry points (fences
    // included) directly, even when the eglGetProcAddress chain does not
    // surface them. dlopen returns the already-loaded image.
    static void* gles = NULL;
    static BOOL tried = NO;
    if (!tried) {
        tried = YES;
        NSString* fw = NSBundle.mainBundle.privateFrameworksPath;
        gles = dlopen([fw stringByAppendingPathComponent:@"libGLESv2.framework/libGLESv2"].UTF8String,
                      RTLD_LAZY | RTLD_GLOBAL);
        if (!gles) {
            gles = dlopen([fw stringByAppendingPathComponent:@"libGLESv2_angle_vulkan"].UTF8String,
                          RTLD_LAZY | RTLD_GLOBAL);
        }
        NSLog(@"[GLSync] GLES fallback handle = %p", gles);
    }
    if (gles) fn = dlsym(gles, name);
    return fn;
}

void dlsym_EGL() {
    NSString *renderer = NSProcessInfo.processInfo.environment[@"AMETHYST_RENDERER"];
    BOOL useLTW = [@ RENDERER_NAME_LTW isEqualToString: renderer];
    BOOL useMG = [@ RENDERER_NAME_MOBILEGLUES isEqualToString: renderer];
    BOOL useMGL = [@ RENDERER_NAME_MOBILEGL isEqualToString: renderer];

    void* dl_handle = NULL;   // ANGLE backend
    void* mg_handle = NULL;   // MobileGlues layer (MG renderer only)
    void* mgl_handle = NULL;  // MobileGL layer (MGL renderer only)
    NSString *fwPath = NSBundle.mainBundle.privateFrameworksPath;

    if (useMGL) {
        // MobileGL links Vulkan symbols (vkCreateInstance etc.) at build time
        // but does NOT link a Vulkan library on iOS (MOBILEGL_VULKAN_LIBRARY was empty).
        // We must load MoltenVK FIRST with RTLD_GLOBAL so its Vulkan symbols are
        // in the global symbol table when MobileGL's VulkanRenderer resolves them.
        // Pref order: video.moltenvk_version (1.2 vs 1.4) -> libvulkan.1.dylib
        // (thin re-export of MoltenVK) -> ANGLE's custom libvulkan.dylib.
        // NOTE: MOBILEGL_BACKEND_TYPE defaults to DirectVulkan in MobileGLConfig,
        // but the native default is DirectGLES — env must already be set by
        // egl_bridge.m / JavaLauncher before this runs.
        NSString *mvkPath = preferredMoltenVKPath();
        void* mvk = checked_dlopen(mvkPath, RTLD_LAZY | RTLD_GLOBAL, "MoltenVK");
        if (!mvk) {
            // Fallback: libvulkan.1.dylib is a thin re-export wrapper for MoltenVK.
            mvk = checked_dlopen([fwPath stringByAppendingPathComponent:@"libvulkan.1.dylib"],
                                 RTLD_LAZY | RTLD_GLOBAL, "libvulkan.1 (MoltenVK re-export)");
        }
        if (!mvk) {
            mvk = checked_dlopen([fwPath stringByAppendingPathComponent:@"libvulkan.dylib"],
                                 RTLD_LAZY | RTLD_GLOBAL, "libvulkan (ANGLE custom)");
        }

        // MobileGL implements the whole EGL/GL layer on top of Vulkan/MoltenVK.
        // dlopen it and resolve every EGL entry point from its own handle.
        mgl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libMobileGL.dylib"],
                                    RTLD_LAZY | RTLD_GLOBAL, "libMobileGL");
        if (!mgl_handle) {
            NSLog(@"[EGLBridge] FATAL: libMobileGL.dylib could not be loaded, rendering is impossible");
        }
        g_mgl_handle = mgl_handle;
        // Only load ANGLE wrapper for DirectGLES backend (fallback).
        // DirectVulkan renders through Vulkan/MoltenVK directly.
        // IMPORTANT: MobileGL's own Loader.cpp already opens the matching
        // libGLESv2_angle_{metal,vulkan} directly (bypassing the libEGL
        // front-end whose fixed Frameworks path may hold the OTHER backend).
        // This dl_handle is ONLY a fallback for resolve_egl when MobileGL
        // does not export a given symbol — it must match MOBILEGL_ANGLE_BACKEND
        // or eglCreateWindowSurface will hit EGL_BAD_NATIVE_WINDOW (0x300B).
        const char *backendType = getenv("MOBILEGL_BACKEND_TYPE");
        if (!backendType) {
            NSLog(@"[EGLBridge] MOBILEGL_BACKEND_TYPE unset, assuming DirectVulkan (MobileGLConfig default)");
        }
        if (backendType && strcmp(backendType, "DirectGLES") == 0) {
            const char *angleBackend = getenv("MOBILEGL_ANGLE_BACKEND");
            // MobileGLConfig default is tgles; egl_bridge forces the env before us.
            // "metal" is the legacy MetalANGLE value (removed) and maps to TGLES.
            BOOL useTgles = (angleBackend == NULL) ||
                            (strcmp(angleBackend, "tgles") == 0) ||
                            (strcmp(angleBackend, "metal") == 0);
            if (useTgles) {
                NSLog(@"[EGLBridge] DirectGLES backend: TGLES");
                dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libtgles.dylib"],
                                           RTLD_LAZY | RTLD_GLOBAL, "libtgles");
            } else {
                const char *eglLibName = "libEGL_angle_vulkan";
                NSLog(@"[EGLBridge] DirectGLES ANGLE backend: %s", angleBackend);
                dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@(eglLibName)],
                                           RTLD_LAZY | RTLD_GLOBAL, eglLibName);
            }
            if (!dl_handle) {
                dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libtinygl4angle.dylib"],
                                           RTLD_LAZY | RTLD_GLOBAL, "libtinygl4angle (fallback)");
            }
            if (!dl_handle) {
                NSLog(@"[EGLBridge] WARNING: no GLES fallback library; EGL symbols resolve from libMobileGL only");
            }
        }
    } else if (useMG) {
        // MobileGlues implements the whole EGL/GL layer on top of the GLES
        // backend the launcher pre-loaded into the global scope (see
        // pojavInitOpenGL). dlopen it first — its static init runs
        // init_target_egl, which probes EGL through RTLD_DEFAULT — then
        // resolve every EGL entry point from MG's own handle so the whole
        // context/surface lifecycle runs through MG's wrappers.
        const char *mgAngleBackend = getenv("MOBILEGL_ANGLE_BACKEND");
        const char *legacyMetalEnv = getenv("MOBILEGL_LEGACY_METAL");
        // Launcher sets this per game version; unset keeps the historical
        // legacy-first behaviour for older callers.
        BOOL useLegacyMetal = (legacyMetalEnv == NULL) || (strcmp(legacyMetalEnv, "0") != 0);
        if (mgAngleBackend && strcmp(mgAngleBackend, "metal") == 0 && useLegacyMetal) {
            NSString *legacyPath = [fwPath stringByAppendingPathComponent:@ RENDERER_NAME_MOBILEGLUES_OLD];
            if ([[NSFileManager defaultManager] fileExistsAtPath:legacyPath]) {
                mg_handle = dlopen(legacyPath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
                if (mg_handle) NSLog(@"[EGLBridge] MobileGlues legacy + ANGLE Metal: %@", legacyPath.lastPathComponent);
            }
        }
        if (!mg_handle) {
            mg_handle = dlopen("@rpath/libmobileglues.dylib", RTLD_LAZY | RTLD_GLOBAL);
            if (!mg_handle) mg_handle = dlopen([fwPath stringByAppendingPathComponent:@"libmobileglues.dylib"].UTF8String, RTLD_LAZY | RTLD_GLOBAL);
        }
        if (!mg_handle) {
            NSLog(@"EGLBridge: Failed to load libmobileglues.dylib: %s", dlerror());
        }
        // MobileGlues exports the GL entry points itself (glReadPixels,
        // glGetIntegerv, ...). resolve_gl must dlsym them from MG's handle:
        // MG's own glXGetProcAddress uses dlsym(RTLD_NEXT) on Apple, and the
        // ANGLE backend is loaded BEFORE MG, so that lookup returns NULL and
        // every resolve_gl probe ("[readback] no glReadPixels") went dead.
        if (mg_handle && !g_mgl_handle) g_mgl_handle = mg_handle;
        // Backend image for resolve_egl's fallback. It must match what
        // pojavInitOpenGL pre-loaded: TGLES for the tgles backend (MobileGlues
        // now translates GLES through TGLES instead of MetalANGLE), the
        // ANGLE pair for the metal/vulkan backend, the libtinygl4angle
        // stack when TGLES was not available.
        const char *angleBackend = getenv("MOBILEGL_ANGLE_BACKEND");
        if (angleBackend && strcmp(angleBackend, "tgles") == 0) {
            dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libtgles.dylib"],
                                       RTLD_LAZY | RTLD_GLOBAL, "libtgles");
        } else if (angleBackend && strcmp(angleBackend, "vulkan") == 0) {
            dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libEGL_angle_vulkan"],
                                       RTLD_LAZY | RTLD_GLOBAL, "libEGL_angle_vulkan");
            if (!dl_handle) {
                dl_handle = dlopen("@rpath/libEGL.framework/libEGL", RTLD_GLOBAL);
            }
        } else if (angleBackend && strcmp(angleBackend, "metal") == 0) {
            dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libEGL_angle_metal"],
                                       RTLD_LAZY | RTLD_GLOBAL, "libEGL_angle_metal");
            if (!dl_handle) {
                dl_handle = dlopen("@rpath/libEGL.framework/libEGL", RTLD_GLOBAL);
            }
        } else {
            dl_handle = dlopen("@rpath/libtinygl4angle.dylib", RTLD_GLOBAL);
            if (!dl_handle) dl_handle = dlopen([fwPath stringByAppendingPathComponent:@"libtinygl4angle.dylib"].UTF8String, RTLD_LAZY | RTLD_GLOBAL);
            if (!dl_handle) {
                dl_handle = dlopen("@rpath/libEGL.framework/libEGL", RTLD_GLOBAL);
            }
        }
        if (!dl_handle) {
            NSLog(@"EGLBridge: Failed to load the GLES backend library for MobileGlues");
        }
    } else if (useLTW) {
        // LTW's eglCreateContext/eglMakeCurrent wrappers call the host EGL
        // captured by proc_init() from LIBGL_EGL. Every EGL entry point the
        // bridge resolves must come from that same image: the generic branch
        // used to load canonical libEGL.framework/libEGL, so display/config/
        // surface came from one EGL while LTW created the context on another,
        // making eglCreateContext fail (0x3000).
        PLPreloadLTWBackend();
        const char *libgl = getenv("LIBGL_EGL");
        if (libgl && libgl[0]) {
            dl_handle = checked_dlopen([NSString stringWithUTF8String:libgl],
                                       RTLD_LAZY | RTLD_GLOBAL, "LTW host EGL");
        }
        if (!dl_handle) {
            const char *backend = getenv("LTW_ANGLE_BACKEND");
            NSString *eglName = (backend && strcmp(backend, "metal") == 0)
                ? @"libEGL_angle_metal" : @"libEGL_angle_vulkan";
            dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:eglName],
                                       RTLD_LAZY | RTLD_GLOBAL, "LTW host EGL fallback");
        }
        if (!dl_handle) {
            NSLog(@"[EGLBridge] FATAL: LTW host EGL could not be loaded");
            return;
        }
    } else if ([@ RENDERER_NAME_GL4ES isEqualToString:renderer]) {
        // GL4ES (like TinyANGLE) can run on either ANGLE backend, Metal or
        // Vulkan. pojavInitOpenGL pre-loads the selected EGL pair and
        // publishes it in g_gl4esEglHandle before the renderer is dlopened
        // (its constructor queries GL through that same image). Reuse that
        // handle here: force-loading libEGL_angle_metal would split EGL state
        // from the GLES companion whenever a different pair was selected.
        if (g_gl4esEglHandle) {
            dl_handle = g_gl4esEglHandle;
            NSLog(@"[EGLBridge] GL4ES reusing preloaded ANGLE EGL (%p)", dl_handle);
        } else {
            // Fallback: the private Metal ANGLE build linked with
            // ANGLE_CUSTOM_DISPATCH_LIBRARY=libGLESv2_angle_metal.dylib. It
            // loads that companion directly from Frameworks/, so do NOT route
            // it through tinygl4angle (which links the shared framework pair).
            dl_handle = checked_dlopen([fwPath stringByAppendingPathComponent:@"libEGL_angle_metal"],
                                       RTLD_LAZY | RTLD_GLOBAL, "libEGL_angle_metal (GL4ES Metal)");
            if (!dl_handle) {
                NSLog(@"[EGLBridge] GL4ES Metal EGL missing; falling back to tinygl4angle/Vulkan");
                dl_handle = dlopen("@rpath/libtinygl4angle.dylib", RTLD_GLOBAL);
                if (!dl_handle) dl_handle = dlopen([fwPath stringByAppendingPathComponent:@"libtinygl4angle.dylib"].UTF8String, RTLD_LAZY | RTLD_GLOBAL);
            }
            if (!dl_handle) {
                dl_handle = dlopen("@rpath/libEGL.framework/libEGL", RTLD_LOCAL);
            }
        }
        if (!dl_handle) {
            NSLog(@"EGLBridge: Failed to load EGL library for GL4ES");
            return;
        }
        g_gl4esEglHandle = dl_handle;
        // set_getprocaddress() is gl4es' own hook (src/gl/init.c): once set,
        // proc_address() routes every lookup through it instead of
        // dlsym(RTLD_NEXT). Resolve it from the GL4ES image itself so a
        // different gl4es build (e.g. MobileGlues' bundled copy) is never
        // picked up. libgl4es is preloaded by pojavInitOpenGL.
        void* gl4es = dlopen([NSString stringWithFormat:@"@rpath/%@", renderer].UTF8String,
                             RTLD_LAZY | RTLD_NOLOAD);
        void (*setProcAddress)(void* (*)(const char*)) = gl4es
            ? (void (*)(void* (*)(const char*)))dlsym(gl4es, "set_getprocaddress")
            : NULL;
        if (!setProcAddress) {
            setProcAddress = (void (*)(void* (*)(const char*)))dlsym(RTLD_DEFAULT, "set_getprocaddress");
        }
        if (setProcAddress) {
            Dl_info eglInfo;
            const char *eglImage = (dladdr(dl_handle, &eglInfo) && eglInfo.dli_fname)
                ? eglInfo.dli_fname : "active ANGLE EGL";
            setProcAddress(PLResolveGL4ESEntry);
            NSLog(@"[EGLBridge] GL4ES proc_address routed through %s", eglImage);
        } else {
            NSLog(@"[EGLBridge] GL4ES set_getprocaddress not found (dlsym interposer only)");
        }
    } else {
        // MTL_ANGLE (TinyANGLE) and any other non-ANGLE renderer. When the
        // "ANGLE Backend" setting is metal, load the Metal variant of the
        // binary (libtinygl4angle_metal links the Metal pair instead of the
        // canonical Vulkan pair); TinyANGLE resolves most GL entry points
        // through dlsym(RTLD_DEFAULT), and the Metal pair is pre-loaded
        // first by JavaLauncher/PLPreloadTinyAngleBackend, so Metal stays
        // ahead of the canonical Vulkan framework in the global scope.
        NSString *angleLibName = [PLAngleBackend() isEqualToString:@"vulkan"]
            ? @"libtinygl4angle.dylib" : @"libtinygl4angle_metal.dylib";
        dl_handle = dlopen([fwPath stringByAppendingPathComponent:angleLibName].UTF8String, RTLD_GLOBAL);
        if (!dl_handle) dl_handle = dlopen([NSString stringWithFormat:@"@rpath/%@", angleLibName].UTF8String, RTLD_LAZY | RTLD_GLOBAL);
        if (!dl_handle) {
            dl_handle = dlopen("@rpath/libEGL.framework/libEGL", RTLD_LOCAL);
        }
        if (!dl_handle) {
            NSLog(@"EGLBridge: Failed to load ANGLE EGL library");
            return;
        }
    }

    void* primary_handle = useMGL ? mgl_handle : (useMG ? mg_handle : NULL);
    handle.eglBindAPI = resolve_egl(primary_handle, dl_handle, "eglBindAPI");
    handle.eglChooseConfig = resolve_egl(primary_handle, dl_handle, "eglChooseConfig");
    handle.eglCreateContext = resolve_egl(primary_handle, dl_handle, "eglCreateContext");
    handle.eglDestroyContext = resolve_egl(primary_handle, dl_handle, "eglDestroyContext");
    handle.eglMakeCurrent = resolve_egl(primary_handle, dl_handle, "eglMakeCurrent");
    handle.eglGetProcAddress = resolve_egl(primary_handle, dl_handle, "eglGetProcAddress");
    handle.eglCreateWindowSurface = resolve_egl(primary_handle, dl_handle, "eglCreateWindowSurface");
    handle.eglDestroySurface = resolve_egl(primary_handle, dl_handle, "eglDestroySurface");
    handle.eglGetConfigAttrib = resolve_egl(primary_handle, dl_handle, "eglGetConfigAttrib");
    handle.eglGetCurrentContext = resolve_egl(primary_handle, dl_handle, "eglGetCurrentContext");
    handle.eglGetDisplay = resolve_egl(primary_handle, dl_handle, "eglGetDisplay");
    handle.eglGetError = resolve_egl(primary_handle, dl_handle, "eglGetError");
    handle.eglGetPlatformDisplay = resolve_egl(primary_handle, dl_handle, "eglGetPlatformDisplay");
    handle.eglInitialize = resolve_egl(primary_handle, dl_handle, "eglInitialize");
    handle.eglSwapBuffers = resolve_egl(primary_handle, dl_handle, "eglSwapBuffers");
    handle.eglReleaseThread = resolve_egl(primary_handle, dl_handle, "eglReleaseThread");
    handle.eglSwapInterval = resolve_egl(primary_handle, dl_handle, "eglSwapInterval");
    handle.eglTerminate = resolve_egl(primary_handle, dl_handle, "eglTerminate");
    handle.eglGetCurrentSurface = resolve_egl(primary_handle, dl_handle, "eglGetCurrentSurface");
    handle.eglGetConfigs = resolve_egl(primary_handle, dl_handle, "eglGetConfigs");
    handle.eglQueryString = resolve_egl(primary_handle, dl_handle, "eglQueryString");
    handle.eglQuerySurface = resolve_egl(primary_handle, dl_handle, "eglQuerySurface");
    handle.eglCreatePbufferSurface = resolve_egl(primary_handle, dl_handle, "eglCreatePbufferSurface");

    if (useLTW) {
        // Load LTW with RTLD_GLOBAL so its symbols (including eglGetProcAddress
        // and all gl* wrappers) are visible globally for LWJGL's dlsym-based
        // symbol resolution.  Keep the handle around so we can re-dlsym later.
        ltw_handle = dlopen("@rpath/libltw.dylib", RTLD_LAZY | RTLD_GLOBAL);
        if (ltw_handle) {
            // Resolve EGL functions from LTW's own handle so its wrappers
            // (eglCreateContext, eglDestroyContext, eglMakeCurrent) are
            // picked up instead of ANGLE's.
            handle.eglCreateContext = dlsym(ltw_handle, "eglCreateContext");
            handle.eglDestroyContext = dlsym(ltw_handle, "eglDestroyContext");
            handle.eglMakeCurrent = dlsym(ltw_handle, "eglMakeCurrent");
            // Also resolve eglGetProcAddress from LTW so that all GL function
            // lookups go through LTW's wrapper → override → host resolution
            // chain rather than hitting ANGLE's eglGetProcAddress directly.
            handle.eglGetProcAddress = dlsym(ltw_handle, "eglGetProcAddress");
        }
        if (!handle.eglCreateContext) handle.eglCreateContext = dlsym(dl_handle, "eglCreateContext");
        if (!handle.eglDestroyContext) handle.eglDestroyContext = dlsym(dl_handle, "eglDestroyContext");
        if (!handle.eglMakeCurrent) handle.eglMakeCurrent = dlsym(dl_handle, "eglMakeCurrent");
        if (!handle.eglGetProcAddress) handle.eglGetProcAddress = dlsym(dl_handle, "eglGetProcAddress");
    }

    if (useMGL && mgl_handle) {
        // MobileGL exports GL functions via eglGetProcAddress.
        // Resolve eglGetProcAddress from MobileGL so GL lookups go through its dispatch.
        handle.eglGetProcAddress = dlsym(mgl_handle, "eglGetProcAddress");
        if (!handle.eglGetProcAddress) handle.eglGetProcAddress = dlsym(dl_handle, "eglGetProcAddress");
    }

    // SimpleFPEWrapper is renderer-agnostic. Only the lifecycle entry points
    // move to the wrapper: it drains batched immediate geometry before the
    // context changes or the frame is presented. Context creation, surface
    // creation and GL resolution stay on the native backend.
    if (PLSimpleFPELoad()) {
        handle.eglMakeCurrent = PLSimpleFPEMakeCurrent;
        handle.eglSwapBuffers = PLSimpleFPESwapBuffers;
        NSLog(@"[EGLBridge] SimpleFPEWrapper EGL lifecycle hooked");
    }
}

static const char* diag_query_string(EGLint name) {
    const char* s = handle.eglQueryString ? handle.eglQueryString(g_EglDisplay, name) : NULL;
    return s ? s : "(null)";
}

static void diag_probe_context(EGLint renderableType, EGLint depthSize) {
    const EGLint attribs[] = {
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, depthSize,
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, renderableType,
        EGL_NONE
    };
    EGLConfig cfg = NULL;
    EGLint n = 0;
    if (!handle.eglChooseConfig(g_EglDisplay, attribs, &cfg, 1, &n) || n == 0 || !cfg) {
        NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] NO config", renderableType, depthSize);
        return;
    }
    const EGLint pbAttribs[] = { EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE };
    void* surface = handle.eglCreatePbufferSurface(g_EglDisplay, cfg, pbAttribs);
    if (!surface) {
        NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] pbuffer failed 0x%x", renderableType, depthSize, handle.eglGetError());
        return;
    }
    const EGLint ctxAttribs[] = { EGL_CONTEXT_CLIENT_VERSION, renderableType == 0x40 ? 3 : 2, EGL_NONE };
    void* ctx = handle.eglCreateContext(g_EglDisplay, cfg, EGL_NO_CONTEXT, ctxAttribs);
    if (!ctx) {
        NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] context failed 0x%x", renderableType, depthSize, handle.eglGetError());
        handle.eglDestroySurface(g_EglDisplay, surface);
        return;
    }
    if (!handle.eglMakeCurrent(g_EglDisplay, surface, surface, ctx)) {
        NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] makeCurrent failed 0x%x", renderableType, depthSize, handle.eglGetError());
    } else {
        typedef const unsigned char* (*glGetStringFn)(unsigned int);
        glGetStringFn glGetString = (glGetStringFn)resolve_gl("glGetString");
        if (glGetString) {
            NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] GL_VERSION=%s", renderableType, depthSize, glGetString(0x1F02));
            NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] GL_RENDERER=%s", renderableType, depthSize, glGetString(0x1F01));
        } else {
            NSLog(@"EGLBridge: [probe rt=0x%x depth=%d] no glGetString via eglGetProcAddress", renderableType, depthSize);
        }
        handle.eglMakeCurrent(g_EglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
    handle.eglDestroySurface(g_EglDisplay, surface);
    handle.eglDestroyContext(g_EglDisplay, ctx);
}

static void diag_dump_configs() {
    NSLog(@"EGLBridge: DIAG eglQueryString VENDOR=%s VERSION=%s CLIENT_APIS=%s",
          diag_query_string(0x3053), diag_query_string(0x3054), diag_query_string(0x308D));
    NSLog(@"EGLBridge: DIAG EXTENSIONS=%s", diag_query_string(0x3055));
    EGLConfig configs[64];
    EGLint n = 0;
    if (!handle.eglGetConfigs(g_EglDisplay, configs, 64, &n)) {
        NSLog(@"EGLBridge: DIAG eglGetConfigs failed 0x%x", handle.eglGetError());
        return;
    }
    NSLog(@"EGLBridge: DIAG total configs = %d", n);
    for (EGLint i = 0; i < n && i < 64; i++) {
        EGLint r=0,g=0,b=0,a=0,d=0,st=0,s=0,rt=0,samp=0,nvid=0;
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_RED_SIZE, &r);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_GREEN_SIZE, &g);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_BLUE_SIZE, &b);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_ALPHA_SIZE, &a);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_DEPTH_SIZE, &d);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_STENCIL_SIZE, &st);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_SURFACE_TYPE, &s);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_RENDERABLE_TYPE, &rt);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_SAMPLES, &samp);
        handle.eglGetConfigAttrib(g_EglDisplay, configs[i], EGL_NATIVE_VISUAL_ID, &nvid);
        NSLog(@"EGLBridge: DIAG cfg[%d] RGBA=%d/%d/%d/%d depth=%d stencil=%d surf=0x%x rt=0x%x samples=%d nvid=%d",
              i, r, g, b, a, d, st, s, rt, samp, nvid);
    }
    diag_probe_context(0x40 /*ES3*/, 24);
    diag_probe_context(0x40 /*ES3*/, 0);
    diag_probe_context(0x4 /*ES2*/, 24);
    diag_probe_context(0x2 /*GL*/, 24);
}

// ── Which image really implements EGL? ─────────────────────────────────────
// ANGLE is shipped twice here (Metal build = Frameworks/libEGL_angle_metal +
// libGLESv2_angle_metal, Vulkan build = libEGL.framework/libEGL +
// libGLESv2.framework/libGLESv2).  Both builds export the *same* forwarder
// symbols (EGL_CreateWindowSurface, EGL_GetDisplay, ...) and both carry the same
// canonical install name, while the libEGL wrapper resolves its libGLESv2
// companion by the canonical framework path.  If that path holds the other
// backend's build, the "metal" renderer silently drives the Vulkan backend,
// which cannot bind an iOS CAMetalLayer: eglCreateWindowSurface() then fails
// with EGL_BAD_NATIVE_WINDOW (0x300B) and Minecraft aborts window creation.
// These two log lines make that swap visible in the log (path of the image that
// actually answers each entry point), so the pairing can be verified in one run.
static void log_egl_implementation(const char* tag) {
    Dl_info info;
    struct { const char* name; void* fn; } probes[] = {
        { "eglCreateWindowSurface",  (void*)handle.eglCreateWindowSurface },
        { "eglGetDisplay",           (void*)handle.eglGetDisplay },
        { "EGL_CreateWindowSurface", dlsym(RTLD_DEFAULT, "EGL_CreateWindowSurface") },
        { "EGL_GetDisplay",          dlsym(RTLD_DEFAULT, "EGL_GetDisplay") },
        // What a flat dlsym(RTLD_DEFAULT, ...) would hand out for the GL/EGL
        // entry points. WebKit's libANGLE-shared.dylib is in the process
        // default scope from app launch and is first-match by load order, so
        // these two used to point at WebKit's ANGLE even with the selected
        // backend pre-loaded. MobileGlues no longer uses this lookup (the
        // launcher passes MOBILEGL_IOS_HOST_GLES/EGL), these lines only keep
        // the shadowing visible when reading future logs.
        { "glGetString(default)",    dlsym(RTLD_DEFAULT, "glGetString") },
        { "eglMakeCurrent(def)",     dlsym(RTLD_DEFAULT, "eglMakeCurrent") },
        { "eglInitialize",           (void*)handle.eglInitialize },
    };
    for (size_t i = 0; i < sizeof(probes) / sizeof(probes[0]); i++) {
        const char* img = "(unresolved)";
        if (probes[i].fn && dladdr(probes[i].fn, &info) && info.dli_fname) {
            img = info.dli_fname;
        }
        NSLog(@"[EGLBridge] %s impl %s -> %s", tag, probes[i].name, img);
    }
}

static bool gl_init() {
    // Must run before any ANGLE entry point: ANGLE compiles its default Metal
    // shader library during eglInitialize, which is where the iOS <18
    // setMathMode: crash happens.
    installMetalMathModeCompat();
    NSLog(@"[EGLBridge] gl_init: calling dlsym_EGL");
    dlsym_EGL();
    // Always log the implementation image: a metal/vulkan ANGLE swap is the
    // #1 cause of 0x300B and is invisible otherwise. Cheap (5 dladdr calls).
    log_egl_implementation("gl_init");

    if (!handle.eglGetDisplay) {
        NSLog(@"[EGLBridge] FATAL eglGetDisplay not resolved");
        return false;
    }
    NSLog(@"[EGLBridge] gl_init: calling eglGetDisplay");
    g_EglDisplay = handle.eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (g_EglDisplay == EGL_NO_DISPLAY) {
        NSLog(@"[EGLBridge] eglGetDisplay(EGL_DEFAULT_DISPLAY) returned EGL_NO_DISPLAY");
        return false;
    }
    if (!handle.eglInitialize) {
        NSLog(@"[EGLBridge] FATAL eglInitialize not resolved");
        return false;
    }
    NSLog(@"[EGLBridge] gl_init: calling eglInitialize");
    if (!handle.eglInitialize(g_EglDisplay, NULL, NULL)) {
        NSLog(@"[EGLBridge] eglInitialize() failed: 0x%x", handle.eglGetError());
        return false;
    }
    NSLog(@"[EGLBridge] gl_init: success");
    return true;
}

// ── TGLES present glue (launcher-side) ─────────────────────────────────────
// TGLES draws through its in-dylib Metal bridge, but nothing inside the dylib
// owns the game's CAMetalLayer: the host must attach it via
// tglHostAttachMetalLayer() once per window surface (and resize it via
// tglHostResizeMetalLayer() when the layer size changes; see GameSurfaceView).
// Neither MobileGL nor MobileGlues knows about these entry points, so the
// launcher performs the attach right after its window surface is created.
//
// Error attribution (see also the [TGLES] log lines below):
//   * attach FAILED (launcher)  -> launcher glue issue (dylib missing, wrong
//     layer/size). Fix in the launcher.
//   * attach OK but black screen / present errors -> TGLES-side. Report to
//     the TGLES owner with the [TGLES] + frontend log lines.
// Bump when the TGLES glue changes so a log line tells which build is on
// device (avoids diagnosing a stale install).
static const char *kTglesGlueVersion = "v16-mobileglues";
static void *gTglesLib = NULL;
static int (*gTglesAttachFn)(void *, int, int) = NULL;
static int (*gTglesReadbackFn)(int, int, unsigned char[4]) = NULL;
static void (*gTglesSetDebugLogFn)(int) = NULL;
static int (*gTglesGetDebugLogFn)(char *, int) = NULL;
static int (*gTglesEglGetErrorFn)(void) = NULL;
// weak: the surface view owns the layer; a static strong reference kept the
// entire CALayer tree (and its contents) alive after the surface closed.
static __weak CALayer *gTglesAttachedLayer = NULL;

// Cached: env + renderer never change at runtime.
//
// TGLES is the GLES backend of two renderers: MobileGL's DirectGLES path
// (chosen through MOBILEGL_BACKEND_TYPE / MOBILEGL_ANGLE_BACKEND) and
// MobileGlues, which now translates GLES through TGLES instead of
// MetalANGLE. For MobileGlues the launcher publishes the same
// MOBILEGL_ANGLE_BACKEND=tgles, and only when libtgles.dylib actually
// loaded -- an unset value means the MetalANGLE fallback is in use and the
// glue must stay off.
static BOOL tgles_is_active(void) {
    static BOOL checked = NO;
    static BOOL active = NO;
    if (checked) return active;
    checked = YES;
    NSString *renderer = NSProcessInfo.processInfo.environment[@"AMETHYST_RENDERER"];
    BOOL isMobileGL = [renderer isEqualToString:@ RENDERER_NAME_MOBILEGL];
    BOOL isMobileGlues = [renderer isEqualToString:@ RENDERER_NAME_MOBILEGLUES];
    if (!isMobileGL && !isMobileGlues) return active;
    const char *angleBackend = getenv("MOBILEGL_ANGLE_BACKEND");
    if (angleBackend && strcmp(angleBackend, "vulkan") == 0) return active;  // VulkanANGLE path
    if (isMobileGL) {
        const char *backendType = getenv("MOBILEGL_BACKEND_TYPE");
        if (!backendType || strcmp(backendType, "DirectGLES") != 0) return active;
    } else if (!angleBackend || strcmp(angleBackend, "tgles") != 0) {
        return active;
    }
    active = YES;
    return active;
}

static void tgles_resolve(void) {
    if (gTglesLib) return;
    NSString *tglesPath = [NSBundle.mainBundle.privateFrameworksPath
                               stringByAppendingPathComponent:@"libtgles.dylib"];
    gTglesLib = dlopen(tglesPath.UTF8String, RTLD_NOLOAD);
    if (!gTglesLib) gTglesLib = dlopen("@rpath/libtgles.dylib", RTLD_NOLOAD);
    if (!gTglesLib) gTglesLib = dlopen(tglesPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL);
    if (gTglesLib) {
        gTglesAttachFn =
            (int (*)(void *, int, int))dlsym(gTglesLib, "tglHostAttachMetalLayer");
        gTglesReadbackFn =
            (int (*)(int, int, unsigned char[4]))dlsym(gTglesLib, "tglHostReadbackPixel");
        gTglesSetDebugLogFn =
            (void (*)(int))dlsym(gTglesLib, "tglHostSetDebugLog");
        gTglesGetDebugLogFn =
            (int (*)(char *, int))dlsym(gTglesLib, "tglHostGetDebugLog");
        gTglesEglGetErrorFn =
            (int (*)(void))dlsym(gTglesLib, "eglGetError");
    }
}

static void tgles_attach_metal_layer_if_needed(CALayer *layer) {
    if (!tgles_is_active()) return;
    if (![layer isKindOfClass:CAMetalLayer.class]) {
        NSLog(@"[TGLES] attach skipped (launcher): surface layer is %@, not CAMetalLayer",
              NSStringFromClass(layer.class));
        return;
    }
    tgles_resolve();
    if (!gTglesLib) {
        NSLog(@"[TGLES] attach FAILED (launcher): libtgles.dylib not loaded: %s", dlerror());
        return;
    }
    if (!gTglesAttachFn) {
        NSLog(@"[TGLES] attach FAILED (launcher): tglHostAttachMetalLayer missing in loaded libtgles");
        return;
    }
    CAMetalLayer *ml = (CAMetalLayer *)layer;
    CGFloat scale = ml.contentsScale > 0 ? ml.contentsScale : UIScreen.mainScreen.scale;
    int w = (int)MAX(2, ml.bounds.size.width * scale);
    int h = (int)MAX(2, ml.bounds.size.height * scale);
    if (gTglesAttachFn((__bridge void *)ml, w, h)) {
        gTglesAttachedLayer = layer;
        // Keep TGLES's fail-closed channel fully on (stderr + memory ring);
        // the launcher drains the ring in tgles_probe_diagnostics below.
        if (gTglesSetDebugLogFn) gTglesSetDebugLogFn(3);
        NSLog(@"[TGLES] attach OK: layer=%p size=%dx%d", ml, w, h);
        NSLog(@"[TGLES] glue %s caps: readback=%d dbglog=%d eglerr=%d watchdog=1",
              kTglesGlueVersion, gTglesReadbackFn ? 1 : 0,
              gTglesGetDebugLogFn ? 1 : 0, gTglesEglGetErrorFn ? 1 : 0);
        if (gTglesGetDebugLogFn) {
            NSLog(@"[TGLES] debug channel ON: TGLES fail-closed reasons will appear as [TGL-DEBUG] lines");
        } else {
            NSLog(@"[TGLES] debug channel MISSING (launcher/packaging): loaded libtgles has no tglHostGetDebugLog - stale dylib on device? Rebuild payload so Frameworks/libtgles.dylib is refreshed");
        }
    } else {
        NSLog(@"[TGLES] attach FAILED (TGLES-side): tglHostAttachMetalLayer(%p, %d, %d) returned 0 - no Metal device or bad size",
              ml, w, h);
    }
}

// Per-swap guard: if the surface view/layer was recreated after the attach
// (rotation, external display, view re-parenting), TGLES would keep
// presenting to the detached layer -> black screen. Re-attach on change.
static void tgles_ensure_attached(void) {
    if (!tgles_is_active()) return;
    CALayer *now = SurfaceViewController.surface.layer;
    if (now && now != gTglesAttachedLayer) {
        NSLog(@"[TGLES] layer changed (%p -> %p), re-attaching (launcher)",
              gTglesAttachedLayer, now);
        tgles_attach_metal_layer_if_needed(now);
    }
    // Presenting into a layer that left the window (or was hidden/opacity 0)
    // is a frozen screen where every present still "succeeds". Log the first
    // time it is seen so a freeze has a launcher-side reason in the log.
    static BOOL layerAnomalyLogged = NO;
    if (!layerAnomalyLogged) {
        CALayer *att = gTglesAttachedLayer;
        UIView *sv = SurfaceViewController.surface;
        BOOL detached = (att != nil && att.superlayer == nil);
        BOOL hidden = (att != nil && (att.hidden || att.opacity <= 0.0));
        BOOL noWindow = (sv != nil && sv.window == nil);
        if (att != nil && (detached || hidden || noWindow)) {
            layerAnomalyLogged = YES;
            NSLog(@"[TGLES] attached layer anomaly: hidden=%d super=%p opacity=%.2f surface_in_window=%d -> presents reach nothing",
                  (att.hidden || att.opacity <= 0.0) ? 1 : 0, att.superlayer,
                  att.opacity, noWindow ? 0 : 1);
        }
    }
}

// Render-log-gated diagnostics (Developer "Render error logging", default
// OFF): bridge-side pixel probe + TGLES gap-ledger dump. Answers the black
// screen split decisively:
//   * bridge pixels BLACK + screen black  -> TGLES draws nothing (TGLES-side)
//   * bridge pixels NON-BLACK + screen black -> present/compositing never
//     reaches the visible layer (launcher-side)
static void tgles_dump_gap_ledger(void) {
    if (!gTglesLib) return;
    unsigned (*countFn)(void) =
        (unsigned (*)(void))dlsym(gTglesLib, "tglesAbiGapCount");
    const char* (*nameFn)(unsigned) =
        (const char* (*)(unsigned))dlsym(gTglesLib, "tglesAbiGapName");
    unsigned long long (*callsFn)(const char*) =
        (unsigned long long (*)(const char*))dlsym(gTglesLib, "tglesAbiGapCalls");
    if (!countFn || !nameFn || !callsFn) {
        NSLog(@"[TGLES] gap dump skipped (launcher): ledger symbols missing in loaded libtgles");
        return;
    }
    unsigned total = countFn();
    unsigned hit = 0;
    for (unsigned i = 0; i < total; i++) {
        const char *n = nameFn(i);
        if (n && callsFn(n) > 0) hit++;
    }
    NSLog(@"[TGLES] gap ledger: %u/%u declared gaps called at least once (TGLES-side validation-only entry points)", hit, total);
    unsigned logged = 0;
    for (unsigned i = 0; i < total && logged < 30; i++) {
        const char *n = nameFn(i);
        unsigned long long c = n ? callsFn(n) : 0;
        if (c > 0) {
            NSLog(@"[TGLES] gap[%u] %s calls=%llu", i, n, c);
            logged++;
        }
    }
}

static void tgles_probe_diagnostics(int swapCount) {
    if (!tgles_is_active()) return;
    tgles_resolve();
    // Drain TGLES's own fail-closed ring first: it names WHY validation-only
    // paths ran (TGLES-side reasons, verbatim).
    if (gTglesGetDebugLogFn) {
        int pending = gTglesGetDebugLogFn(NULL, 0);
        if (pending > 0) {
            char dbg[4096];
            int got = gTglesGetDebugLogFn(dbg, (int)sizeof(dbg));
            if (got > 0) {
                dbg[sizeof(dbg) - 1] = '\0';
                NSLog(@"[TGL-DEBUG] %s", dbg);
            }
        }
    }
    if (gTglesReadbackFn && currentBundle) {
        EGLint w = 0, h = 0;
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_WIDTH, &w);
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_HEIGHT, &h);
        if (w <= 0 || h <= 0) {
            // Fallback: if attach/resize has not run yet (or an old dylib is
            // still on device), probe the CAMetalLayer so readback hits real
            // pixels instead of (0,0)/(-1,-1).
            CALayer *layer = SurfaceViewController.surface.layer;
            if ([layer isKindOfClass:CAMetalLayer.class]) {
                CAMetalLayer *ml = (CAMetalLayer *)layer;
                CGFloat scale = ml.contentsScale > 0 ? ml.contentsScale : UIScreen.mainScreen.scale;
                w = (EGLint)MAX(2, ml.bounds.size.width * scale);
                h = (EGLint)MAX(2, ml.bounds.size.height * scale);
            }
        }
        // 5x3 grid (coords in each tag): content can sit in any band — the
        // old 3 fixed points only saw splash corners + center.
        const int cols = 5, rows = 3;
        for (int r = 0; r < rows; r++) {
            for (int c = 0; c < cols; c++) {
                const int gx = (int)((long long)(w - 1) * c / (cols - 1));
                const int gy = (int)((long long)(h - 1) * r / (rows - 1));
                unsigned char px[4] = {0};
                int ok = gTglesReadbackFn(gx, gy, px);
                NSLog(@"[TGLES] bridge pixel @%d,%d R=%u G=%u B=%u A=%u ok=%d (swap #%d)",
                      gx, gy, px[0], px[1], px[2], px[3], ok, swapCount);
            }
        }
    }
    if (swapCount == 100 || swapCount == 600) {
        tgles_dump_gap_ledger();
    }
}

// ── Swap-stall watchdog (TGLES path) ───────────────────────────────────────
// Symptom seen on-device: swaps stop mid-boot, the log goes silent and CPU
// idles — the render thread is blocked somewhere above the swap, and a hang
// leaves no stack in latestlog. The watchdog fires once per stall episode
// and drains everything attributable: last swap #, stall seconds, TGLES
// fail-closed ring + gap summary. Always on for the TGLES path (one timer
// fire per 5 s, silent while frames flow).
static uint64_t tgles_lastSwapNs = 0;
static int tgles_lastSwapCount = 0;
static BOOL tgles_watchdogArmed = NO;
static BOOL tgles_stallReported = NO;
// The timer MUST be retained: a dispatch source with no strong reference is
// released (and cancelled) as soon as the creating scope exits. A local
// variable here silently killed the watchdog in v5.
static dispatch_source_t gTglesWatchdogTimer = NULL;

static uint64_t tgles_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void tgles_watchdog_fire(void) {
    if (!tgles_is_active() || !currentBundle) return;
    // Benign race: written on the render thread, read here; a stale read
    // only delays the report by one interval, never invents a stall.
    uint64_t last = tgles_lastSwapNs;
    if (last == 0) return;
    uint64_t ageSec = (tgles_now_ns() - last) / 1000000000ull;
    // Stall report threshold: 20s let a freeze the user closed by hand slip
    // through. 5s matches the timer interval, so any freeze the user can
    // see still produces a [WATCHDOG] line + TGLES ring dump.
    if (ageSec < 5) {
        tgles_stallReported = NO;  // frames flowing again; re-arm
        return;
    }
    if (tgles_stallReported) return;
    tgles_stallReported = YES;
    NSLog(@"[WATCHDOG] no swap for %llu s (last swap #%d) - render thread stalled; draining TGLES state",
          ageSec, tgles_lastSwapCount);
    tgles_resolve();
    if (gTglesGetDebugLogFn) {
        int pending = gTglesGetDebugLogFn(NULL, 0);
        if (pending > 0) {
            char dbg[4096];
            int got = gTglesGetDebugLogFn(dbg, (int)sizeof(dbg));
            if (got > 0) {
                dbg[sizeof(dbg) - 1] = '\0';
                NSLog(@"[TGL-DEBUG] %s", dbg);
            }
        } else {
            NSLog(@"[WATCHDOG] TGLES debug ring empty at stall (no fail-closed reason recorded)");
        }
    }
    tgles_dump_gap_ledger();
}

static void tgles_watchdog_note_swap(int swapCount) {
    if (!tgles_is_active()) return;
    tgles_lastSwapNs = tgles_now_ns();
    tgles_lastSwapCount = swapCount;
    // Memory: the device killed the process with reason "per-process-limit"
    // (rpages = 134272 x 16 KB = exactly the 2 GiB cap, with and without the
    // increased-memory-limit entitlement) and a Jetsam kill writes nothing to
    // latestlog. Log the footprint while frames flow so the next run shows
    // which phase eats the budget and how fast. Bounded: every 3 s for the
    // first 120 samples (~6 min), then every 30 s.
    static CFAbsoluteTime tgles_lastMemLog = 0;
    static int tgles_memLogCount = 0;
    CFAbsoluteTime tgles_memNow = CFAbsoluteTimeGetCurrent();
    double tgles_memPeriod = (tgles_memLogCount < 120) ? 3.0 : 30.0;
    if (tgles_memNow - tgles_lastMemLog >= tgles_memPeriod) {
        tgles_lastMemLog = tgles_memNow;
        ++tgles_memLogCount;
        mach_task_basic_info_data_t tgles_memInfo;
        mach_msg_type_number_t tgles_memCnt = MACH_TASK_BASIC_INFO_COUNT;
        long long tgles_residentMb = -1;
        if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO,
                      (task_info_t)&tgles_memInfo, &tgles_memCnt) == KERN_SUCCESS) {
            tgles_residentMb = (long long)(tgles_memInfo.resident_size / (1024 * 1024));
        }
        // task_vm_info splits the footprint the kill actually charges:
        // internal (anonymous: JVM heap, native heaps, facade CPU buffers) vs
        // compressed (evicted pages still owned) vs external (IOKit/GPU).
        // phys_footprint is what Jetsam compares against the limit. The count
        // from a newer SDK can exceed what the running kernel exposes, so
        // retry with an older revision before giving up (an all-failed call
        // here is why the earlier sampler emitted zero lines).
        long long tgles_footprintMb = -1, tgles_internalMb = -1;
        long long tgles_compressedMb = -1, tgles_externalMb = -1;
        int tgles_tviOk = 0;
        {
            task_vm_info_data_t vmInfo;
            mach_msg_type_number_t vmCnt = TASK_VM_INFO_COUNT;
            if (task_info(mach_task_self(), TASK_VM_INFO,
                          (task_info_t)&vmInfo, &vmCnt) != KERN_SUCCESS) {
                vmCnt = TASK_VM_INFO_REV1_COUNT;
                if (task_info(mach_task_self(), TASK_VM_INFO,
                              (task_info_t)&vmInfo, &vmCnt) != KERN_SUCCESS) {
                    vmInfo = (task_vm_info_data_t){0};
                } else {
                    tgles_tviOk = 2;
                }
            } else {
                tgles_tviOk = 1;
            }
            if (tgles_tviOk) {
                tgles_footprintMb = (long long)(vmInfo.phys_footprint / (1024 * 1024));
                tgles_internalMb = (long long)(vmInfo.internal / (1024 * 1024));
                tgles_compressedMb = (long long)(vmInfo.compressed / (1024 * 1024));
                tgles_externalMb = (long long)(vmInfo.external / (1024 * 1024));
                if (tgles_residentMb < 0) {
                    tgles_residentMb = (long long)(vmInfo.resident_size / (1024 * 1024));
                }
            }
        }
        long long tgles_availMb = -1;
        size_t tgles_avail = os_proc_available_memory();
        if (tgles_avail > 0) {
            tgles_availMb = (long long)(tgles_avail / (1024 * 1024));
        }
        NSLog(@"[MEM] #%d resident=%lldMB footprint=%lldMB internal=%lldMB "
              @"compressed=%lldMB external=%lldMB tvi=%d avail_of_cap=%lldMB swap=%d",
              tgles_memLogCount, tgles_residentMb, tgles_footprintMb,
              tgles_internalMb, tgles_compressedMb, tgles_externalMb,
              tgles_tviOk, tgles_availMb, swapCount);
    }
    if (tgles_watchdogArmed) return;
    tgles_watchdogArmed = YES;
    dispatch_queue_t q = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0);
    gTglesWatchdogTimer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    if (!gTglesWatchdogTimer) return;
    dispatch_source_set_timer(gTglesWatchdogTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                              (uint64_t)(5 * NSEC_PER_SEC), (uint64_t)(1 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(gTglesWatchdogTimer, ^{ tgles_watchdog_fire(); });
    dispatch_resume(gTglesWatchdogTimer);
}

gl_render_window_t* gl_init_context(gl_render_window_t *share) {
    gl_render_window_t* bundle = calloc(1, sizeof(gl_render_window_t));
    NSString *renderer = NSProcessInfo.processInfo.environment[@"AMETHYST_RENDERER"];
    BOOL angleDesktopGL = [renderer isEqualToString:@ RENDERER_NAME_MTL_ANGLE];

    if (share && !share->surface) {
        NSLog(@"[EGLBridge] gl_init_context: shared context requested but sharer has no surface");
        free(bundle);
        return NULL;
    }

    const EGLint attribs[] = {
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, 24,
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT|EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, angleDesktopGL ? EGL_OPENGL_BIT : EGL_OPENGL_ES3_BIT,
        EGL_NONE
    };

    EGLint num_configs;
    EGLint vid;
    if (!handle.eglChooseConfig(g_EglDisplay, attribs, &bundle->config, 1, &num_configs)) {
        NSLog(@"[EGLBridge] Error couldn't get an EGL visual config: 0x%x", handle.eglGetError());
        free(bundle);
        return NULL;
    }
    if ((!bundle->config || num_configs == 0) && angleDesktopGL) {
        // The shipped ANGLE pair advertises CLIENT_APIS=OpenGL_ES only, so the
        // legacy tinygl4angle request for a desktop-GL config can never match.
        // Retry with ES3: tinygl4angle drives its GL surface through ANGLE's
        // ES 3.1 backend, and without any context LWJGL's createCapabilities
        // aborts with "no OpenGL context current".
        const EGLint es3_attribs[] = {
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_DEPTH_SIZE, 24,
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT|EGL_PBUFFER_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_NONE
        };
        EGLint es3_configs = 0;
        EGLConfig es3_config = NULL;
        NSLog(@"[EGLBridge] No desktop-GL config for %@; retrying with EGL_OPENGL_ES3_BIT", renderer);
        if (handle.eglChooseConfig(g_EglDisplay, es3_attribs, &es3_config, 1, &es3_configs) &&
            es3_config && es3_configs > 0) {
            bundle->config = es3_config;
            num_configs = es3_configs;
            angleDesktopGL = NO;
            NSLog(@"[EGLBridge] ES3 fallback config=%p (num_configs=%d)", (void*)es3_config, es3_configs);
        }
    }
    if (!bundle->config || num_configs == 0) {
        NSLog(@"[EGLBridge] No suitable EGL config found (num_configs=%d, config=%p)", num_configs, bundle->config);
        diag_dump_configs();
        free(bundle);
        return NULL;
    }

    if (!handle.eglGetConfigAttrib(g_EglDisplay, bundle->config, EGL_NATIVE_VISUAL_ID, &vid)) {
        // Not fatal: EGL_NATIVE_VISUAL_ID is informational (native visual
        // lookup on Android/Windows). TGLES only whitelists the format/render
        // attributes and returns EGL_BAD_ATTRIBUTE (0x3004) here; aborting on
        // it broke MobileGlues+TGLES boot with "No supported graphics backend
        // was found" before context creation even started. `vid` is never
        // read after this point, so warn and let eglBindAPI/eglCreateContext
        // surface real failures.
        NSLog(@"[EGLBridge] WARN eglGetConfigAttrib(EGL_NATIVE_VISUAL_ID) failed: 0x%x (ignored)",
              handle.eglGetError());
    }

    EGLBoolean bindResult;
    if (angleDesktopGL) {
        NSLog(@"[EGLBridge] Binding to desktop OpenGL");
        bindResult = handle.eglBindAPI(EGL_OPENGL_API);
    } else {
        NSLog(@"[EGLBridge] Binding to OpenGL ES");
        bindResult = handle.eglBindAPI(EGL_OPENGL_ES_API);
    }
    if (!bindResult) NSLog(@"[EGLBridge] bind failed: %p\n", handle.eglGetError());

    if (share) {
        // Forge 1.12's SplashProgress creates a SharedDrawable while the main
        // window surface is still current on the client thread. ANGLE allows a
        // surface to be current on only one thread (libANGLE validationEGL.cpp:
        // "Surface can only be current on one thread"), and a second
        // eglCreateWindowSurface on the same CAMetalLayer fails with
        // EGL_BAD_ALLOC (0x3003). Desktop LWJGL2 gets away with it because
        // WGL/GLX/NSGL allow one drawable to be bound to different contexts on
        // different threads; ANGLE does not. Give the shared context its own
        // pbuffer instead: the client thread only uploads textures and compiles
        // shaders while mods load, it never swaps buffers.
        bundle->config = share->config;
        const EGLint pb_attribs[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
        bundle->surface = handle.eglCreatePbufferSurface(g_EglDisplay, bundle->config, pb_attribs);
        if (!bundle->surface) {
            NSLog(@"[EGLBridge] eglCreatePbufferSurface failed for shared context: 0x%x", handle.eglGetError());
            free(bundle);
            return NULL;
        }
        NSLog(@"[EGLBridge] gl_init_context: shared context on pbuffer surface=%p (window surface=%p stays with splash thread)",
              (void*)bundle->surface, (void*)share->surface);
    } else {
    CALayer *layer = SurfaceViewController.surface.layer;
    // Safety net for ANGLE's iOS WSI (mirrors GameSurfaceView): the layer must
    // be a CAMetalLayer with BGRA8 + framebufferOnly=NO + non-zero drawableSize
    // at eglCreateWindowSurface time, or ANGLE returns EGL_BAD_NATIVE_WINDOW.
    // GameSurfaceView already sets these in init/layout, but the surface view
    // can be recreated (rotation / external display) after that.
    if ([layer isKindOfClass:CAMetalLayer.class]) {
        CAMetalLayer *ml = (CAMetalLayer *)layer;
        if (ml.pixelFormat != MTLPixelFormatBGRA8Unorm) {
            ml.pixelFormat = MTLPixelFormatBGRA8Unorm;
            NSLog(@"[EGLBridge] metal layer pixelFormat corrected to BGRA8Unorm for ANGLE");
        }
        if (ml.framebufferOnly != NO) {
            ml.framebufferOnly = NO;
        }
        CGFloat scale = ml.contentsScale > 0 ? ml.contentsScale : UIScreen.mainScreen.scale;
        CGSize wantSize = CGSizeMake(MAX(2, ml.bounds.size.width * scale),
                                     MAX(2, ml.bounds.size.height * scale));
        if (ml.drawableSize.width < 2 || ml.drawableSize.height < 2) {
            ml.drawableSize = wantSize;
            NSLog(@"[EGLBridge] drawableSize was %.0fx%.0f, set to %@ before surface creation",
                  ml.drawableSize.width, ml.drawableSize.height, NSStringFromCGSize(ml.drawableSize));
        }
        if (!ml.superlayer) {
            NSLog(@"[EGLBridge] WARNING: CAMetalLayer has no superlayer yet (view not attached); surface creation may fail with 0x300B");
        }
    } else {
        NSLog(@"[EGLBridge] WARNING: surface layer is %@, not CAMetalLayer - GLES-on-Metal backends (TGLES/ANGLE) require CAMetalLayer",
              NSStringFromClass(layer.class));
    }

    bundle->surface = handle.eglCreateWindowSurface(g_EglDisplay, bundle->config, (__bridge EGLNativeWindowType)SurfaceViewController.surface.layer, NULL);
    if (!bundle->surface) {
        EGLint err = handle.eglGetError();
        NSLog(@"[EGLBridge] eglCreateWindowSurface failed: 0x%x (EGL_BAD_NATIVE_WINDOW=0x300b, EGL_BAD_MATCH=0x3009)", err);
        if (err == EGL_BAD_NATIVE_WINDOW) {
            // Either the layer handed over was not a valid CAMetalLayer, or the EGL
            // implementation we resolved is not the one matching the loaded ANGLE
            // backend (see log_egl_implementation above).
            // For MobileGL DirectGLES: check MOBILEGL_ANGLE_BACKEND (metal vs vulkan)
            // matches the actually-loaded libGLESv2_angle_* image below. A swap means
            // both backends got dlopened in one process (dyld dedup by install_name)
            // — changing angle_backend requires a full app restart.
            NSLog(@"[EGLBridge] native window = %@ (bounds=%@ scale=%.2f, class=%@)",
                  SurfaceViewController.surface.layer, NSStringFromCGRect(SurfaceViewController.surface.layer.bounds),
                  SurfaceViewController.surface.layer.contentsScale,
                  NSStringFromClass(SurfaceViewController.surface.layer.class));
            NSLog(@"[EGLBridge] MOBILEGL_BACKEND_TYPE=%s MOBILEGL_ANGLE_BACKEND=%s (DirectGLES: tgles=TGLES libtgles.dylib, vulkan=VulkanANGLE - changing angle_backend requires a full app restart)",
                  getenv("MOBILEGL_BACKEND_TYPE") ?: "(unset)",
                  getenv("MOBILEGL_ANGLE_BACKEND") ?: "(unset)");
            log_egl_implementation("surface-failure");
        }
        free(bundle);
        return NULL;
    }

    if ([layer isKindOfClass:CAMetalLayer.class]) {
        CAMetalLayer *ml = (CAMetalLayer *)layer;
        CGFloat scale = ml.contentsScale > 0 ? ml.contentsScale : UIScreen.mainScreen.scale;
        CGSize wantSize = CGSizeMake(MAX(2, ml.bounds.size.width * scale),
                                     MAX(2, ml.bounds.size.height * scale));
        if (ml.drawableSize.width < 2 || ml.drawableSize.height < 2) {
            ml.drawableSize = wantSize;
        }
    }

    // TGLES (MobileGL DirectGLES / MobileGlues): the window surface exists
    // now, so attach the CAMetalLayer to TGLES's in-dylib Metal bridge. No-op
    // for every other renderer/backend.
    tgles_attach_metal_layer_if_needed(layer);

    if (EGLRenderLogEnabled()) {
    EGLint surfW = 0, surfH = 0;
    handle.eglQuerySurface(g_EglDisplay, bundle->surface, EGL_WIDTH, &surfW);
    handle.eglQuerySurface(g_EglDisplay, bundle->surface, EGL_HEIGHT, &surfH);
    if (surfW <= 0 || surfH <= 0) {
        // Frontend MobileGL SurfaceObject starts Width=0 until ResizeSurface;
        // probe the CAMetalLayer so the diag names real drawable pixels.
        if ([layer isKindOfClass:CAMetalLayer.class]) {
            CAMetalLayer *ml2 = (CAMetalLayer *)layer;
            CGFloat sc = ml2.contentsScale > 0 ? ml2.contentsScale : UIScreen.mainScreen.scale;
            surfW = (EGLint)MAX(2, ml2.bounds.size.width * sc);
            surfH = (EGLint)MAX(2, ml2.bounds.size.height * sc);
        }
    }
    NSLog(@"EGLBridge: [diag] egl surface %dx%d layer=%@ bounds=%@ scale=%.2f opaque=%d hidden=%d superlayer=%@",
          surfW, surfH, NSStringFromClass(layer.class), NSStringFromCGRect(layer.bounds),
          layer.contentsScale, layer.opaque, layer.hidden, layer.superlayer);
    if ([layer isKindOfClass:CAMetalLayer.class]) {
        CAMetalLayer *ml = (CAMetalLayer *)layer;
        NSLog(@"EGLBridge: [diag] metal layer pixelFormat=0x%x framebufferOnly=%d drawableSize=%@",
              (unsigned int)ml.pixelFormat, ml.framebufferOnly, NSStringFromCGSize(ml.drawableSize));
    }

    CALayer *cl = layer;
    NSMutableString *lchain = [NSMutableString string];
    while (cl) {
        [lchain appendFormat:@"[%@ frame=%@ hidden=%d opacity=%.2f zpos=%.2f] ", NSStringFromClass(cl.class),
                             NSStringFromCGRect(cl.frame), cl.hidden, cl.opacity, cl.zPosition];
        cl = cl.superlayer;
    }
    NSLog(@"EGLBridge: [diag] layer chain: %@", lchain);

    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    if (w) {
        NSLog(@"EGLBridge: [diag] keyWindow hidden=%d rootVC=%@", w.hidden, NSStringFromClass(w.rootViewController.class));
        NSMutableString *tree = [NSMutableString string];
        __block void (^walk)(UIView *, int) = nil;
        walk = ^(UIView *v, int depth) {
            [tree appendFormat:@"\n%@[%@ frame=%@ alpha=%.2f hidden=%d userInteraction=%d layer=%@]",
                               [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@" " startingAtIndex:0],
                               NSStringFromClass(v.class), NSStringFromCGRect(v.frame), v.alpha, v.hidden,
                               v.userInteractionEnabled, NSStringFromClass(v.layer.class)];
            for (UIView *sv in v.subviews) walk(sv, depth + 1);
        };
        walk(w, 0);
        NSLog(@"EGLBridge: [diag] window tree:%@", tree);
    }
    }

    }

    const EGLint ctx_attribs[] = {
        EGL_CONTEXT_CLIENT_VERSION, 3,
        EGL_NONE
    };
    bundle->context = handle.eglCreateContext(g_EglDisplay, bundle->config, share ? share->context : EGL_NO_CONTEXT, ctx_attribs);
    if (!bundle->context) {
        NSLog(@"[EGLBridge] eglCreateContext failed: 0x%x", handle.eglGetError());
        free(bundle);
        return NULL;
    }
    NSLog(@"[EGLBridge] gl_init_context: OK surface=%p context=%p", bundle->surface, bundle->context);
    //NSDebugLog(@"EGLBridge: Created CTX pointer = %p (source = %p)", bundle->context, share?share->context:0);

    return bundle;
}

void gl_make_current(gl_render_window_t* bundle) {
    if(!bundle) {
        NSLog(@"[EGLBridge] gl_make_current: unbinding");
        if(handle.eglMakeCurrent(g_EglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT)) {
            currentBundle = NULL;
        }
        return;
    }

    NSLog(@"[EGLBridge] gl_make_current: display=%p surface=%p context=%p",
          (void*)g_EglDisplay, (void*)bundle->surface, (void*)bundle->context);
    if(handle.eglMakeCurrent(g_EglDisplay, bundle->surface, bundle->surface, bundle->context)) {
        currentBundle = (basic_render_window_t *)bundle;
        NSLog(@"[EGLBridge] gl_make_current: OK, currentBundle=%p", currentBundle);

        // --- Deep diagnostic: verify MobileGL EGL state ---
        typedef void* (*eglGetCurrentContextFn)(void);
        eglGetCurrentContextFn gCtx = (eglGetCurrentContextFn)handle.eglGetCurrentContext;
        NSLog(@"[EGLBridge] DIAG eglGetCurrentContext=%p", gCtx ? gCtx() : NULL);

        // --- Test VK function availability (Vulkan symbols from MoltenVK) ---
        void* vkLib = dlopen("@rpath/libMoltenVK.dylib", RTLD_NOLOAD);
        if (vkLib) {
            void* vkCreate = dlsym(vkLib, "vkCreateInstance");
            void* vkGetProc = dlsym(vkLib, "vkGetInstanceProcAddr");
            NSLog(@"[EGLBridge] DIAG MoltenVK vkCreateInstance=%p vkGetInstanceProcAddr=%p", vkCreate, vkGetProc);
            dlclose(vkLib);
        }

        // --- Test GL functions (via MobileGL dlsym, bypassing flat_namespace collision) ---
        typedef const unsigned char* (*glGetStringFn)(unsigned int);
        typedef int (*glGetErrorFn)(void);
        typedef void (*glGetIntegervFn)(unsigned int, int*);
        glGetStringFn testGetString = (glGetStringFn)resolve_gl("glGetString");
        glGetErrorFn testGetError = (glGetErrorFn)resolve_gl("glGetError");
        glGetIntegervFn testGetIntegerv = (glGetIntegervFn)resolve_gl("glGetIntegerv");
        NSLog(@"[EGLBridge] DIAG resolve_gl: glGetError=%p glGetString=%p glGetIntegerv=%p",
              testGetError, testGetString, testGetIntegerv);

        if (testGetError) NSLog(@"[EGLBridge] DIAG glGetError()=0x%x", testGetError());
        if (testGetIntegerv) {
            // Query the real integer version (GL_MAJOR/MINOR_VERSION), not
            // GL_VERSION (0x1F02, string-only — Integerv on it always yields
            // INVALID_ENUM 0x500 and confuses log triage).
            int major = 0, minor = 0;
            testGetIntegerv(0x821B /* GL_MAJOR_VERSION */, &major);
            testGetIntegerv(0x821C /* GL_MINOR_VERSION */, &minor);
            EGLint glErr = testGetError ? testGetError() : -1;
            NSLog(@"[EGLBridge] DIAG GL_VERSION(int)=%d.%d err=0x%x", major, minor, glErr);
        }
        if (testGetString) {
            const unsigned char* ver = testGetString(0x1F02 /* GL_VERSION */);
            NSLog(@"[EGLBridge] DIAG GL_VERSION(str)=%s", ver ? (const char*)ver : "(null)");
            const unsigned char* vendor = testGetString(0x1F00 /* GL_VENDOR */);
            NSLog(@"[EGLBridge] DIAG GL_VENDOR=%s", vendor ? (const char*)vendor : "(null)");
            const unsigned char* renderer = testGetString(0x1F01 /* GL_RENDERER */);
            NSLog(@"[EGLBridge] DIAG GL_RENDERER=%s", renderer ? (const char*)renderer : "(null)");
        }
    } else {
        NSLog(@"[EGLBridge] eglMakeCurrent returned with error: 0x%x", handle.eglGetError());
    }
}

// Post-frame GL state at swap time. The GUI-missing bug has the GUI draws
// submitted (MGTEX lines interleaved) but invisible, so the interesting
// question is where the LAST pass of the frame left the pipeline: a non-zero
// draw framebuffer (GUI rendered into a texture, never composited), a clipped
// viewport/scissor, or a stale program. Also dumps the per-unit TEXTURE_2D
// bindings the final draw sampled.
static void diag_dump_gl_state(int swapCount) {
    typedef void (*glGetIntegervFn)(unsigned int, int *);
    typedef unsigned char (*glIsEnabledFn)(unsigned int);
    typedef unsigned int (*glGetErrorFn)(void);
    typedef unsigned int (*glCheckFramebufferStatusFn)(unsigned int);
    static glGetIntegervFn getIntegerv = NULL;
    static glIsEnabledFn isEnabled = NULL;
    static glGetErrorFn getError = NULL;
    static glCheckFramebufferStatusFn checkFramebufferStatus = NULL;
    if (!getIntegerv) {
        getIntegerv = (glGetIntegervFn)resolve_gl("glGetIntegerv");
        isEnabled = (glIsEnabledFn)resolve_gl("glIsEnabled");
        getError = (glGetErrorFn)resolve_gl("glGetError");
        checkFramebufferStatus = (glCheckFramebufferStatusFn)resolve_gl("glCheckFramebufferStatus");
    }
    if (!getIntegerv) {
        NSLog(@"EGLBridge: [state #%d] no glGetIntegerv", swapCount);
        return;
    }
    int vp[4] = { -1, -1, -1, -1 }, sc[4] = { -1, -1, -1, -1 };
    int drawFB = -1, readFB = -1, prog = -1, activeTex = 0, vao = -1, readBuf = -1;
    getIntegerv(0x0BA2 /*GL_VIEWPORT*/, vp);
    getIntegerv(0x0C10 /*GL_SCISSOR_BOX*/, sc);
    getIntegerv(0x8CA6 /*GL_DRAW_FRAMEBUFFER_BINDING*/, &drawFB);
    getIntegerv(0x8CAA /*GL_READ_FRAMEBUFFER_BINDING*/, &readFB);
    getIntegerv(0x8B8D /*GL_CURRENT_PROGRAM*/, &prog);
    getIntegerv(0x84E0 /*GL_ACTIVE_TEXTURE*/, &activeTex);
    getIntegerv(0x85B5 /*GL_VERTEX_ARRAY_BINDING*/, &vao);
    getIntegerv(0x0C02 /*GL_READ_BUFFER*/, &readBuf);
    int blend = isEnabled ? (int)isEnabled(0x0BE2 /*GL_BLEND*/) : -1;
    int depthTest = isEnabled ? (int)isEnabled(0x0B71 /*GL_DEPTH_TEST*/) : -1;
    int scissorTest = isEnabled ? (int)isEnabled(0x0C11 /*GL_SCISSOR_TEST*/) : -1;
    int cullFace = isEnabled ? (int)isEnabled(0x0B44 /*GL_CULL_FACE*/) : -1;
    int depthMask = -1;
    getIntegerv(0x0B72 /*GL_DEPTH_WRITEMASK*/, &depthMask);

    // Reading per-unit bindings needs each unit active; restore the game's
    // active unit afterwards so the probe cannot perturb the next frame.
    typedef void (*glActiveTextureFn)(unsigned int);
    static glActiveTextureFn activeTexture = NULL;
    if (!activeTexture) activeTexture = (glActiveTextureFn)resolve_gl("glActiveTexture");
    int texUnits[4] = { -1, -1, -1, -1 };
    if (activeTexture) {
        for (int u = 0; u < 4; u++) {
            activeTexture(0x84C0 /*GL_TEXTURE0*/ + (unsigned int)u);
            getIntegerv(0x8069 /*GL_TEXTURE_BINDING_2D*/, &texUnits[u]);
        }
        activeTexture((unsigned int)(activeTex > 0 ? activeTex : 0x84C0));
    }
    NSLog(@"EGLBridge: [state #%d] viewport=%d,%d %dx%d scissor=%d,%d %dx%d scissorTest=%d blend=%d depthTest=%d depthMask=%d cull=%d drawFB=%d readFB=%d readBuf=0x%x prog=%d vao=%d activeTex=0x%x tex2D=[%d,%d,%d,%d] err=0x%x fbStatus=0x%x",
          swapCount, vp[0], vp[1], vp[2], vp[3], sc[0], sc[1], sc[2], sc[3],
          scissorTest, blend, depthTest, depthMask, cullFace, drawFB, readFB,
          (unsigned int)readBuf, prog, vao, (unsigned int)activeTex,
          texUnits[0], texUnits[1], texUnits[2], texUnits[3],
          getError ? getError() : 0,
          checkFramebufferStatus ? checkFramebufferStatus(0x8D40 /*GL_FRAMEBUFFER*/) : 0);

    // The GUI is drawn from separate buffers in MC 26; bindings of the colour
    // write mask tell us if a pass left colour writing disabled.
    int colorMask[4] = { -1, -1, -1, -1 };
    getIntegerv(0x0C23 /*GL_COLOR_WRITEMASK*/, colorMask);
    NSLog(@"EGLBridge: [state #%d] colorMask=%d,%d,%d,%d", swapCount,
          colorMask[0], colorMask[1], colorMask[2], colorMask[3]);
}

// Force the GLES command stream to complete before probing pixel content.
static void diag_finish(void) {
    typedef void (*glFinishFn)(void);
    static glFinishFn finish = NULL;
    if (!finish) finish = (glFinishFn)resolve_gl("glFinish");
    if (finish) finish();
}

static void diag_read_pixels(EGLint w, EGLint h) {
    if (w <= 0 || h <= 0) {
        // Window surfaces report 0x0 before tglHostAttachMetalLayer /
        // tglHostResizeMetalLayer mirrors the drawable size (and old dylibs
        // on device may still lack that fix). Probing (0,0)/(-1,-1) then
        // always yields INVALID_FRAMEBUFFER_OPERATION with untouched 0xAB..
        // pattern — pure log noise. Skip; tgles_probe_diagnostics already
        // falls back to the CAMetalLayer size for the authoritative pixels.
        NSLog(@"EGLBridge: [readback] skipped, egl surface %dx%d has no size (window surface, see TGLES bridge pixels)", w, h);
        return;
    }
    typedef void (*glReadPixelsFn)(int, int, int, int, unsigned int, unsigned int, void*);
    typedef unsigned int (*glGetErrorFn)(void);
    static glReadPixelsFn readPixels = NULL;
    static glGetErrorFn getError = NULL;
    if (!readPixels) {
        readPixels = (glReadPixelsFn)resolve_gl("glReadPixels");
        getError = (glGetErrorFn)resolve_gl("glGetError");
    }
    if (!readPixels) {
        NSLog(@"EGLBridge: [readback] no glReadPixels");
        return;
    }
    // Readback must see the finished frame, not queued GLES commands.
    diag_finish();
    // 5x3 grid (coords in each tag): menu/loading content can occupy any
    // band — the old 3 fixed points only ever saw splash corners + center.
    const int cols = 5, rows = 3;
    for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++) {
            const int x = (int)((long long)(w - 1) * c / (cols - 1));
            const int y = (int)((long long)(h - 1) * r / (rows - 1));
            unsigned char px[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
            readPixels(x, y, 1, 1, 0x1908 /*GL_RGBA*/, 0x1401 /*GL_UNSIGNED_BYTE*/, px);
            NSLog(@"EGLBridge: [readback @%d,%d] R=%u G=%u B=%u A=%u err=0x%x",
                  x, y, px[0], px[1], px[2], px[3], getError ? getError() : 0);
        }
    }
    typedef void (*glBindFramebufferFn)(unsigned int, unsigned int);
    typedef void (*glGetIntegervFn)(unsigned int, int *);
    static glBindFramebufferFn bindFB = NULL;
    static glGetIntegervFn getIntegerv = NULL;
    if (!bindFB) {
        bindFB = (glBindFramebufferFn)resolve_gl("glBindFramebuffer");
        getIntegerv = (glGetIntegervFn)resolve_gl("glGetIntegerv");
    }
    if (bindFB) {
        // Save the game's READ_FRAMEBUFFER binding and restore it afterwards
        // so the probe can never disturb game rendering or leave a GL error
        // behind for the game's own glGetError checks.
        int prevReadFB = 0;
        // GL_READ_FRAMEBUFFER_BINDING is 0x8CAA; 0x8CA6 is the DRAW binding.
        if (getIntegerv) getIntegerv(0x8CAA /*GL_READ_FRAMEBUFFER_BINDING*/, &prevReadFB);
        // Probe the game's own framebuffers: the [MGDRAW] trace showed the GUI
        // drawn into fbo 4 (the main target read by the present), so compare
        // the hotbar point read from fbo 4 against the window read above.
        const int probeTargets[2] = { 2, 4 };
        const char* probeTags[2] = { "fb2", "fb4" };
        for (int t = 0; t < 2; t++) {
            // GL y=0 is the bottom. (1103,0) = hotbar centre, (1103,1241) =
            // screen centre (crosshair), (0,1241) = top-left.
            const int probeX[3] = { 1103, 1103, 0 };
            const int probeY[3] = { 0, 1241, 1241 };
            for (int p = 0; p < 3; p++) {
                unsigned char px2[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
                bindFB(0x8CA8 /*GL_READ_FRAMEBUFFER*/, (unsigned int)probeTargets[t]);
                readPixels(probeX[p], probeY[p], 1, 1, 0x1908 /*GL_RGBA*/, 0x1401 /*GL_UNSIGNED_BYTE*/, px2);
                NSLog(@"EGLBridge: [readback-%s @%d,%d] R=%u G=%u B=%u A=%u err=0x%x",
                      probeTags[t], probeX[p], probeY[p], px2[0], px2[1], px2[2], px2[3],
                      getError ? getError() : 0);
            }
        }
        bindFB(0x8CA8 /*GL_READ_FRAMEBUFFER*/, (unsigned int)prevReadFB);
        // Drain any error the probe itself produced.
        if (getError) while (getError() != 0) {}
    }
}

// Staged, eye-visible calibration of the presentation path. Readbacks kept
// disagreeing with GL logic (a raw magenta clear on FB0 read back the old
// pixels), so each stage makes the PHYSICAL screen carry the answer:
//   #120: paint FB0 magenta raw, bind READ/DRAW FF0 first, verify the clear
//         colour was accepted, and deliberately LEAVE it set. Every following
//         game frame-start clear(16640) re-uses it, so the screen must show
//         magenta if FB0 writes reach the drawable and present is alive.
//   #121/#129/#480: read FB0 back (does magenta live in the drawable?).
//   #700..#1090: raw glBlitFramebuffer FBO4 (game menu target) -> FB0, top
//         band. Screen: sky-blue band over magenta = both present and FBO4
//         content are fine and only the game's own composite draw is lost.
//   #802: restore the pre-test clear colour (screen returns to dark blue).
//   #800/#1200: readbacks around the restore.
// All calls are raw ANGLE (bypass gl4es' own caches on purpose); errors are
// drained so later frames never see our probes.
static void diag_present_test(int swapCount, EGLint w, EGLint h) {
    if (w <= 0 || h <= 0) return;
    typedef void (*glClearColorFn)(float, float, float, float);
    typedef void (*glClearFn)(unsigned int);
    typedef void (*glGetFloatvFn)(unsigned int, float *);
    typedef void (*glGetIntegervFn)(unsigned int, int *);
    typedef void (*glReadPixelsFn)(int, int, int, int, unsigned int, unsigned int, void *);
    typedef unsigned int (*glGetErrorFn)(void);
    typedef void (*glFinishFn)(void);
    typedef void (*glBindFramebufferFn)(unsigned int, unsigned int);
    typedef void (*glBlitFramebufferFn)(int, int, int, int, int, int, int, int, unsigned int, unsigned int);
    typedef void (*glGetTexLevelParameterivFn)(unsigned int, int, unsigned int, int *);
    static glClearColorFn clearColor = NULL;
    static glClearFn clear = NULL;
    static glGetFloatvFn getFloatv = NULL;
    static glGetIntegervFn getIntegerv = NULL;
    static glReadPixelsFn readPixels = NULL;
    static glGetErrorFn getError = NULL;
    static glFinishFn finish = NULL;
    static glBindFramebufferFn bindFB = NULL;
    static glBlitFramebufferFn blitFB = NULL;
    static glGetTexLevelParameterivFn texLevelParam = NULL;
    static float savedClear[4] = { 0.0f, 0.0625f, 0.125f, 1.0f };
    static BOOL haveSavedClear = NO;
    if (!clearColor) {
        clearColor = (glClearColorFn)resolve_gl("glClearColor");
        clear = (glClearFn)resolve_gl("glClear");
        getFloatv = (glGetFloatvFn)resolve_gl("glGetFloatv");
        getIntegerv = (glGetIntegervFn)resolve_gl("glGetIntegerv");
        readPixels = (glReadPixelsFn)resolve_gl("glReadPixels");
        getError = (glGetErrorFn)resolve_gl("glGetError");
        finish = (glFinishFn)resolve_gl("glFinish");
        bindFB = (glBindFramebufferFn)resolve_gl("glBindFramebuffer");
        blitFB = (glBlitFramebufferFn)resolve_gl("glBlitFramebuffer");
        texLevelParam = (glGetTexLevelParameterivFn)resolve_gl("glGetTexLevelParameteriv");
    }
    if (!clearColor || !clear || !readPixels || !getIntegerv || !bindFB) return;
    const int cx = (int)(w / 2), cy = (int)(h / 2);

    // Keep the magenta calibration alive: re-assert every swap before the
    // game's next frame-start clear would read this state back.
    if (swapCount >= 121 && swapCount <= 480) clearColor(1.0f, 0.0f, 1.0f, 1.0f);

    if (swapCount == 120) {
        int drawFB = -1, readFB = -1;
        getIntegerv(0x8CA6 /*GL_DRAW_FRAMEBUFFER_BINDING*/, &drawFB);
        getIntegerv(0x8CAA /*GL_READ_FRAMEBUFFER_BINDING*/, &readFB);
        float beforeSet[4] = { -1.0f, -1.0f, -1.0f, -1.0f };
        if (getFloatv) {
            getFloatv(0x0C22 /*GL_COLOR_CLEAR_VALUE*/, beforeSet);
            memcpy(savedClear, beforeSet, sizeof(savedClear));
            haveSavedClear = YES;
        }
        clearColor(1.0f, 0.0f, 1.0f, 1.0f);
        float afterSet[4] = { -1.0f, -1.0f, -1.0f, -1.0f };
        if (getFloatv) getFloatv(0x0C22, afterSet);
        bindFB(0x8CA8 /*GL_READ_FRAMEBUFFER*/, 0);
        bindFB(0x8CA9 /*GL_DRAW_FRAMEBUFFER*/, 0);
        clear(0x4000 /*GL_COLOR_BUFFER_BIT*/);
        if (finish) finish();
        unsigned char c[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        unsigned char k[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        readPixels(cx, cy, 1, 1, 0x1908 /*GL_RGBA*/, 0x1401 /*GL_UNSIGNED_BYTE*/, c);
        readPixels(2, 2, 1, 1, 0x1908, 0x1401, k);
        NSLog(@"EGLBridge: [present-test #120] size=%dx%d drawFB=%d readFB=%d clearBefore=(%.3f,%.3f,%.3f,%.3f) afterSet=(%.3f,%.3f,%.3f,%.3f) center=%u,%u,%u,%u corner=%u,%u,%u,%u err=0x%x => screen MAGENTA from here",
              w, h, drawFB, readFB,
              beforeSet[0], beforeSet[1], beforeSet[2], beforeSet[3],
              afterSet[0], afterSet[1], afterSet[2], afterSet[3],
              c[0], c[1], c[2], c[3], k[0], k[1], k[2], k[3],
              getError ? getError() : 0);
        // Keep magenta set on purpose: the next game frame-start clear reuses it.
        return;
    }

    if (swapCount == 121 || swapCount == 129 || swapCount == 480 ||
        swapCount == 800 || swapCount == 802 || swapCount == 1200) {
        bindFB(0x8CA8 /*GL_READ_FRAMEBUFFER*/, 0);
        bindFB(0x8CA9 /*GL_DRAW_FRAMEBUFFER*/, 0);
        unsigned char c[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        unsigned char k[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        readPixels(cx, cy, 1, 1, 0x1908, 0x1401, c);
        readPixels(2, 2, 1, 1, 0x1908, 0x1401, k);
        float now[4] = { -1.0f, -1.0f, -1.0f, -1.0f };
        if (getFloatv) getFloatv(0x0C22, now);
        NSLog(@"EGLBridge: [present-test #%d] center=%u,%u,%u,%u corner=%u,%u,%u,%u clearColorNow=(%.3f,%.3f,%.3f,%.3f) err=0x%x",
              swapCount, c[0], c[1], c[2], c[3], k[0], k[1], k[2], k[3],
              now[0], now[1], now[2], now[3], getError ? getError() : 0);
        if (swapCount == 802 && haveSavedClear) {
            clearColor(savedClear[0], savedClear[1], savedClear[2], savedClear[3]);
            NSLog(@"EGLBridge: [present-test #802] clear colour restored to (%.3f,%.3f,%.3f,%.3f)",
                  savedClear[0], savedClear[1], savedClear[2], savedClear[3]);
        }
        if (getError) while (getError() != 0) {}
        return;
    }

    if (swapCount >= 700 && swapCount <= 1090 && blitFB) {
        // FBO4 is the game's menu target (panorama verified there by readback).
        int boundTex = 0;
        getIntegerv(0x8069 /*GL_TEXTURE_BINDING_2D*/, &boundTex);
        int texW = -1, texH = -1;
        if (boundTex && texLevelParam) {
            texLevelParam(0x0DE1 /*GL_TEXTURE_2D*/, 0, 0x1000 /*GL_TEXTURE_WIDTH*/, &texW);
            texLevelParam(0x0DE1, 0, 0x1001 /*GL_TEXTURE_HEIGHT*/, &texH);
        }
        int srcY0 = (texH >= (int)h) ? (texH - (int)h) : 0;
        bindFB(0x8CA8, 4);
        unsigned char src[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        readPixels(cx, srcY0 + cy, 1, 1, 0x1908, 0x1401, src);
        bindFB(0x8CA9, 0);
        blitFB(0, srcY0, (int)w, srcY0 + (int)h, 0, 0, (int)w, (int)h,
               0x4000 /*GL_COLOR_BUFFER_BIT*/, 0x2600 /*GL_NEAREST*/);
        unsigned int blitErr = getError ? getError() : 0;
        bindFB(0x8CA8, 0);
        if (finish) finish();
        unsigned char dc[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        unsigned char dk[4] = { 0xAB, 0xCD, 0xEF, 0x12 };
        readPixels(cx, cy, 1, 1, 0x1908, 0x1401, dc);
        readPixels(2, 2, 1, 1, 0x1908, 0x1401, dk);
        if (swapCount == 700 || swapCount == 701)
            NSLog(@"EGLBridge: [present-test #%d] blit fbo4->fb0 tex=%d %dx%d srcY0=%d srcSample=%u,%u,%u,%u blitErr=0x%x dstCenter=%u,%u,%u,%u dstCorner=%u,%u,%u,%u",
                  swapCount, boundTex, texW, texH, srcY0,
                  src[0], src[1], src[2], src[3], blitErr,
                  dc[0], dc[1], dc[2], dc[3], dk[0], dk[1], dk[2], dk[3]);
        if (getError) while (getError() != 0) {}
        return;
    }
}

// Encode the frame that is about to be presented as a base64 PNG in the log.
// A user screenshot alone cannot tell "game draws a dark frame" from "present
// shows the wrong buffer"; the raw FB0 readback can.
static void diag_dump_thumbnail(int swapCount) {
    typedef void (*glReadPixelsFn)(int, int, int, int, unsigned int, unsigned int, void *);
    typedef unsigned int (*glGetErrorFn)(void);
    static glReadPixelsFn readPixels = NULL;
    static glGetErrorFn getError = NULL;
    if (!readPixels) {
        readPixels = (glReadPixelsFn)resolve_gl("glReadPixels");
        getError = (glGetErrorFn)resolve_gl("glGetError");
    }
    if (!readPixels || !currentBundle) return;
    EGLint w = 0, h = 0;
    handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_WIDTH, &w);
    handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_HEIGHT, &h);
    if (w <= 0 || h <= 0) return;
    unsigned char *full = malloc((size_t)w * (size_t)h * 4);
    if (!full) return;
    readPixels(0, 0, w, h, 0x1908 /*GL_RGBA*/, 0x1401 /*GL_UNSIGNED_BYTE*/, full);
    while (getError && getError() != 0) {}
    const int tw = 128, th = 72;
    unsigned char *small = malloc((size_t)tw * th * 4);
    if (!small) { free(full); return; }
    for (int y = 0; y < th; ++y) {
        int srcY = (int)((long long)(h - 1) - (long long)y * (h - 1) / (th - 1));
        for (int x = 0; x < tw; ++x) {
            int srcX = (int)((long long)x * (w - 1) / (tw - 1));
            const unsigned char *s = full + ((size_t)srcY * (size_t)w + (size_t)srcX) * 4;
            unsigned char *d = small + ((size_t)y * tw + (size_t)x) * 4;
            d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = 255;
        }
    }
    free(full);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, small, (size_t)tw * th * 4, NULL);
    CGImageRef cg = CGImageCreate(tw, th, 8, 32, tw * 4, cs,
                                  kCGImageAlphaNoneSkipLast | kCGBitmapByteOrderDefault,
                                  provider, NULL, false, kCGRenderingIntentDefault);
    NSData *png = nil;
    if (cg) {
        UIImage *img = [UIImage imageWithCGImage:cg];
        png = UIImagePNGRepresentation(img);
        CGImageRelease(cg);
    }
    if (provider) CGDataProviderRelease(provider);
    CGColorSpaceRelease(cs);
    if (!png) { free(small); return; }
    NSString *b64 = [png base64EncodedStringWithOptions:0];
    NSLog(@"EGLBridge: [thumb #%d] fb=%dx%d png_bytes=%lu b64_chars=%lu",
          swapCount, (int)w, (int)h, (unsigned long)png.length, (unsigned long)b64.length);
    const NSUInteger chunk = 4000;
    for (NSUInteger i = 0; i < b64.length; i += chunk) {
        NSUInteger len = MIN(chunk, b64.length - i);
        NSLog(@"EGLBridge: [thumb #%d] %@", swapCount, [b64 substringWithRange:NSMakeRange(i, len)]);
    }
    free(small);
}

// UIKit/CAMetalLayer audit. The splash frame presents through the SAME EGL
// window surface as the menu, so if present really works and the screen is
// still black, the layer/view that EGL targets must have changed or gone
// invisible between swap #1 and the render loop. This logs the layer pointer
// at both points (plus window/key/hidden/opacity/geometry) so the log alone
// tells which side is lying: GL present or the iOS view hierarchy.
static void diag_surface_ui_state(int swapCount) {
    if (swapCount != 1 && swapCount != 2 && swapCount != 50 &&
        swapCount != 100 && swapCount != 300 && swapCount != 700) {
        return;
    }
    GameSurfaceView *sv = SurfaceViewController.surface;
    if (!sv) {
        NSLog(@"EGLBridge: [ui-state #%d] SurfaceViewController.surface == nil", swapCount);
        return;
    }
    CALayer *layer = sv.layer;
    UIWindow *win = sv.window;
    CGSize screenPt = UIScreen.mainScreen.bounds.size;
    NSLog(@"EGLBridge: [ui-state #%d] view=%p %@ hidden=%d alpha=%.2f frame=%@ bounds=%@ window=%p %@ winHidden=%d key=%d level=%.1f screen=%.0fx%.0f",
          swapCount, sv, NSStringFromClass(sv.class), sv.hidden, sv.alpha,
          NSStringFromCGRect(sv.frame), NSStringFromCGRect(sv.bounds),
          win, win ? NSStringFromClass(win.class) : @"nil",
          win ? win.hidden : -1, win ? win.isKeyWindow : -1,
          win ? win.windowLevel : 0.0, screenPt.width, screenPt.height);
    int pixelFormat = -1;
    if ([layer isKindOfClass:CAMetalLayer.class]) {
        pixelFormat = (int)((CAMetalLayer *)layer).pixelFormat;
    }
    NSLog(@"EGLBridge: [ui-state #%d] layer=%p %@ superlayer=%p %@ hidden=%d opacity=%.2f bounds=%@ position=%@ drawableSize=%.0fx%.0f contentsScale=%.2f pixelFormat=%d opaque=%d",
          swapCount, layer, NSStringFromClass(layer.class), layer.superlayer,
          layer.superlayer ? NSStringFromClass(layer.superlayer.class) : @"nil",
          layer.hidden, layer.opacity,
          NSStringFromCGRect(layer.bounds), NSStringFromCGPoint(layer.position),
          layer.contentsScale, layer.contentsScale,
          pixelFormat, layer.opaque);
    if ([layer isKindOfClass:CAMetalLayer.class]) {
        CAMetalLayer *ml = (CAMetalLayer *)layer;
        int maxDrawables = -1;
        if ([ml respondsToSelector:@selector(maximumDrawableCount)]) {
            maxDrawables = (int)ml.maximumDrawableCount;
        }
        NSLog(@"EGLBridge: [ui-state #%d] metalLayer=%p device=%p framebufferOnly=%d presentsWithTransaction=%d allowsTimeout=%d maxDrawables=%d displaySync?=n/a",
              swapCount, ml, (__bridge void *)ml.device, ml.framebufferOnly,
              ml.presentsWithTransaction, ml.allowsNextDrawableTimeout, maxDrawables);
    }
    UIView *v = sv.superview;
    for (int i = 0; v && i < 5; i++, v = v.superview) {
        UIColor *bg = v.backgroundColor;
        CGFloat bgAlpha = 0.0;
        if (bg && CGColorGetNumberOfComponents(bg.CGColor) >= 4) {
            bgAlpha = CGColorGetAlpha(bg.CGColor);
        }
        NSLog(@"EGLBridge: [ui-state #%d] ancestor[%d] %@ hidden=%d alpha=%.2f frame=%@ bgAlpha=%.2f",
              swapCount, i, NSStringFromClass(v.class), v.hidden, v.alpha,
              NSStringFromCGRect(v.frame), bgAlpha);
    }
}

void gl_swap_buffers() {
    if (!currentBundle) return;
    static int swapCount = 0;
    swapCount++;
    // One finished render frame, whatever EGL backend sits underneath (TGLES,
    // ANGLE Metal/Vulkan, GL4ES, MobileGL/MobileGlues). Counted here, not by
    // inspecting Core Animation, so the FPS widget follows the render loop.
    pojavNoteRenderFrame();
    // Runs on the render thread with the GL context current: keep the fence
    // entry points in LWJGL's capability table pointing at our shim (the
    // renderer does not export them, so LWJGL installs a "missing function"
    // stub that makes glFenceSync return 0 and Embeddium abort).
    {
        extern void PLPatchGLSyncTable(void);
        PLPatchGLSyncTable();
    }
    tgles_watchdog_note_swap(swapCount);
    // TGLES: re-attach if the surface layer was recreated since the attach
    // (rotation / external display / re-parenting). Pointer compare per swap
    // is trivial; the attach itself runs only on change.
    tgles_ensure_attached();
    if (EGLRenderLogEnabled() &&
        (swapCount == 2 || swapCount == 3 || swapCount == 4 || swapCount == 5 ||
         swapCount == 10 || swapCount == 20 || swapCount == 50 || swapCount == 60 ||
         swapCount == 100 || swapCount == 150 || swapCount == 200 || swapCount == 300 ||
         swapCount == 400 || swapCount == 600)) {
        EGLint w = 0, h = 0;
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_WIDTH, &w);
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_HEIGHT, &h);
        if (w <= 0 || h <= 0) {
            // Frontend SurfaceObject may still be 0x0 if backend attach has
            // not published size yet; probe the CAMetalLayer for real pixels.
            CALayer *layer3 = SurfaceViewController.surface.layer;
            if ([layer3 isKindOfClass:CAMetalLayer.class]) {
                CAMetalLayer *ml3 = (CAMetalLayer *)layer3;
                CGFloat sc3 = ml3.contentsScale > 0 ? ml3.contentsScale : UIScreen.mainScreen.scale;
                w = (EGLint)MAX(2, ml3.bounds.size.width * sc3);
                h = (EGLint)MAX(2, ml3.bounds.size.height * sc3);
            }
        }
        NSLog(@"EGLBridge: [readback] egl surface %dx%d before swap #%d", w, h, swapCount);
        diag_dump_gl_state(swapCount);
        diag_read_pixels(w, h);
        if (swapCount == 60 || swapCount == 150 || swapCount == 400)
            diag_dump_thumbnail(swapCount);
        // TGLES bridge-side pixels + (at #600) gap ledger: tells black-screen
        // apart (TGLES draws nothing vs present never reaches the screen).
        tgles_probe_diagnostics(swapCount);
    }
    if (EGLPresentTestEnabled() && swapCount >= 120 && swapCount <= 1300) {
        // ~5s magenta window (2-7s after the render loop starts): if the
        // screen never turns magenta, present is broken; if it does, the
        // black/mis-composited menu points at the draw path.
        EGLint pw = 0, ph = 0;
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_WIDTH, &pw);
        handle.eglQuerySurface(g_EglDisplay, currentBundle->gl.surface, EGL_HEIGHT, &ph);
        if (pw <= 0 || ph <= 0) {
            CALayer *layer4 = SurfaceViewController.surface.layer;
            if ([layer4 isKindOfClass:CAMetalLayer.class]) {
                CAMetalLayer *ml4 = (CAMetalLayer *)layer4;
                CGFloat sc4 = ml4.contentsScale > 0 ? ml4.contentsScale : UIScreen.mainScreen.scale;
                pw = (EGLint)MAX(2, ml4.bounds.size.width * sc4);
                ph = (EGLint)MAX(2, ml4.bounds.size.height * sc4);
            }
        }
        diag_present_test(swapCount, pw, ph);
    }
    // Bracket the swap. The game's own "Post render" check sees 0x501 every
    // frame while every other GL call in the loop is error-free, so the error
    // must originate (or be dropped) inside ANGLE's eglSwapBuffers. The
    // timing + current-surface fields also tell a real present (waits for a
    // drawable) from a no-op/failed one.
    typedef unsigned int (*glGetErrorFn)(void);
    static glGetErrorFn swapGetError = NULL;
    unsigned int glErrBeforeSwap = 0;
    if (EGLRenderLogEnabled()) {
        if (!swapGetError) swapGetError = (glGetErrorFn)resolve_gl("glGetError");
        if (swapGetError) glErrBeforeSwap = swapGetError();
    }
    CFTimeInterval swapStart = CACurrentMediaTime();
    EGLBoolean swapOk = handle.eglSwapBuffers(g_EglDisplay, currentBundle->gl.surface);
    CFTimeInterval swapMs = (CACurrentMediaTime() - swapStart) * 1000.0;
    EGLint swapEglErr = 0;
    if (!swapOk) swapEglErr = handle.eglGetError();
    unsigned int glErrAfterSwap = 0;
    if (EGLRenderLogEnabled() && swapGetError) glErrAfterSwap = swapGetError();
    if (EGLRenderLogEnabled()) {
        NSLog(@"EGLBridge: [swap #%d] ok=%d glErrBefore=0x%x glErrAfter=0x%x eglErr=0x%x took=%.2fms ctx=%p draw=%p read=%p",
              swapCount, swapOk, glErrBeforeSwap, glErrAfterSwap, swapEglErr, swapMs,
              (void *)handle.eglGetCurrentContext(),
              (void *)handle.eglGetCurrentSurface(EGL_DRAW),
              (void *)handle.eglGetCurrentSurface(EGL_READ));
    } else if (!swapOk) {
        NSLog(@"eglSwapBuffers error 0x%x", swapEglErr);
    }
    // TGLES host error poll (render-log only): the backend's host swap runs
    // inside the frontend swap above on this same thread. A latched host
    // error (e.g. 0x3003 BAD_ALLOC from an empty TGLES Present) names the
    // failing stage; draining it also keeps stale errors out of later probes.
    if (EGLRenderLogEnabled() && tgles_is_active() && gTglesEglGetErrorFn) {
        int hostErr = gTglesEglGetErrorFn();
        if (hostErr != 0x3000 /*EGL_SUCCESS*/) {
            NSLog(@"[TGLES] host egl error after swap #%d: 0x%x (0x3003=BAD_ALLOC empty present, 0x300d=BAD_SURFACE, 0x300b=BAD_NATIVE_WINDOW)",
                  swapCount, hostErr);
        }
    }
}

void gl_swap_interval(int swapInterval) {
    handle.eglSwapInterval(g_EglDisplay, swapInterval);
}

void gl_terminate() {
    if (currentBundle) {
        handle.eglMakeCurrent(g_EglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        handle.eglDestroySurface(g_EglDisplay, currentBundle->gl.surface);
        handle.eglDestroyContext(g_EglDisplay, currentBundle->gl.context);
        free(currentBundle);
        currentBundle = nil;
    }
    handle.eglTerminate(g_EglDisplay);
    handle.eglReleaseThread();
}

void set_gl_bridge_tbl() {
    br_init = gl_init;
    br_init_context = (br_init_context_t) gl_init_context;
    br_make_current = (br_make_current_t) gl_make_current;
    br_swap_buffers = gl_swap_buffers;
    br_swap_interval = gl_swap_interval;
    br_terminate = gl_terminate;
}

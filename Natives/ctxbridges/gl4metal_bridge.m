#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <dlfcn.h>
#include <stdlib.h>

#include "bridge_tbl.h"
#include "gl4metal_bridge.h"
#include "SurfaceViewController.h"
#include "utils.h"
#include "GL4MetalConfig.h"

static void *g_gl4metalLib = NULL;
static unsigned char (*p_gl4metalInit)(void) = NULL;
static void (*p_glMakeCurrent)(void *) = NULL;
static void (*p_glSwapBuffers)(void) = NULL;
static void (*p_glSwapInterval)(int) = NULL;

static BOOL gl4metal_load(void) {
    if (g_gl4metalLib) {
        return p_gl4metalInit && p_glMakeCurrent && p_glSwapBuffers;
    }
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@ RENDERER_NAME_GL4METAL];
    g_gl4metalLib = dlopen(path.UTF8String, RTLD_LAZY | RTLD_GLOBAL);
    if (!g_gl4metalLib) {
        g_gl4metalLib = dlopen("@rpath/" RENDERER_NAME_GL4METAL, RTLD_LAZY | RTLD_GLOBAL);
    }
    if (!g_gl4metalLib) {
        NSLog(@"[GL4Metal] dlopen FAILED: %@ (%s)", path, dlerror());
        return NO;
    }

    p_gl4metalInit = dlsym(g_gl4metalLib, "gl4metalInit");
    p_glMakeCurrent = dlsym(g_gl4metalLib, "glMakeCurrent");
    p_glSwapBuffers = dlsym(g_gl4metalLib, "glSwapBuffers");
    p_glSwapInterval = dlsym(g_gl4metalLib, "glSwapInterval");
    if (!p_gl4metalInit || !p_glMakeCurrent || !p_glSwapBuffers) {
        NSLog(@"[GL4Metal] FATAL: required entry points missing (init=%p makeCurrent=%p swap=%p)",
              p_gl4metalInit, p_glMakeCurrent, p_glSwapBuffers);
        return NO;
    }
    return YES;
}

static bool gl4metal_init(void) {
    if (!gl4metal_load()) return false;
    [GL4MetalConfig applyEnvironmentFromPreferences];
    NSLog(@"[GL4Metal] %@", [GL4MetalConfig activeConfigSummary]);
    return true;
}

static BOOL gl4metal_ensure_initialized(void) {
    if (!p_gl4metalInit) return NO;
    if (!p_gl4metalInit()) {
        NSLog(@"[GL4Metal] gl4metalInit FAILED on thread %@", NSThread.currentThread);
        return NO;
    }
    return YES;
}

static basic_render_window_t *gl4metal_init_context(basic_render_window_t *share) {
    (void)share;
    if (!g_gl4metalLib && !gl4metal_init()) return NULL;

    CALayer *layer = SurfaceViewController.surface.layer;
    if (![layer isKindOfClass:CAMetalLayer.class]) {
        NSLog(@"[GL4Metal] surface layer is %@, not CAMetalLayer",
              NSStringFromClass(layer.class));
        return NULL;
    }
    if (!gl4metal_ensure_initialized()) return NULL;

    p_glMakeCurrent((__bridge void *)layer);
    basic_render_window_t *bundle = calloc(1, sizeof(basic_render_window_t));
    if (!bundle) {
        NSLog(@"[GL4Metal] failed to allocate context bundle");
        return NULL;
    }
    NSLog(@"[GL4Metal] context OK: layer=%p drawable=%.0fx%.0f",
          layer, layer.bounds.size.width, layer.bounds.size.height);
    return bundle;
}

static void gl4metal_make_current(basic_render_window_t *bundle) {
    if (!bundle) {
        currentBundle = NULL;
        return;
    }
    if (!g_gl4metalLib && !gl4metal_init()) {
        currentBundle = NULL;
        return;
    }
    CALayer *layer = SurfaceViewController.surface.layer;
    if (![layer isKindOfClass:CAMetalLayer.class]) {
        currentBundle = NULL;
        return;
    }
    if (!gl4metal_ensure_initialized()) {
        currentBundle = NULL;
        return;
    }
    p_glMakeCurrent((__bridge void *)layer);
    currentBundle = bundle;
}

static void gl4metal_swap_buffers(void) {
    if (!currentBundle || !p_glSwapBuffers) return;
    pojavNoteRenderFrame();
    p_glSwapBuffers();
}

static void gl4metal_swap_interval(int interval) {
    if (p_glSwapInterval) p_glSwapInterval(interval);
}

static void gl4metal_terminate(void) {
    currentBundle = NULL;
}

void set_gl4metal_bridge_tbl(void) {
    br_init = gl4metal_init;
    br_init_context = (br_init_context_t)gl4metal_init_context;
    br_make_current = (br_make_current_t)gl4metal_make_current;
    br_swap_buffers = gl4metal_swap_buffers;
    br_swap_interval = gl4metal_swap_interval;
    br_terminate = gl4metal_terminate;
}

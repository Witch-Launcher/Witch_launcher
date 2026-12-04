#pragma once

#import <Foundation/Foundation.h>

extern NSString *const SimpleFPEPrefSection;

@interface SimpleFPEConfig : NSObject

// SimpleFPEWrapper needs std::format's floating-point to_chars, which the
// system libc++ only ships from iOS 16.3. The dylib is built with that
// deployment target, so older systems must keep using the native renderer.
+ (BOOL)isSupportedOnThisDevice;

// Raw profile/global preference, independent of the selected renderer.
+ (BOOL)isPreferenceEnabled;

// SimpleFPEWrapper is a fixed-function GL compatibility layer over any EGL
// host with GLES 3.0+ or desktop GL 3.2+. The launcher currently routes it
// over MobileGL, MobileGlues, ANGLE/TinyANGLE, LTW and Mesa EGL.
+ (BOOL)isRendererSupported:(NSString *)renderer;

// Absolute path of the EGL front-end for a renderer, or nil when the renderer
// is not an EGL host (TGLMT, Metal, MoltenVK, OSMesa, ...).
+ (NSString *)eglLibraryPathForRenderer:(NSString *)renderer;

// Effective state used before launch: preference + device support + renderer.
+ (BOOL)isEnabledForCurrentProfile;
+ (void)applyEnvironmentFromPreferences;
+ (NSString *)activeConfigSummary;

@end

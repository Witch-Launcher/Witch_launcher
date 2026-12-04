#import "SimpleFPEConfig.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "ZinkConfig.h"
#import "utils.h"

NSString *const SimpleFPEPrefSection = @"simplefpe";

@implementation SimpleFPEConfig

+ (BOOL)isSupportedOnThisDevice {
    if (@available(iOS 16.3, *)) {
        NSString *path = [[NSBundle mainBundle].privateFrameworksPath
            stringByAppendingPathComponent:@ RENDERER_NAME_SIMPLEFPE];
        return [[NSFileManager defaultManager] fileExistsAtPath:path];
    }
    return NO;
}

+ (BOOL)isPreferenceEnabled {
    id enabled = [PLProfiles resolveKeyForCurrentProfile:@"simplefpe"];
    return [enabled boolValue];
}

+ (NSString *)normalizedRenderer:(NSString *)renderer {
    if ([renderer isEqualToString:@"auto"]) {
        return @ RENDERER_NAME_MTL_ANGLE;
    }
    return renderer;
}

+ (BOOL)isRendererSupported:(NSString *)renderer {
    renderer = [self normalizedRenderer:renderer];
    if ([renderer isEqualToString:@ RENDERER_NAME_MOBILEGL] ||
        [renderer isEqualToString:@ RENDERER_NAME_MOBILEGLUES] ||
        [renderer isEqualToString:@ RENDERER_NAME_MOBILEGLUES_OLD] ||
        [renderer isEqualToString:@ RENDERER_NAME_LTW] ||
        [renderer isEqualToString:@ RENDERER_NAME_MTL_ANGLE]) {
        return YES;
    }
    if ([renderer hasPrefix:@"libOSMesa"]) {
        return [ZinkConfig isZinkUsingEGL];
    }
    return NO;
}

+ (NSString *)eglLibraryPathForRenderer:(NSString *)renderer {
    if (![self isSupportedOnThisDevice]) {
        return nil;
    }
    renderer = [self normalizedRenderer:renderer];
    if (![self isRendererSupported:renderer]) {
        return nil;
    }

    NSString *name = nil;
    if ([renderer isEqualToString:@ RENDERER_NAME_MOBILEGL]) {
        name = @ RENDERER_NAME_MOBILEGL;
    } else if ([renderer isEqualToString:@ RENDERER_NAME_MOBILEGLUES]) {
        name = @ RENDERER_NAME_MOBILEGLUES;
    } else if ([renderer isEqualToString:@ RENDERER_NAME_MOBILEGLUES_OLD]) {
        name = @ RENDERER_NAME_MOBILEGLUES_OLD;
    } else if ([renderer isEqualToString:@ RENDERER_NAME_LTW]) {
        name = @ RENDERER_NAME_LTW;
    } else if ([renderer isEqualToString:@ RENDERER_NAME_MTL_ANGLE]) {
        name = [PLAngleBackend() isEqualToString:@"vulkan"]
            ? @"libEGL_angle_vulkan" : @"libEGL_angle_metal";
    } else if ([renderer hasPrefix:@"libOSMesa"]) {
        name = @"libEGL_Mesa26.dylib";
    }
    if (name.length == 0) {
        return nil;
    }

    NSString *path = [[NSBundle mainBundle].privateFrameworksPath
        stringByAppendingPathComponent:name];
    return [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}

+ (BOOL)isEnabledForCurrentProfile {
    if (![self isPreferenceEnabled] || ![self isSupportedOnThisDevice]) {
        return NO;
    }
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    return [self eglLibraryPathForRenderer:renderer] != nil;
}

+ (void)applyEnvironmentFromPreferences {
    if (![self isEnabledForCurrentProfile]) {
        unsetenv("SFPEW_EGL");
        return;
    }
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    NSString *eglPath = [self eglLibraryPathForRenderer:renderer];
    if (eglPath.length == 0) {
        unsetenv("SFPEW_EGL");
        return;
    }
    // The wrapper dlopens this exact library for EGL and every GL entry
    // point. The launcher creates/selects the context through the same
    // front-end (or a wrapper in front of it), so SFPEW sees the real
    // context and the application's GL calls stay on the same backend.
    setenv("SFPEW_EGL", eglPath.fileSystemRepresentation, 1);
    NSLog(@"[SimpleFPEConfig] SFPEW_EGL=%s", getenv("SFPEW_EGL"));
}

+ (NSString *)activeConfigSummary {
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    NSString *enabled = [self isEnabledForCurrentProfile] ? @"YES" : @"NO";
    NSString *supported = [self isSupportedOnThisDevice] ? @"YES" : @"NO";
    NSString *rendererOK = [self isRendererSupported:renderer] ? @"YES" : @"NO";
    NSString *backend = [self eglLibraryPathForRenderer:renderer] ?: @"(none)";
    return [NSString stringWithFormat:
        @"[SimpleFPE Config]\n"
        @"Renderer: %@\n"
        @"Enabled: %@ / Supported: %@ / Renderer compatible: %@\n"
        @"Backend: %@",
        renderer, enabled, supported, rendererOK, backend];
}

@end

#import "SimpleFPEConfig.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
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

+ (BOOL)isEnabledForCurrentProfile {
    if (![self isSupportedOnThisDevice]) {
        return NO;
    }
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    if (![renderer isEqualToString:@ RENDERER_NAME_MOBILEGL]) {
        return NO;
    }
    id enabled = [PLProfiles resolveKeyForCurrentProfile:@"simplefpe"];
    return [enabled boolValue];
}

+ (void)applyEnvironmentFromPreferences {
    if (![self isEnabledForCurrentProfile]) {
        unsetenv("SFPEW_EGL");
        return;
    }
    // The wrapper dlopens this exact library for EGL and every GL entry
    // point. gl_bridge loads the same file (RTLD_GLOBAL) for context
    // creation, so the wrapper's eglGetCurrentContext polling sees the
    // launcher-created context.
    NSString *mobileGLPath = [[NSBundle mainBundle].privateFrameworksPath
        stringByAppendingPathComponent:@ RENDERER_NAME_MOBILEGL];
    setenv("SFPEW_EGL", mobileGLPath.fileSystemRepresentation, 1);
    NSLog(@"[SimpleFPEConfig] SFPEW_EGL=%s", getenv("SFPEW_EGL"));
}

+ (NSString *)activeConfigSummary {
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    NSString *enabled = [self isEnabledForCurrentProfile] ? @"YES" : @"NO";
    NSString *supported = [self isSupportedOnThisDevice] ? @"YES" : @"NO";
    return [NSString stringWithFormat:
        @"[SimpleFPE Config]\n"
        @"Renderer: %@\n"
        @"Enabled: %@ / Supported: %@\n"
        @"Backend: %@",
        renderer, enabled, supported, @ RENDERER_NAME_MOBILEGL];
}

@end

#import "LauncherLogoManager.h"
#import "LauncherPreferences.h"
#import <TargetConditionals.h>

NSNotificationName const LauncherLogoDidChangeNotification = @"LauncherLogoDidChangeNotification";
NSString * const LauncherLogoStyleMinimal = @"minimal";
NSString * const LauncherLogoStyleClassic = @"classic";
static NSString * const kLauncherLogoStyleKey = @"launcher.logo_style";
static NSString * const kClassicAlternateIconName = @"AppIcon-WitchClassic";

@interface LauncherLogoManager ()
+ (void)applyAlternateIconName:(nullable NSString *)name attempt:(NSInteger)attempt;
@end

@implementation LauncherLogoManager

+ (NSString *)normalizedStyle:(id)style {
    if ([style isKindOfClass:[NSString class]] && [style isEqualToString:LauncherLogoStyleClassic]) {
        return LauncherLogoStyleClassic;
    }
    return LauncherLogoStyleMinimal;
}

+ (NSString *)currentStyle {
    return [self normalizedStyle:getPrefObject(kLauncherLogoStyleKey)];
}

+ (NSString *)imageNameForStyle:(id)style {
    if ([[self normalizedStyle:style] isEqualToString:LauncherLogoStyleClassic]) {
        return @"logo-dark";
    }
    return @"logo-minimal";
}

+ (UIImage *)imageForStyle:(id)style {
    UIImage *image = [UIImage imageNamed:[self imageNameForStyle:style]];
    return image ?: [UIImage imageNamed:@"logo-dark"];
}

+ (UIImage *)currentLogoImage {
    return [self imageForStyle:[self currentStyle]];
}

+ (void)handleSelectedStyle:(id)style {
    void (^apply)(void) = ^{
        NSString *normalized = [self normalizedStyle:style];
        setPrefObject(kLauncherLogoStyleKey, normalized);
        [[NSNotificationCenter defaultCenter] postNotificationName:LauncherLogoDidChangeNotification object:nil];
        [self applyAppIconForCurrentStyle];
    };
    if ([NSThread isMainThread]) {
        apply();
    } else {
        dispatch_async(dispatch_get_main_queue(), apply);
    }
}

+ (void)applyAppIconForCurrentStyle {
    NSString *style = [self currentStyle];
#if TARGET_OS_MACCATALYST
    (void)style;
    return;
#else
    if (@available(iOS 10.3, *)) {
        UIApplication *application = UIApplication.sharedApplication;
        if (!application) return;
        NSString *desired = [style isEqualToString:LauncherLogoStyleClassic] ? kClassicAlternateIconName : nil;
        NSString *current = application.alternateIconName;
        BOOL matches = (current == nil && desired == nil) || (current != nil && desired != nil && [current isEqualToString:desired]);
        if (matches) return;
        [self applyAlternateIconName:desired attempt:0];
    }
#endif
}

#if !TARGET_OS_MACCATALYST
+ (void)applyAlternateIconName:(nullable NSString *)name attempt:(NSInteger)attempt {
    void (^perform)(void) = ^{
        UIApplication *application = UIApplication.sharedApplication;
        if (!application) return;
        NSString *current = application.alternateIconName;
        BOOL matches = (current == nil && name == nil) || (current != nil && name != nil && [current isEqualToString:name]);
        if (matches) return;
        [application setAlternateIconName:name completionHandler:^(NSError * _Nullable error) {
            if (!error) {
                NSLog(@"[LauncherLogo] alternate icon set to %@", name ?: @"primary");
                return;
            }
            NSLog(@"[LauncherLogo] setAlternateIconName(%@) failed: %@", name ?: @"primary", error.localizedDescription);
            if (attempt >= 2) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * (attempt + 1) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self applyAlternateIconName:name attempt:attempt + 1];
            });
        }];
    };
    if ([NSThread isMainThread]) {
        perform();
    } else {
        dispatch_async(dispatch_get_main_queue(), perform);
    }
}
#endif

@end

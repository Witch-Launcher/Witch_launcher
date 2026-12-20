#import <UIKit/UIKit.h>

extern NSString * const AmethystBlurIntensityDidChangeNotification;

// TRUE REALTIME Gaussian frost: a UIVisualEffectView that live-blurs
// whatever is rendered behind it every frame (wallpaper, video, content).
// The intensity preference drives material thickness + readability tint,
// and works with or without a custom wallpaper (never black).
@interface AmethystBlurView : UIView

- (instancetype)initWithPrefKey:(NSString *)key;
// glassEligible is kept for call-site compatibility; when Liquid Glass is on
// every installed background uses glass (native iOS 26+, LiquidGlassKit below).
- (instancetype)initWithPrefKey:(NSString *)key glassEligible:(BOOL)glassEligible;
- (void)applyCurrentIntensity;

+ (void)installInView:(UIView *)containerView;
+ (void)installInView:(UIView *)containerView prefKey:(NSString *)key;
+ (void)installInView:(UIView *)containerView prefKey:(NSString *)key glassEligible:(BOOL)glassEligible;

+ (BOOL)blurEnabled;
+ (CGFloat)currentIntensity;
+ (BOOL)blurEnabledForKey:(NSString *)key;

@end

#import <UIKit/UIKit.h>

extern NSString * const LiquidGlassDidChangeNotification;
extern NSString * const kLiquidGlassTag;

@interface UIView (LiquidGlass)

// Native UIGlassEffect on iOS 26+, LiquidGlassKit on iOS 14-18.
+ (BOOL)lg_isAvailable;
+ (BOOL)lg_isNativeGlassAvailable;
+ (BOOL)lg_isEnabled;
+ (BOOL)lg_isFallbackGlassActive;
// YES when the iOS 14-18 custom renderer is configured to use the original
// CPU/Metal implementation instead of the GPU render-server path.
+ (BOOL)lg_usesCPURenderer;
// Pushes the launcher-owned preference into the renderer. Call after loading
// preferences and whenever general.liquid_glass_use_cpu changes.
+ (void)lg_setUsesCPURenderer:(BOOL)useCPU;
// Native iOS 26 helpers. Prefer lg_enableLiquidGlass... for cross-version use.
+ (UIVisualEffect *)lg_makeEffectWithTint:(UIColor *)tintColor;
+ (void)lg_configureGlassEffectView:(UIVisualEffectView *)effectView
                       cornerRadius:(CGFloat)radius
                      maskedCorners:(CACornerMask)maskedCorners API_AVAILABLE(ios(26.0));

// Applies a Liquid Glass background (native on iOS 26+, LiquidGlassKit below).
// The original background colour is remembered and restored when switched off.
- (UIView *)lg_addGlassEffect;
- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius;
- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners;
// Control glass is governed by its own preference and stays active when the
// UI Liquid Glass toggle is off. The caller is responsible for removing it.
- (UIView *)lg_addControlGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners;

// Registers the view as a Liquid Glass surface and applies/removes the effect
// according to the current preference. Safe to call before or after the
// toggle changes; the category observes the preference notifications.
- (void)lg_enableLiquidGlassWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners;
- (void)lg_refreshLiquidGlass;
- (void)lg_setLiquidGlassBaseColor:(UIColor *)color;
- (void)lg_removeGlassEffect;
- (void)lg_discardLiquidGlass;
- (BOOL)lg_hasGlassEffect;
+ (void)lg_refreshAllInWindows;

@end

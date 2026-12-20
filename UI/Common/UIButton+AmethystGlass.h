#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const AmethystButtonGlassDidChangeNotification;

// Global Liquid Glass styling for buttons. Enable/disable through the single
// `general.liquid_glass_buttons` preference (independent of the UI Liquid
// Glass toggle); these properties only tune the material.
@interface UIButton (AmethystGlass)

// Defaults to -1, which uses the button's own layer.cornerRadius when set and
// otherwise the launcher's global border radius.
@property (nonatomic) CGFloat amethystGlassCornerRadius;
// 0...1, default 1. Adjusts the button's glass tint strength.
@property (nonatomic) CGFloat amethystGlassOpacity;
// Optional custom glass tint. Nil derives a tint from the button's background.
@property (nonatomic, strong, nullable) UIColor *amethystGlassTintColor;
// Opt out of the global glass effect (e.g. compact bordered buttons).
@property (nonatomic) BOOL amethystGlassDisabled;

- (void)amethyst_refreshGlassAppearance;

@end

NS_ASSUME_NONNULL_END

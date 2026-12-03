#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted when the user toggles the "auto-scroll long text" setting so every
/// live label starts or stops its marquee immediately.
extern NSNotificationName const AmethystMarqueeSettingDidChangeNotification;

/// Global marquee support for every UILabel. When a single-line label actually
/// truncates its text (as determined by UILabel's own layout), the text scrolls
/// continuously, looping back to the beginning after a long gap. Controlled
/// from Settings > Appearance, backed by `general.marquee_enabled` (default OFF).
@interface UILabel (AmethystMarquee)

/// YES when the global auto-scroll preference is enabled. Defaults to NO.
+ (BOOL)amethyst_marqueeEnabled;

@end

NS_ASSUME_NONNULL_END

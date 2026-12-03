#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted when the user toggles the "auto-scroll long text" setting so every
/// live label starts or stops its marquee immediately.
extern NSNotificationName const AmethystMarqueeSettingDidChangeNotification;

/// Global marquee support for every UILabel. When the text of a single-line
/// label is wider than the label, the text slowly scrolls horizontally instead
/// of staying clipped/truncated. Controlled from
/// Settings > Appearance, backed by `general.marquee_enabled` (default ON).
@interface UILabel (AmethystMarquee)

/// YES when the global auto-scroll preference is enabled. Defaults to YES.
+ (BOOL)amethyst_marqueeEnabled;

@end

NS_ASSUME_NONNULL_END

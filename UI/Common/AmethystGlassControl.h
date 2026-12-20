#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// UISwitch/UISlider drop-ins that render LiquidGlassKit controls when the
// Liquid Glass preference is enabled on systems without native glass.
@interface AmethystSwitch : UISwitch
@end

@interface AmethystSlider : UISlider
@end

NS_ASSUME_NONNULL_END

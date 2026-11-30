#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Full-screen black launch intro: the WL mark splits into the Witch Launcher
// wordmark, matching the reference splash animation.
@interface WitchIntroViewController : UIViewController

@property (nonatomic, copy, nullable) void (^completion)(void);

// The intro plays on first install and after the launcher version changes.
+ (BOOL)shouldShowIntro;
+ (void)markIntroShown;

@end

NS_ASSUME_NONNULL_END

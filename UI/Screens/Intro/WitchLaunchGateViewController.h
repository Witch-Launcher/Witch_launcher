#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Hosts the launch gates (intro animation, then legal sheet) in one container
// so the transition between them stays inside the same window/panel.
@interface WitchLaunchGateViewController : UIViewController

@property (nonatomic) BOOL showIntro;
@property (nonatomic, copy, nullable) void (^onFinished)(void);

- (instancetype)initWithContentViewController:(UIViewController *)contentViewController NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WitchGuideViewController : UIViewController

@property (nonatomic) BOOL startsTourImmediately;

+ (BOOL)shouldShowGuide;
+ (void)markGuideSeen;

@end

NS_ASSUME_NONNULL_END

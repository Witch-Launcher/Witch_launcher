#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol WitchRootHost;

@interface WitchGuideViewController : UIViewController

@property (nonatomic) BOOL startsTourImmediately;

+ (BOOL)shouldShowGuide;
+ (void)markGuideSeen;
- (void)presentWithHostRoot:(id<WitchRootHost>)hostRoot;

@end

NS_ASSUME_NONNULL_END

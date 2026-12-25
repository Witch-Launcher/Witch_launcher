#import <UIKit/UIKit.h>

@class MainCoordinator;

@interface AccountViewController : UIViewController

@property (nonatomic, weak) MainCoordinator *coordinator;

- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier;

@end

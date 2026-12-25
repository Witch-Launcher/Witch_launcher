#import <UIKit/UIKit.h>

@class MainCoordinator;

@interface ModListViewController : UIViewController

@property (nonatomic, weak) MainCoordinator *coordinator;

- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier;

@end

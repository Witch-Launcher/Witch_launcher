#import <UIKit/UIKit.h>

@interface VersionBrowserViewController : UIViewController
@property (nonatomic) BOOL prefersInlineImportAction;
- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier;
@end

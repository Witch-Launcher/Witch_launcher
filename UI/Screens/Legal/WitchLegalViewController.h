#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WitchLegalViewController : UIViewController

// Presents the shared Privacy / Terms / What's New sheet when the user has
// not accepted the legal documents yet or has not seen the changelog for the
// current version. Safe to call on every launch.
+ (void)presentIfNeededFromViewController:(UIViewController *)presenter;

+ (BOOL)hasAccepted;

@end

NS_ASSUME_NONNULL_END

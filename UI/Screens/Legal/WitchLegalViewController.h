#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WitchLegalViewController : UIViewController

// Drives the initial tab when the sheet is opened directly (e.g. after the
// legal documents were accepted but the current changelog was not seen yet).
@property (nonatomic) BOOL startOnChangelog;

// Called instead of dismissing when the sheet is embedded in a launch gate.
@property (nonatomic, copy, nullable) void (^onClose)(void);

// Presents the shared Privacy / Terms / What's New sheet when the user has
// not accepted the legal documents yet or has not seen the changelog for the
// current version. Safe to call on every launch.
+ (void)presentIfNeededFromViewController:(UIViewController *)presenter;

+ (BOOL)shouldPresent;
+ (BOOL)hasAccepted;

@end

NS_ASSUME_NONNULL_END

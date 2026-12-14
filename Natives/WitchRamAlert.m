#import "WitchRamAlert.h"
#import "AppErrorDialog.h"
#import "LauncherPreferences.h"
#import "ThemeManager.h"
#import "utils.h"

#import <UIKit/UIKit.h>

// Preference shared with Settings > Game > "Never show RAM-full warning".
// YES = the dialog never appears (until the player turns it off in Settings).
#define WitchRamNeverWarnKey @"warnings.ram_never_warn"

// Tag for AppErrorDialog so WitchRamAlertReset can retract exactly this
// dialog when the game session ends (its window would otherwise float over
// the launcher shell after the root VC is swapped back).
static NSString *const WitchRamAlertTag = @"witch.ram_alert";

// Main-thread only (presentation and Reset both dispatch to the main queue).
static BOOL gRamAlertVisible = NO;

#pragma mark - "Don't show again" checkbox button (themed like the launcher)

@interface WitchRamCheckboxButton : UIButton
@end

@implementation WitchRamCheckboxButton

- (instancetype)initWithTitle:(NSString *)title {
    if (self = [super initWithFrame:CGRectZero]) {
        ThemeManager *theme = ThemeManager.shared;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.tintColor = theme.accentColor;
        self.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        self.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 8);
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:20
                                                            weight:UIImageSymbolWeightSemibold];
        [self setImage:[UIImage systemImageNamed:@"square" withConfiguration:config]
              forState:UIControlStateNormal];
        [self setImage:[UIImage systemImageNamed:@"checkmark.square.fill" withConfiguration:config]
              forState:UIControlStateSelected];
        [self setTitle:title forState:UIControlStateNormal];
        [self setTitle:title forState:UIControlStateSelected];
        [self setTitleColor:theme.primaryTextColor forState:UIControlStateNormal];
        [self setTitleColor:theme.primaryTextColor forState:UIControlStateSelected];
        self.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        self.titleLabel.numberOfLines = 0;
        [self addTarget:self action:@selector(WitchToggle)
       forControlEvents:UIControlEventTouchUpInside];
    }
    return self;
}

- (void)WitchToggle {
    self.selected = !self.selected;
}

@end

#pragma mark - Dialog

void WitchRamAlertShow(uint64_t footprintBytes, uint64_t limitBytes,
                       double usedPct, BOOL critical) {
    long long currentMB = (long long)(footprintBytes / 1048576);
    long long limitMB = (long long)(limitBytes / 1048576);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gRamAlertVisible) {
            return;
        }
        if (getPrefBool(WitchRamNeverWarnKey)) {
            return;
        }
        gRamAlertVisible = YES;

        NSString *title = localize(critical ? @"ram_alert.title_critical"
                                            : @"ram_alert.title", nil);
        NSString *message = [NSString
            stringWithFormat:localize(@"ram_alert.message", nil),
            currentMB, limitMB, usedPct];
        if (critical) {
            message = [message stringByAppendingFormat:@"\n\n%@",
                       localize(@"ram_alert.critical_suffix", nil)];
        }

        WitchRamCheckboxButton *checkbox =
            [[WitchRamCheckboxButton alloc] initWithTitle:localize(@"ram_alert.never_show", nil)];
        UIView *accessoryRow = [[UIView alloc] init];
        accessoryRow.translatesAutoresizingMaskIntoConstraints = NO;
        [accessoryRow addSubview:checkbox];
        [NSLayoutConstraint activateConstraints:@[
            [checkbox.leadingAnchor constraintEqualToAnchor:accessoryRow.leadingAnchor],
            [checkbox.trailingAnchor constraintLessThanOrEqualToAnchor:accessoryRow.trailingAnchor],
            [checkbox.topAnchor constraintEqualToAnchor:accessoryRow.topAnchor],
            [checkbox.bottomAnchor constraintEqualToAnchor:accessoryRow.bottomAnchor],
        ]];

        // "Got it" (and dim-tap dismissal) only dismisses. If the player
        // ticked "don't show again" first, that choice is applied now (same
        // pref the Settings switch edits, so turning the switch back off
        // re-enables the dialog). Saving/exiting stays in the player's hands.
        void (^applyDismissal)(void) = ^{
            gRamAlertVisible = NO;
            if (checkbox.selected) {
                setPrefBool(WitchRamNeverWarnKey, YES);
                NSLog(@"[MemSample] RAM warning silenced by user choice "
                      @"(Settings > Game > Never show RAM-full warning)");
            }
        };

        // Launcher-standard frosted-glass dialog: warning triangle at 75%,
        // error octagon at 90%, themed card/button + kind haptic included.
        [AppErrorDialog presentWithKind:(critical ? AppErrorKindError : AppErrorKindWarning)
                                  title:title
                                message:message
                           primaryTitle:localize(@"ram_alert.got_it", nil)
                         secondaryTitle:nil
                          accessoryView:accessoryRow
                              onPrimary:applyDismissal
                            onSecondary:nil
                              onDismiss:applyDismissal
                                    tag:WitchRamAlertTag];
    });
}

void WitchRamAlertReset(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gRamAlertVisible = NO;
        [AppErrorDialog dismissPresentationsWithTag:WitchRamAlertTag];
    });
}

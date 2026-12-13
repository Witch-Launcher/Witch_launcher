#import "SurfaceViewController+LaunchSplash.h"
#import "SurfaceViewController+Widget.h"
#import "LaunchSplashView.h"
#import "LauncherPreferences.h"
#import "WitchLogOverlay.h"
#import <QuartzCore/QuartzCore.h>
#include <stdlib.h>

static NSTimer *launchSplashTimer;
static uint64_t launchSplashBaselineSwap;
static __weak LaunchSplashView *launchSplashView;

BOOL pojavLaunchSplashActive(void) {
    return launchSplashView != nil;
}

@implementation SurfaceViewController (LaunchSplash)

- (void)installOverlayLogGestureIfEnabled {
    if (!getPrefBool(@"general.overlay_log_in_game")) return;
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleOverlayLogThreeFingerTap:)];
    tap.numberOfTouchesRequired = 3;
    // Keep the game's own touches flowing: a 3-finger tap is never claimed by
    // the game, so requiring it here cannot steal gameplay input.
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];
}

- (void)handleOverlayLogThreeFingerTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!getPrefBool(@"general.overlay_log_in_game")) return;
    [[WitchLogOverlay sharedOverlay] toggleInView:self.view];
}

- (void)presentLaunchSplash {
    BOOL enabled = getPrefBool(@"appearance.launch_splash");
    // The in-JVM SplashProgress patch reads this before Forge starts. With the
    // native splash covering the load, Forge must not present its own frame:
    // the overlay dismisses on the first real game frame, and a Forge frame
    // would count as one (freezing the overlay on that frame for the whole
    // load). Without the native splash we keep the one-frame fallback so the
    // screen is not blank.
    setenv("WITCH_LAUNCH_SPLASH_ACTIVE", enabled ? "1" : "0", 1);
    [self dismissLaunchSplash];
    if (!enabled) return;
    launchSplashBaselineSwap = pojavSwapCount();
    LaunchSplashView *splash = [[LaunchSplashView alloc] initWithFrame:self.view.bounds];
    splash.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:splash];
    launchSplashView = splash;
    [splash startAnimating];

    __weak typeof(self) weakSelf = self;
    launchSplashTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        // One isolated frame can be a loading screen or a Forge splash frame
        // that the JVM-side patch failed to suppress; only hand the screen
        // over once the game loop is actually producing frames.
        if (pojavSwapCount() < launchSplashBaselineSwap + 3) return;
        [timer invalidate];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf dismissLaunchSplash]; });
    }];
    [[NSRunLoop mainRunLoop] addTimer:launchSplashTimer forMode:NSRunLoopCommonModes];
}

- (void)dismissLaunchSplash {
    [launchSplashTimer invalidate];
    launchSplashTimer = nil;
    // With the in-game overlay log disabled, hide any log the user opened on
    // the splash so they are not left with a floating log they cannot close.
    if (!getPrefBool(@"general.overlay_log_in_game")) {
        [[WitchLogOverlay sharedOverlay] hideAnimated:YES];
    }
    LaunchSplashView *splash = launchSplashView;
    launchSplashView = nil;
    if (!splash) return;
    // The splash plays its own reversed choreography (cluster up, bar down,
    // scrim dissolves) and hands itself back when it is safe to remove.
    [splash playExitAnimationWithCompletion:^{
        [splash removeFromSuperview];
    }];
}

@end

#import "WitchLaunchGateViewController.h"
#import "WitchIntroViewController.h"
#import "WitchLegalViewController.h"
#import "WitchLegalService.h"
#import "ThemeManager.h"

@interface WitchLaunchGateViewController ()
@property (nonatomic, strong) UIViewController *contentViewController;
@property (nonatomic, strong, nullable) WitchIntroViewController *introViewController;
@property (nonatomic, strong, nullable) WitchLegalViewController *legalViewController;
@property (nonatomic) BOOL finished;
@end

@implementation WitchLaunchGateViewController

- (instancetype)initWithContentViewController:(UIViewController *)contentViewController {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _contentViewController = contentViewController;
        _showIntro = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.view.clipsToBounds = YES;

    if (self.showIntro) {
        [self embedIntro];
    } else if ([WitchLegalViewController shouldPresent]) {
        [self embedLegalAnimated:NO];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.introViewController && !self.legalViewController) {
        [self finishGate];
    }
}

- (BOOL)prefersStatusBarHidden {
    if (self.introViewController && !self.legalViewController) {
        return [self.introViewController prefersStatusBarHidden];
    }
    return [super prefersStatusBarHidden];
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if (self.introViewController && !self.legalViewController) {
        return [self.introViewController prefersHomeIndicatorAutoHidden];
    }
    return [super prefersHomeIndicatorAutoHidden];
}

- (void)detachChildController:(UIViewController *)controller {
    [controller willMoveToParentViewController:nil];
    [controller.view removeFromSuperview];
    [controller removeFromParentViewController];
}

#pragma mark - Intro

- (void)embedIntro {
    WitchIntroViewController *intro = [[WitchIntroViewController alloc] init];
    self.introViewController = intro;
    __weak typeof(self) weakSelf = self;
    intro.completion = ^{
        [WitchIntroViewController markIntroShown];
        [weakSelf introDidComplete];
    };
    [self addChildViewController:intro];
    intro.view.frame = self.view.bounds;
    intro.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:intro.view];
    [intro didMoveToParentViewController:self];
}

- (void)introDidComplete {
    if (self.finished || self.legalViewController) return;
    if ([WitchLegalViewController shouldPresent]) {
        [self embedLegalAnimated:YES];
    } else {
        [self finishGate];
    }
}

#pragma mark - Legal

- (void)embedLegalAnimated:(BOOL)animated {
    if (self.finished || self.legalViewController) return;
    WitchLegalViewController *legal = [[WitchLegalViewController alloc] init];
    legal.startOnChangelog = WitchLegalService.shared.accepted;
    __weak typeof(self) weakSelf = self;
    legal.onClose = ^{
        [weakSelf legalDidComplete];
    };
    self.legalViewController = legal;
    [self addChildViewController:legal];
    UIView *legalView = legal.view;
    legalView.frame = self.view.bounds;
    legalView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    WitchIntroViewController *intro = self.introViewController;
    if (animated && intro) {
        self.introViewController = nil;
        legalView.alpha = 0.0;
        [self.view addSubview:legalView];
        [legal didMoveToParentViewController:self];
        [self setNeedsStatusBarAppearanceUpdate];
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
        [UIView animateWithDuration:0.35
                              delay:0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            legalView.alpha = 1.0;
            intro.view.alpha = 0.0;
        } completion:^(BOOL finished) {
            [intro willMoveToParentViewController:nil];
            [intro.view removeFromSuperview];
            [intro removeFromParentViewController];
        }];
    } else {
        if (intro) {
            self.introViewController = nil;
            [self detachChildController:intro];
            [self setNeedsStatusBarAppearanceUpdate];
            [self setNeedsUpdateOfHomeIndicatorAutoHidden];
        }
        [self.view addSubview:legalView];
        [legal didMoveToParentViewController:self];
    }
}

- (void)legalDidComplete {
    if (self.finished) return;
    [self finishGate];
}

- (void)finishGate {
    if (self.finished) return;
    self.finished = YES;
    if (self.onFinished) {
        self.onFinished();
    }
}

@end

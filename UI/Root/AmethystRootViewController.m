#import "AmethystRootViewController.h"
#import "TopBarView.h"
#import "RightPanelViewController.h"
#import "AccountViewController.h"
#import "VersionBrowserViewController.h"
#import "ModListViewController.h"
#import "ThemeManager.h"
#import "TransitionAnimator.h"
#import "MainCoordinator.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "AmethystBlurView.h"
#import "UIView+LiquidGlass.h"
#import "DownloadManager.h"
#import "HapticManager.h"
#import "PLProfiles.h"
#import "VersionDirectoryManager.h"
#import "authenticator/BaseAuthenticator.h"
#import "utils.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>

@interface AmethystRootViewController () <RightPanelDelegate, TopBarDelegate, UITableViewDelegate, UITableViewDataSource>
@property (nonatomic) TopBarView *topBar;
@property (nonatomic) SidebarViewController *sidebarVC;
@property (nonatomic) RightPanelViewController *rightPanelVC;
@property (nonatomic) UIView *contentContainer;
@property (nonatomic) UIViewController *currentContentVC;
@property (nonatomic) UIView *sidebarBorder;
@property (nonatomic) UIImageView *backgroundImageView;
@property (nonatomic) UIView *backgroundVideoView;
@property (nonatomic) AVPlayerLayer *backgroundVideoLayer;
@property (nonatomic) AVPlayer *backgroundVideoPlayer;
@property (nonatomic) BOOL didInitialLayout;
@property (nonatomic) CAShapeLayer *shellBorder;
@property (nonatomic) NSUInteger switchToken;
// Portrait-only floating launch button (right panel is hidden in portrait).
@property (nonatomic) UIButton *floatingLaunchBtn;
@property (nonatomic) BOOL floatingLaunchIsCancel;
// Portrait quick panel: versions + account, slides in from the right.
@property (nonatomic) UIButton *quickPanelBtn;
@property (nonatomic) UIView *quickDim;
@property (nonatomic) UIView *quickPanel;
@property (nonatomic) UITableView *quickTable;
@property (nonatomic) UIButton *quickAccountBtn;
@property (nonatomic) NSArray<NSString *> *quickVersions;
@property (nonatomic) BOOL quickPanelOpen;
@end

@implementation AmethystRootViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self setupViews];
    // Escape hatch for an over-zoomed launcher whose gear button is off-screen.
    UITapGestureRecognizer *resetScale = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resetUIScaleGesture:)];
    resetScale.numberOfTapsRequired = 2;
    resetScale.numberOfTouchesRequired = 2;
    [self.view addGestureRecognizer:resetScale];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateShellBorderPath) name:ShellBorderDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:AmethystBlurIntensityDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:LiquidGlassDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateFloatingLaunch) name:DownloadTasksDidChangeNotification object:nil];
    [self updateColors];
    [self updateFloatingLaunch];
}

- (void)setupViews {
    _topBar = [[TopBarView alloc] initWithFrame:CGRectZero];
    _topBar.delegate = self;
    [self.view addSubview:_topBar];
    [AmethystBlurView installInView:_topBar prefKey:@"amethyst_topbar_blur" glassEligible:YES];

    _backgroundImageView = [[UIImageView alloc] init];
    _backgroundImageView.contentMode = UIViewContentModeScaleAspectFill;
    _backgroundImageView.clipsToBounds = YES;
    _backgroundImageView.hidden = YES;
    [self.view insertSubview:_backgroundImageView atIndex:0];

    _backgroundVideoView = [[UIView alloc] init];
    _backgroundVideoView.hidden = YES;
    [self.view insertSubview:_backgroundVideoView atIndex:0];
    _backgroundVideoLayer = [AVPlayerLayer layer];
    _backgroundVideoLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    _backgroundVideoLayer.backgroundColor = UIColor.clearColor.CGColor;
    [_backgroundVideoView.layer addSublayer:_backgroundVideoLayer];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(backgroundVideoDidEnd:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(backgroundVideoDidEnd:) name:UIApplicationDidBecomeActiveNotification object:nil];

    _sidebarVC = [[SidebarViewController alloc] init];
    _sidebarVC.delegate = self;
    [self addChildViewController:_sidebarVC];
    [self.view addSubview:_sidebarVC.view];
    [_sidebarVC didMoveToParentViewController:self];
    [AmethystBlurView installInView:_sidebarVC.view prefKey:@"amethyst_sidebar_blur" glassEligible:YES];

    _sidebarBorder = [[UIView alloc] init];
    _sidebarBorder.hidden = YES; // superseded by floating borders
    [self.view addSubview:_sidebarBorder];

    _contentContainer = [[UIView alloc] init];
    _contentContainer.clipsToBounds = YES;
    [self.view addSubview:_contentContainer];

    _rightPanelVC = [[RightPanelViewController alloc] init];
    _rightPanelVC.delegate = self;
    [self addChildViewController:_rightPanelVC];
    [self.view addSubview:_rightPanelVC.view];
    [_rightPanelVC didMoveToParentViewController:self];
    [AmethystBlurView installInView:_rightPanelVC.view prefKey:@"amethyst_rightpanel_blur" glassEligible:YES];

    // Portrait floating launch: single circle overlay (panel hidden in portrait).
    _floatingLaunchBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _floatingLaunchBtn.backgroundColor = ThemeManager.shared.accentColor;
    [_floatingLaunchBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    _floatingLaunchBtn.tintColor = ThemeManager.shared.buttonTextColor;
    _floatingLaunchBtn.layer.cornerRadius = 32;
    _floatingLaunchBtn.clipsToBounds = NO;
    _floatingLaunchBtn.layer.shadowColor = UIColor.blackColor.CGColor;
    _floatingLaunchBtn.layer.shadowOpacity = 0.30;
    _floatingLaunchBtn.layer.shadowRadius = 12;
    _floatingLaunchBtn.layer.shadowOffset = CGSizeMake(0, 4);
    _floatingLaunchBtn.accessibilityLabel = @"Play";
    _floatingLaunchBtn.hidden = YES;
    [_floatingLaunchBtn addTarget:self action:@selector(floatingLaunchTapped) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(floatingLaunchLongPressed:)];
    [_floatingLaunchBtn addGestureRecognizer:lp];
    [self.view addSubview:_floatingLaunchBtn];

    // Portrait quick-panel trigger (versions + account).
    _quickPanelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _quickPanelBtn.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    [_quickPanelBtn setImage:[UIImage systemImageNamed:@"list.bullet"] forState:UIControlStateNormal];
    _quickPanelBtn.tintColor = ThemeManager.shared.accentColor;
    _quickPanelBtn.layer.cornerRadius = 24;
    _quickPanelBtn.clipsToBounds = NO;
    _quickPanelBtn.layer.shadowColor = UIColor.blackColor.CGColor;
    _quickPanelBtn.layer.shadowOpacity = 0.30;
    _quickPanelBtn.layer.shadowRadius = 10;
    _quickPanelBtn.layer.shadowOffset = CGSizeMake(0, 3);
    _quickPanelBtn.layer.borderWidth = 1;
    _quickPanelBtn.layer.borderColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.35].CGColor;
    _quickPanelBtn.accessibilityLabel = @"Versions and account";
    _quickPanelBtn.hidden = YES;
    [_quickPanelBtn addTarget:self action:@selector(toggleQuickPanel) forControlEvents:UIControlEventTouchUpInside];
    [_quickPanelBtn lg_enableLiquidGlassWithTint:nil cornerRadius:24.0 maskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    [self.view addSubview:_quickPanelBtn];

    // Quick panel: dim + card sliding from the right edge.
    _quickDim = [[UIView alloc] init];
    _quickDim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    _quickDim.alpha = 0;
    _quickDim.hidden = YES;
    [_quickDim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideQuickPanel)]];
    [self.view addSubview:_quickDim];

    _quickPanel = [[UIView alloc] init];
    _quickPanel.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    _quickPanel.layer.cornerRadius = 18;
    _quickPanel.clipsToBounds = YES;
    _quickPanel.layer.borderWidth = 1;
    _quickPanel.layer.borderColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.30].CGColor;
    _quickPanel.hidden = YES;
    [_quickPanel lg_enableLiquidGlassWithTint:nil cornerRadius:18.0 maskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    [self.view addSubview:_quickPanel];

    UILabel *quickTitle = [[UILabel alloc] init];
    quickTitle.translatesAutoresizingMaskIntoConstraints = NO;
    quickTitle.text = localize(@"quickpanel.title", nil);
    quickTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    quickTitle.textColor = ThemeManager.shared.primaryTextColor;
    quickTitle.tag = 9001;
    [_quickPanel addSubview:quickTitle];

    UIButton *quickClose = [UIButton buttonWithType:UIButtonTypeSystem];
    quickClose.translatesAutoresizingMaskIntoConstraints = NO;
    [quickClose setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    quickClose.tintColor = ThemeManager.shared.secondaryTextColor;
    [quickClose addTarget:self action:@selector(hideQuickPanel) forControlEvents:UIControlEventTouchUpInside];
    [_quickPanel addSubview:quickClose];

    _quickAccountBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _quickAccountBtn.translatesAutoresizingMaskIntoConstraints = NO;
    _quickAccountBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _quickAccountBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [_quickAccountBtn addTarget:self action:@selector(quickAccountTapped) forControlEvents:UIControlEventTouchUpInside];
    [_quickPanel addSubview:_quickAccountBtn];

    _quickTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _quickTable.translatesAutoresizingMaskIntoConstraints = NO;
    _quickTable.delegate = self;
    _quickTable.dataSource = self;
    _quickTable.backgroundColor = [UIColor clearColor];
    _quickTable.rowHeight = 48;
    [_quickPanel addSubview:_quickTable];

    [NSLayoutConstraint activateConstraints:@[
        [quickTitle.topAnchor constraintEqualToAnchor:_quickPanel.topAnchor constant:14],
        [quickTitle.leadingAnchor constraintEqualToAnchor:_quickPanel.leadingAnchor constant:16],
        [quickClose.centerYAnchor constraintEqualToAnchor:quickTitle.centerYAnchor],
        [quickClose.trailingAnchor constraintEqualToAnchor:_quickPanel.trailingAnchor constant:-12],
        [quickClose.widthAnchor constraintEqualToConstant:28],
        [quickClose.heightAnchor constraintEqualToConstant:28],
        [_quickAccountBtn.topAnchor constraintEqualToAnchor:quickTitle.bottomAnchor constant:8],
        [_quickAccountBtn.leadingAnchor constraintEqualToAnchor:_quickPanel.leadingAnchor constant:16],
        [_quickAccountBtn.trailingAnchor constraintEqualToAnchor:_quickPanel.trailingAnchor constant:-16],
        [_quickAccountBtn.heightAnchor constraintEqualToConstant:44],
        [_quickTable.topAnchor constraintEqualToAnchor:_quickAccountBtn.bottomAnchor constant:8],
        [_quickTable.leadingAnchor constraintEqualToAnchor:_quickPanel.leadingAnchor constant:8],
        [_quickTable.trailingAnchor constraintEqualToAnchor:_quickPanel.trailingAnchor constant:-8],
        [_quickTable.bottomAnchor constraintEqualToAnchor:_quickPanel.bottomAnchor constant:-12],
    ]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(quickVersionsChanged) name:@"VersionDidChangeNotification" object:nil];

    // One continuous stroke around the whole shell — no seams at junctions.
    // CRITICAL: CAShapeLayer defaults to an OPAQUE BLACK fillColor. The
    // even-odd path below fills the entire ring where the top/left/right
    // bars live, so without clearing it the border layer paints a solid
    // black slab over all three bars ("đen xì").
    _shellBorder = [[CAShapeLayer alloc] init];
    _shellBorder.fillColor = UIColor.clearColor.CGColor;
    _shellBorder.fillRule = kCAFillRuleEvenOdd;
    _shellBorder.lineJoin = kCALineJoinRound;
    // Keep the stroke above every panel regardless of subview add order.
    _shellBorder.zPosition = 100;
    [self.view.layer addSublayer:_shellBorder];
}

#pragma mark - Sidebar position (per orientation)

- (NSString *)sidebarPositionForPortrait:(BOOL)isPortrait {    // Stored under "general" so PLPreferences actually persists it.
    NSString *key = isPortrait ? @"general.mainsidebar_portrait" : @"general.mainsidebar_landscape";
    NSString *pos = getPrefObject(key);
    if ([pos isKindOfClass:[NSString class]] &&
        ([pos isEqualToString:@"left"] || [pos isEqualToString:@"right"] || [pos isEqualToString:@"bottom"])) {
        return pos;
    }
    // Defaults: side rail in landscape, bottom bar in portrait.
    return isPortrait ? @"bottom" : @"left";
}

- (CGFloat)sidebarRailWidth {
    return [UIView lg_isEnabled] ? 56.0 : 48.0;
}

- (CGFloat)sidebarBarHeight {
    return [UIView lg_isEnabled] ? 72.0 : 64.0;
}

- (CGRect)sidebarFrameForPosition:(NSString *)pos frameX:(CGFloat)frameX frameW:(CGFloat)frameW contentTop:(CGFloat)contentTop contentHeight:(CGFloat)contentHeight rightPanelWidth:(CGFloat)rightPanelWidth safeArea:(UIEdgeInsets)safeArea bounds:(CGRect)bounds {
    const CGFloat rail = [self sidebarRailWidth];
    const CGFloat barH = [self sidebarBarHeight];
    BOOL bottom = [pos isEqualToString:@"bottom"];
    _sidebarVC.horizontal = bottom;
    // The right panel is a fixed overlay on the right edge of the shell; the
    // sidebar must never render under it (bottom bar would lose its last
    // tabs, a right rail would slide behind the panel).
    if (bottom) {
        return CGRectMake(frameX, bounds.size.height - safeArea.bottom - barH, frameW - rightPanelWidth, barH);
    }
    if ([pos isEqualToString:@"right"]) {
        return CGRectMake(frameX + frameW - rightPanelWidth - rail, contentTop, rail, contentHeight);
    }
    return CGRectMake(frameX, contentTop, rail, contentHeight);
}

- (CGRect)contentFrameForSidebarPosition:(NSString *)pos frameX:(CGFloat)frameX frameW:(CGFloat)frameW contentTop:(CGFloat)contentTop contentHeight:(CGFloat)contentHeight rightPanelWidth:(CGFloat)rightPanelWidth innerGap:(CGFloat)innerGap safeArea:(UIEdgeInsets)safeArea bounds:(CGRect)bounds {
    const CGFloat rail = [self sidebarRailWidth];
    const CGFloat barH = [self sidebarBarHeight];
    if ([pos isEqualToString:@"bottom"]) {
        CGFloat h = contentHeight - barH - innerGap;
        return CGRectMake(frameX + innerGap, contentTop, frameW - rightPanelWidth - innerGap * 2, MAX(h, 0));
    }
    if ([pos isEqualToString:@"right"]) {
        return CGRectMake(frameX + innerGap, contentTop, frameW - rail - rightPanelWidth - innerGap * 2, contentHeight);
    }
    return CGRectMake(frameX + rail + innerGap, contentTop, frameW - rail - rightPanelWidth - innerGap * 2, contentHeight);
}

#pragma mark - Orientation lock enforcement

// System sheets (share, document picker, image picker) don't honor our
// orientation mask, so presenting one can tip the app into the locked-out
// orientation. Whatever caused it, force the setting back (throttled).
- (void)enforceOrientationLockForSize:(CGSize)size {
    if (size.width == 0 || size.height == 0) return;
    id modeObj = getPrefObject(@"general.orientation_lock");
    NSString *mode = [modeObj isKindOfClass:[NSString class]] ? modeObj : @"";
    BOOL wantLandscape = [mode isEqualToString:@"landscape"];
    BOOL wantPortrait = [mode isEqualToString:@"portrait"];
    if (!wantLandscape && !wantPortrait) {
        if (mode.length > 0 && ![mode isEqualToString:@"off"]) {
            wantLandscape = getPrefBool(@"general.lock_landscape");
        }
    }
    if (!wantLandscape && !wantPortrait) return;
    BOOL isPortrait = size.width < size.height;
    if ((wantLandscape && !isPortrait) || (wantPortrait && isPortrait)) return;
    static NSTimeInterval lastEnforce = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - lastEnforce < 1.5) return;
    lastEnforce = now;
    if (@available(iOS 16.0, *)) {
        UIWindowScene *ws = (UIWindowScene *)self.view.window.windowScene;
        if ([ws isKindOfClass:[UIWindowScene class]]) {
            UIInterfaceOrientationMask mask = wantLandscape ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait;
            UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
            [ws requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *error) {
                NSLog(@"[OrientationLock] enforce error: %@", error);
            }];
            return;
        }
    }
    [UIViewController attemptRotationToDeviceOrientation];
}

// The root view's cached safe-area insets can lag one layout pass behind a
// rotation (and behind applyUIScaleToRootView rewriting its bounds). The
// window's insets are authoritative for the current orientation, so derive
// the shell's insets from them, converted into the zoomed virtual canvas.
- (UIEdgeInsets)currentSafeAreaInsets {
    UIEdgeInsets insets = self.view.safeAreaInsets;
    UIWindow *window = self.view.window;
    if (!window) return insets;
    CGRect winBounds = window.bounds;
    CGRect viewFrame = self.view.frame;
    if (fabs(viewFrame.size.width - winBounds.size.width) > 0.5 ||
        fabs(viewFrame.size.height - winBounds.size.height) > 0.5) {
        return insets;
    }
    CGFloat scale = ThemeManager.shared.uiScale;
    if (scale <= 0.001) scale = 1.0;
    UIEdgeInsets winInsets = window.safeAreaInsets;
    return UIEdgeInsetsMake(winInsets.top / scale, winInsets.left / scale,
                            winInsets.bottom / scale, winInsets.right / scale);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGFloat topBarHeight = 44.0;
    // Portrait: collapse the 180pt right panel (it squeezes content down to
    // ~150pt on phones) and show the floating circular launch button instead.
    // Landscape keeps the exact current layout.
    // Re-assert the UI-scale zoom first: the window rewrites the root view's
    // frame on rotation/resize, which can drop the enlarged bounds; the
    // helper is idempotent, so this only fires when something drifted.
    [ThemeManager.shared applyUIScaleToRootView:self.view inWindow:self.view.window];
    CGRect bounds = self.view.bounds;
    if (bounds.size.width == 0 || bounds.size.height == 0) return;
    BOOL isPortrait = bounds.size.width < bounds.size.height;
    CGFloat rightPanelWidth = isPortrait ? 0.0 : 180.0;
    _rightPanelVC.view.hidden = isPortrait;
    _floatingLaunchBtn.hidden = !isPortrait;
    _quickPanelBtn.hidden = !isPortrait;
    if (!isPortrait && _quickPanelOpen) {
        _quickPanelOpen = NO;
        _quickPanel.hidden = YES;
        _quickDim.hidden = YES;
    }
    // Seamless shell: bars attach edge-to-edge with safe-area-aware insets
    // (notch / Dynamic Island are handled via safeArea, no shrinking).
    // Gaps are user-tunable (Appearance > Shell edge margin / Panel spacing).
    NSUserDefaults *shellDefs = [NSUserDefaults standardUserDefaults];
    CGFloat fGap = MAX(0.0, MIN([shellDefs floatForKey:@"amethyst_shell_gap"], 12.0));
    CGFloat innerGap = MAX(0.0, MIN([shellDefs floatForKey:@"amethyst_shell_inner_gap"], 12.0));

    UIEdgeInsets safeArea = [self currentSafeAreaInsets];

    CGFloat topBarY = safeArea.top;

    BOOL isLandscape = bounds.size.width > bounds.size.height;
    CGFloat leftInset = isLandscape ? safeArea.left : 0;
    CGFloat rightInset = isLandscape ? safeArea.right : 0;

    CGFloat frameX = leftInset + fGap;
    CGFloat frameW = bounds.size.width - leftInset - rightInset - fGap * 2;
    CGFloat contentTop = topBarY + 2 + topBarHeight; // flush under top bar
    CGFloat contentHeight = bounds.size.height - contentTop - safeArea.bottom - fGap;

    _topBar.frame = CGRectMake(frameX, topBarY + 2, frameW, topBarHeight);
    [self styleFloatingView:_topBar corners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner];

    _backgroundImageView.frame = bounds;
    _backgroundVideoView.frame = bounds;
    _backgroundVideoLayer.frame = _backgroundVideoView.bounds;

    _sidebarVC.view.frame = [self sidebarFrameForPosition:[self sidebarPositionForPortrait:isPortrait]
                                                                                 frameX:frameX frameW:frameW
                                                                              contentTop:contentTop contentHeight:contentHeight
                                                                         rightPanelWidth:rightPanelWidth
                                                                                safeArea:safeArea bounds:bounds];
    // Square top corners: the bar sits flush under the top bar — rounding the
    // T-junction leaves ugly notches. Only the bottom edge may stay rounded.
    if ([[self sidebarPositionForPortrait:isPortrait] isEqualToString:@"right"]) {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMaxXMaxYCorner];
    } else if ([[self sidebarPositionForPortrait:isPortrait] isEqualToString:@"bottom"]) {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    } else {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMinXMaxYCorner];
    }
    _sidebarBorder.hidden = YES;

    _rightPanelVC.view.frame = CGRectMake(frameX + frameW - rightPanelWidth, contentTop, rightPanelWidth, contentHeight);
    [self styleFloatingView:_rightPanelVC.view corners:kCALayerMaxXMaxYCorner];

    _contentContainer.frame = [self contentFrameForSidebarPosition:[self sidebarPositionForPortrait:isPortrait]
                                                           frameX:frameX frameW:frameW
                                                       contentTop:contentTop contentHeight:contentHeight
                                                  rightPanelWidth:rightPanelWidth innerGap:innerGap
                                                         safeArea:safeArea bounds:bounds];

    if (self.currentContentVC) {
        self.currentContentVC.view.frame = _contentContainer.bounds;
    }

    // Portrait floating buttons, bottom-right above the home indicator
    // (and above the bottom sidebar bar when docked there).
    if (isPortrait) {
        CGFloat btnSize = 64.0;
        CGFloat margin = 16.0;
        BOOL sideBottom = [[self sidebarPositionForPortrait:YES] isEqualToString:@"bottom"];
        CGFloat bottomPad = safeArea.bottom + margin + (sideBottom ? ([self sidebarBarHeight] + 8.0) : 0.0);
        _floatingLaunchBtn.frame = CGRectMake(bounds.size.width - rightInset - margin - btnSize,
                                              bounds.size.height - bottomPad - btnSize,
                                              btnSize, btnSize);
        _quickPanelBtn.frame = CGRectMake(bounds.size.width - rightInset - margin - 48,
                                          bounds.size.height - bottomPad - btnSize - 12 - 48,
                                          48, 48);
        [self.view bringSubviewToFront:_quickDim];
        [self.view bringSubviewToFront:_quickPanel];
        [self.view bringSubviewToFront:_quickPanelBtn];
        [self.view bringSubviewToFront:_floatingLaunchBtn];
        [self layoutQuickPanel:_quickPanelOpen];
    }

    [self updateShellBorderPath];

    [self enforceOrientationLockForSize:bounds.size];

    if (!self.didInitialLayout) {
        self.didInitialLayout = YES;
        [self.coordinator start];
    }
}

- (void)updateShellBorderPath {
    if (!_shellBorder) return;
    ThemeManager *theme = ThemeManager.shared;
    CGFloat w = MAX(0.0f, MIN(theme.uiBorderWidth, 4.0f));
    if (!theme.uiBorderEnabled || w <= 0.0f) {
        _shellBorder.hidden = YES;
        _shellBorder.path = NULL;
        return;
    }
    _shellBorder.hidden = NO;
    _shellBorder.lineWidth = w;
    _shellBorder.strokeColor = theme.uiBorderColor.CGColor;
    _shellBorder.frame = self.view.bounds;

    // The outline follows the user's border radius so 0 keeps the shell
    // perfectly square (previously hardcoded 16/12 left it rounded).
    CGFloat radius = MAX(0.0f, theme.uiBorderCornerRadius);
    CGFloat innerRadius = MAX(0.0f, radius - 4.0f);

    CGRect outer = CGRectMake(_topBar.frame.origin.x, _topBar.frame.origin.y,
                              _topBar.frame.size.width,
                              MAX(CGRectGetMaxY(_rightPanelVC.view.frame), CGRectGetMaxY(_sidebarVC.view.frame)) - _topBar.frame.origin.y);
    UIBezierPath *outerPath = [UIBezierPath bezierPathWithRoundedRect:outer
                                                   byRoundingCorners:UIRectCornerTopLeft | UIRectCornerTopRight | UIRectCornerBottomRight | UIRectCornerBottomLeft
                                                         cornerRadii:CGSizeMake(radius, radius)];
    UIBezierPath *innerPath = [UIBezierPath bezierPathWithRoundedRect:_contentContainer.frame
                                                    byRoundingCorners:UIRectCornerAllCorners
                                                          cornerRadii:CGSizeMake(innerRadius, innerRadius)];
    UIBezierPath *combined = [UIBezierPath bezierPath];
    [combined appendPath:outerPath];
    [combined appendPath:innerPath];

    // CALayer's path setter copies internally; the getter does NOT hand out
    // ownership, so there is nothing to release here (releasing caused an
    // over-release crash on first CA commit).
    _shellBorder.path = combined.CGPath;
}

- (void)styleFloatingView:(UIView *)v corners:(CACornerMask)corners {
    v.layer.cornerRadius = ThemeManager.shared.uiBorderCornerRadius;
    v.layer.maskedCorners = corners;
    // User-adjustable border thickness (Appearance > Bar Border Thickness).
    v.clipsToBounds = YES;
    [v setNeedsLayout];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    // Re-run the shell layout immediately with the fresh insets instead of
    // waiting for a later pass (rotation used to leave the top bar offset).
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return amethyst_orientation_mask();
}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.backgroundColor;
    _sidebarBorder.backgroundColor = theme.separatorColor;
    [self styleFloatingView:_topBar corners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner];
    BOOL isPortrait = self.view.bounds.size.width < self.view.bounds.size.height;
    NSString *sidebarPos = [self sidebarPositionForPortrait:isPortrait];
    if ([sidebarPos isEqualToString:@"right"]) {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMaxXMaxYCorner];
    } else if ([sidebarPos isEqualToString:@"bottom"]) {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    } else {
        [self styleFloatingView:_sidebarVC.view corners:kCALayerMinXMaxYCorner];
    }
    [self styleFloatingView:_rightPanelVC.view corners:kCALayerMaxXMaxYCorner];
    [self updateShellBorderPath];
    [self.view setNeedsLayout];
    [self updateFloatingLaunch];
    _quickPanel.backgroundColor = theme.cardBackgroundColor;
    _quickPanelBtn.backgroundColor = theme.cardBackgroundColor;
    _quickPanelBtn.tintColor = theme.accentColor;
    _quickPanel.layer.borderColor = [theme.accentColor colorWithAlphaComponent:0.30].CGColor;
    _quickPanelBtn.layer.borderColor = [theme.accentColor colorWithAlphaComponent:0.35].CGColor;
    [_quickPanel lg_setLiquidGlassBaseColor:theme.cardBackgroundColor];
    [_quickPanelBtn lg_setLiquidGlassBaseColor:theme.cardBackgroundColor];
    [_quickPanel lg_refreshLiquidGlass];
    [_quickPanelBtn lg_refreshLiquidGlass];
    [_quickTable reloadData];
    if (theme.backgroundVideoURL) {
        [self setupBackgroundVideo:theme.backgroundVideoURL];
        _backgroundImageView.hidden = YES;
        _backgroundVideoView.hidden = NO;
    } else if (theme.backgroundImage) {
        [self stopBackgroundVideo];
        _backgroundImageView.image = theme.blurredBackgroundImage ?: theme.backgroundImage;
        _backgroundImageView.hidden = NO;
        _backgroundVideoView.hidden = YES;
    } else {
        [self stopBackgroundVideo];
        _backgroundImageView.hidden = YES;
        _backgroundVideoView.hidden = YES;
    }
}

- (void)setupBackgroundVideo:(NSURL *)videoURL {
    if (_backgroundVideoPlayer.currentItem && [_backgroundVideoPlayer.currentItem.asset isKindOfClass:[AVURLAsset class]]) {
        AVURLAsset *asset = (AVURLAsset *)_backgroundVideoPlayer.currentItem.asset;
        if ([asset.URL.path isEqualToString:videoURL.path]) {
            [_backgroundVideoPlayer play];
            return;
        }
    }
    _backgroundVideoPlayer = [AVPlayer playerWithURL:videoURL];
    _backgroundVideoPlayer.muted = YES;
    _backgroundVideoPlayer.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    _backgroundVideoLayer.player = _backgroundVideoPlayer;
    [_backgroundVideoPlayer play];
}

- (void)stopBackgroundVideo {
    [_backgroundVideoPlayer pause];
    _backgroundVideoLayer.player = nil;
    _backgroundVideoPlayer = nil;
}

- (void)backgroundVideoDidEnd:(NSNotification *)notification {
    if (notification.name == AVPlayerItemDidPlayToEndTimeNotification) {
        AVPlayerItem *item = notification.object;
        if (item != _backgroundVideoPlayer.currentItem) return;
    }
    if (_backgroundVideoPlayer && _backgroundVideoPlayer.currentItem) {
        [_backgroundVideoPlayer seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
            [_backgroundVideoPlayer play];
        }];
    }
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        // Open sheets rotate with the window and their system-managed frames
        // drift away from the zoomed layout; re-assert the scale once the
        // rotation settles.
        [ThemeManager.shared applyUIScaleToAllWindows];
        // The window's safe area can settle one runloop after the rotation
        // animation ends. Lay out now and once more on the next tick so the
        // top bar and shell never keep the previous orientation's inset.
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.view setNeedsLayout];
            [self.view layoutIfNeeded];
        });
    }];
}

- (void)switchContentTo:(UIViewController *)vc animated:(BOOL)animated {
    if (self.currentContentVC == vc) return;

    UIViewController *oldVC = self.currentContentVC;
    // Token guards rapid A->B->A switches: a stale animation completion must
    // never remove the view of the currently visible controller (blank tab).
    NSUInteger token = ++_switchToken;

    [self.contentContainer.layer removeAllAnimations];
    for (UIView *subview in self.contentContainer.subviews) {
        subview.transform = CGAffineTransformIdentity;
        subview.alpha = 1.0;
    }

    [self addChildViewController:vc];
    UIView *vcView = vc.view;
    vcView.transform = CGAffineTransformIdentity;
    vcView.alpha = 1.0;
    vcView.frame = self.contentContainer.bounds;
    vcView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.contentContainer addSubview:vcView];

    if (animated && oldVC && oldVC.view.superview == self.contentContainer) {
        vcView.alpha = 0;
        vcView.transform = CGAffineTransformMakeTranslation(30, 0);
        [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            vcView.alpha = 1;
            vcView.transform = CGAffineTransformIdentity;
            oldVC.view.alpha = 0;
            oldVC.view.transform = CGAffineTransformMakeTranslation(-30, 0);
        } completion:^(BOOL finished) {
            if (token != self->_switchToken || self->_currentContentVC == oldVC) {
                // Superseded (or old became current again): only detach old if
                // it is neither visible nor current.
                if (self->_currentContentVC != oldVC && oldVC.view.superview == self.contentContainer && oldVC != vc) {
                    [oldVC willMoveToParentViewController:nil];
                    [oldVC.view removeFromSuperview];
                    [oldVC removeFromParentViewController];
                }
                return;
            }
            [oldVC willMoveToParentViewController:nil];
            [oldVC.view removeFromSuperview];
            [oldVC removeFromParentViewController];
            [vc didMoveToParentViewController:self];
        }];
    } else {
        if (oldVC) {
            [oldVC willMoveToParentViewController:nil];
            [oldVC.view removeFromSuperview];
            [oldVC removeFromParentViewController];
        }
        [vc didMoveToParentViewController:self];
    }

    _currentContentVC = vc;
}

- (void)presentContentAsSheet:(UIViewController *)vc {
    vc.modalPresentationStyle = UIModalPresentationPageSheet;
    if (vc.popoverPresentationController) {
        vc.popoverPresentationController.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    }
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)pushContent:(UIViewController *)vc animated:(BOOL)animated {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    // OverFullScreen, not FullScreen: UIKit removes the presenting view for
    // plain FullScreen presentations, so pages whose backdrop is transparent
    // (custom background image / UI Opacity / panel blur) had nothing behind
    // them and rendered over the raw window — pitch black in dark mode with
    // every appearance slider feeling dead. OverFullScreen keeps the launcher
    // underneath, so the backdrop and all its theme sliders come back.
    nav.modalPresentationStyle = UIModalPresentationOverFullScreen;
    nav.transitioningDelegate = self.coordinator;
    [self presentViewController:nav animated:animated completion:nil];
}

- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier {
    if (identifier.length == 0) return nil;
    if ([identifier hasPrefix:@"account."] || [identifier hasPrefix:@"versions."]) {
        UIViewController *presented = self.presentedViewController;
        if ([presented isKindOfClass:[UINavigationController class]]) {
            presented = ((UINavigationController *)presented).topViewController;
        }
        if ([presented isKindOfClass:[AccountViewController class]]) {
            UIView *view = [(AccountViewController *)presented witchTourTargetViewForIdentifier:identifier];
            return (view.hidden || view.window == nil) ? nil : view;
        }
        if ([presented isKindOfClass:[VersionBrowserViewController class]]) {
            UIView *view = [(VersionBrowserViewController *)presented witchTourTargetViewForIdentifier:identifier];
            return (view.hidden || view.window == nil) ? nil : view;
        }
        return nil;
    }
    if ([identifier hasPrefix:@"mod."]) {
        UIViewController *content = self.currentContentVC;
        if ([content isKindOfClass:[UINavigationController class]]) {
            content = ((UINavigationController *)content).topViewController;
        }
        if ([content isKindOfClass:[ModListViewController class]]) {
            UIView *view = [(ModListViewController *)content witchTourTargetViewForIdentifier:identifier];
            return (view.hidden || view.window == nil) ? nil : view;
        }
        return nil;
    }
    if ([identifier hasPrefix:@"topbar."]) {
        UIView *view = [self.topBar witchTourControlViewForIdentifier:identifier];
        return view.hidden ? nil : view;
    }
    if ([identifier hasPrefix:@"sidebar."]) {
        SidebarTab tab = SidebarTabGame;
        if ([identifier isEqualToString:@"sidebar.game"]) tab = SidebarTabGame;
        else if ([identifier isEqualToString:@"sidebar.mod"]) tab = SidebarTabMod;
        else if ([identifier isEqualToString:@"sidebar.modpack"]) tab = SidebarTabModpack;
        else if ([identifier isEqualToString:@"sidebar.shader"]) tab = SidebarTabShader;
        else if ([identifier isEqualToString:@"sidebar.resourcepack"]) tab = SidebarTabResourcePack;
        else if ([identifier isEqualToString:@"sidebar.maps"]) tab = SidebarTabMap;
        else return nil;
        UIView *view = [self.sidebarVC witchTourTabViewForTab:tab];
        return (view.hidden || view.superview == nil) ? nil : view;
    }
    BOOL portrait = self.view.bounds.size.width < self.view.bounds.size.height;
    if ([identifier isEqualToString:@"launch"]) {
        if (portrait) return _floatingLaunchBtn.hidden ? nil : _floatingLaunchBtn;
        return self.rightPanelVC.launchButton;
    }
    if ([identifier isEqualToString:@"panel.account"] || [identifier isEqualToString:@"panel.versions"] || [identifier isEqualToString:@"panel.addVersion"]) {
        if (portrait) return _quickPanelBtn.hidden ? nil : _quickPanelBtn;
        return [self.rightPanelVC witchTourTargetViewForIdentifier:identifier];
    }
    if ([identifier isEqualToString:@"panel.backup"]) {
        if (portrait) return nil;
        return [self.rightPanelVC witchTourTargetViewForIdentifier:identifier];
    }
    if ([identifier isEqualToString:@"content"]) return _contentContainer;
    return nil;
}

#pragma mark - SidebarDelegate

- (void)sidebarDidSelectTab:(SidebarTab)tab {
    [self.coordinator switchToTab:tab];
}

#pragma mark - TopBarDelegate

- (void)topBarDidTapFileManager {
    [self.coordinator showFileManager];
}

- (void)topBarDidTapSettings {
    [self.coordinator showSettings];
}

- (void)topBarDidTapDownloadHub {
    [self.coordinator showDownloadHub];
}

- (void)topBarDidTapDownloads {
    [self.coordinator showDownloadTasks];
}

#pragma mark - RightPanelDelegate

- (void)rightPanelDidTapAccount {
    [self.coordinator showAccount];
}

- (void)rightPanelDidTapLaunch {
    [self.coordinator launchGame];
}

- (void)rightPanelDidTapDownloadHub {
    [self.coordinator showDownloadHub];
}

- (void)rightPanelDidTapFileManager {
    [self.coordinator showFileManager];
}

- (void)rightPanelDidTapSettings {
    [self.coordinator showSettings];
}

- (void)rightPanelDidTapBackup {
    [self.coordinator showBackupHistory];
}

- (void)rightPanelDidAddVersion {
    [self.coordinator showAddVersion];
}

- (void)rightPanelDidRemoveVersion:(NSString *)versionName {
    [self.coordinator removeVersion:versionName];
}

- (void)rightPanelDidSelectVersion:(NSString *)versionName {
    [self.coordinator selectVersion:versionName];
}

- (void)rightPanelDidEditVersion:(NSString *)versionName {
    [self.coordinator editVersion:versionName];
}

#pragma mark - Portrait quick panel (versions + account)

- (CGFloat)quickPanelWidth {
    return MIN(300.0, self.view.bounds.size.width * 0.82);
}

- (void)layoutQuickPanel:(BOOL)visible {
    UIEdgeInsets safeArea = [self currentSafeAreaInsets];
    CGFloat w = [self quickPanelWidth];
    CGFloat top = safeArea.top + 2 + 44.0;
    CGFloat h = self.view.bounds.size.height - top - safeArea.bottom - 5.0;
    _quickDim.frame = self.view.bounds;
    CGFloat x = visible ? (self.view.bounds.size.width - w - 5.0) : self.view.bounds.size.width;
    _quickPanel.frame = CGRectMake(x, top, w, MAX(h, 200));
}

- (void)toggleQuickPanel {
    if (_quickPanelOpen) [self hideQuickPanel];
    else [self showQuickPanel];
}

- (void)showQuickPanel {
    [[HapticManager shared] play:HapticTypeLight];
    [self quickVersionsChanged];
    NSString *name = BaseAuthenticator.current.authData[@"username"];
    [_quickAccountBtn setTitle:(name.length > 0 ? name : localize(@"account.add", nil)) forState:UIControlStateNormal];
    [_quickAccountBtn setTitleColor:ThemeManager.shared.accentColor forState:UIControlStateNormal];
    _quickPanelOpen = YES;
    _quickDim.hidden = NO;
    _quickPanel.hidden = NO;
    [self.view bringSubviewToFront:_quickDim];
    [self.view bringSubviewToFront:_quickPanel];
    [self.view bringSubviewToFront:_quickPanelBtn];
    [self.view bringSubviewToFront:_floatingLaunchBtn];
    [self layoutQuickPanel:NO];
    _quickDim.alpha = 0;
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.6 options:UIViewAnimationOptionCurveEaseOut animations:^{
        [self layoutQuickPanel:YES];
        self->_quickDim.alpha = 1;
    } completion:nil];
}

- (void)hideQuickPanel {
    if (!_quickPanelOpen) return;
    [[HapticManager shared] play:HapticTypeLight];
    _quickPanelOpen = NO;
    [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        [self layoutQuickPanel:NO];
        self->_quickDim.alpha = 0;
    } completion:^(BOOL finished) {
        self->_quickPanel.hidden = YES;
        self->_quickDim.hidden = YES;
    }];
}

- (void)quickVersionsChanged {
    NSString *versionsDir = VersionDirectoryManager.shared.versionsRootPath;
    NSArray *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:versionsDir error:nil] ?: @[];
    NSMutableArray *versions = [NSMutableArray array];
    for (NSString *item in contents) {
        NSString *fullPath = [versionsDir stringByAppendingPathComponent:item];
        BOOL isDir = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:fullPath isDirectory:&isDir] && isDir) {
            [versions addObject:item];
        }
    }
    _quickVersions = [versions sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    [_quickTable reloadData];
}

- (NSString *)displayNameForVersion:(NSString *)ver {
    for (NSString *key in PLProfiles.current.profiles) {
        NSDictionary *p = PLProfiles.current.profiles[key];
        if ([p[@"lastVersionId"] isEqualToString:ver] && [p[@"name"] isKindOfClass:[NSString class]]) {
            return p[@"name"];
        }
    }
    VersionProfile *profile = [VersionProfile profileWithVersionId:ver];
    NSString *mcVersion = profile.mcVersion ?: ver;
    if (![profile.modLoader isEqualToString:@"Vanilla"] && profile.modLoader.length > 0) {
        return [NSString stringWithFormat:@"%@-%@", mcVersion, profile.modLoader];
    }
    return mcVersion;
}

- (void)quickAccountTapped {
    [self hideQuickPanel];
    [self rightPanelDidTapAccount];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (tableView == _quickTable) return _quickVersions.count + 1;
    return 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != _quickTable) return [[UITableViewCell alloc] init];
    static NSString *cellId = @"QuickVersionCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
        cell.backgroundColor = [UIColor clearColor];
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    }
    if (indexPath.row < (NSInteger)_quickVersions.count) {
        NSString *ver = _quickVersions[indexPath.row];
        BOOL isCurrent = [ver isEqualToString:VersionDirectoryManager.shared.currentVersion];
        NSString *name = [self displayNameForVersion:ver];
        cell.textLabel.text = isCurrent ? [@"► " stringByAppendingString:name] : name;
        cell.accessoryType = UITableViewCellAccessoryDetailButton;
        cell.tintColor = ThemeManager.shared.accentColor;
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:isCurrent ? UIFontWeightBold : UIFontWeightMedium];
        cell.textLabel.textColor = isCurrent ? ThemeManager.shared.accentColor : ThemeManager.shared.primaryTextColor;
    } else {
        cell.textLabel.text = localize(@"version.add", nil);
        cell.textLabel.textColor = ThemeManager.shared.accentColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)indexPath {
    if (tableView != _quickTable) return;
    if (indexPath.row < (NSInteger)_quickVersions.count) {
        [self hideQuickPanel];
        [self.coordinator editVersion:_quickVersions[indexPath.row]];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != _quickTable) return;
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_quickVersions.count) {
        [self.coordinator selectVersion:_quickVersions[indexPath.row]];
        [_quickTable reloadData];
    } else {
        [self hideQuickPanel];
        [self.coordinator showAddVersion];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView != _quickTable || indexPath.row >= (NSInteger)_quickVersions.count) return nil;
    NSString *ver = _quickVersions[indexPath.row];
    UIContextualAction *edit = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:localize(@"Edit", nil) handler:^(UIContextualAction *a, UIView *v, void(^done)(BOOL)) {
        [self hideQuickPanel];
        [self.coordinator editVersion:ver];
        done(YES);
    }];
    edit.image = [UIImage systemImageNamed:@"gearshape.fill"];
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:localize(@"Delete", nil) handler:^(UIContextualAction *a, UIView *v, void(^done)(BOOL)) {
        [self.coordinator removeVersion:ver];
        done(YES);
    }];
    del.image = [UIImage systemImageNamed:@"trash"];
    UISwipeActionsConfiguration *config = [UISwipeActionsConfiguration configurationWithActions:@[del, edit]];
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}

#pragma mark - Portrait floating launch

- (void)floatingLaunchTapped {
    if (_floatingLaunchIsCancel) {
        [[HapticManager shared] play:HapticTypeHeavy];
        [DownloadManager.shared cancelAllTasks];
        return;
    }
    [[HapticManager shared] play:HapticTypeMedium];
    [self rightPanelDidTapLaunch];
}

- (void)floatingLaunchLongPressed:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        [[HapticManager shared] play:HapticTypeLight];
        [self rightPanelDidTapAccount];
    }
}

- (void)updateFloatingLaunch {
    BOOL busy = [DownloadManager.shared activeTasks].count > 0;
    _floatingLaunchIsCancel = busy;
    ThemeManager *theme = ThemeManager.shared;
    if (busy) {
        [_floatingLaunchBtn setImage:[UIImage systemImageNamed:@"stop.fill"] forState:UIControlStateNormal];
        _floatingLaunchBtn.backgroundColor = theme.errorColor;
        _floatingLaunchBtn.accessibilityLabel = @"Cancel downloads (long-press for account)";
    } else {
        [_floatingLaunchBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
        _floatingLaunchBtn.backgroundColor = theme.accentColor;
        _floatingLaunchBtn.accessibilityLabel = @"Play (long-press for account)";
    }
    _floatingLaunchBtn.tintColor = theme.buttonTextColor;
}

- (void)resetUIScaleGesture:(UITapGestureRecognizer *)gesture {
    if (ThemeManager.shared.uiScale == 1.0) return;
    ThemeManager.shared.uiScale = 1.0;
    [ThemeManager.shared applyUIScaleToAllWindows];
    [[HapticManager shared] play:HapticTypeMedium];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

@implementation UINavigationController (LockLandscape)
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return amethyst_orientation_mask();
}
@end

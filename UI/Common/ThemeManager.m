#import "ThemeManager.h"
#import <CoreImage/CoreImage.h>
#import <PhotosUI/PhotosUI.h>
#import "utils.h"
#import "AmethystBlurView.h"
#import "UIView+LiquidGlass.h"
#import "WitchPluginTheme.h"
#import <objc/runtime.h>

NSString * const ThemeDidChangeNotification = @"ThemeDidChangeNotification";
NSString * const ShellBorderDidChangeNotification = @"ShellBorderDidChangeNotification";

@interface ThemeManager ()
@property (nonatomic) UITraitCollection *currentTraitCollection;
@property (nonatomic) NSMutableDictionary *colorOverrides;
@property (nonatomic) NSUInteger backgroundBlurGeneration;
- (void)applyNavigationBarAppearanceToBar:(UINavigationBar *)bar;
@end

static const void * const kAmethystNavBarGlassKey = &kAmethystNavBarGlassKey;

static UIView *AmethystNavBarBackgroundHost(UINavigationBar *bar) {
    for (UIView *sub in bar.subviews) {
        if ([NSStringFromClass(sub.class) isEqualToString:@"_UIBarBackground"]) return sub;
    }
    return bar;
}

static void AmethystUpdateNavBarGlass(UINavigationBar *bar) {
    if (!bar) return;
    AmethystBlurView *glass = objc_getAssociatedObject(bar, kAmethystNavBarGlassKey);
    if (![UIView lg_isEnabled]) {
        if (glass) {
            [glass removeFromSuperview];
            objc_setAssociatedObject(bar, kAmethystNavBarGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    UIView *host = AmethystNavBarBackgroundHost(bar);
    if (glass && glass.superview == host && !glass.hidden) return;
    if (!glass) {
        glass = [[AmethystBlurView alloc] initWithPrefKey:@"amethyst_settings_blur" glassEligible:YES];
        glass.userInteractionEnabled = NO;
        objc_setAssociatedObject(bar, kAmethystNavBarGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass.superview != host) {
        [glass removeFromSuperview];
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        [host insertSubview:glass atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [glass.topAnchor constraintEqualToAnchor:host.topAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
            [glass.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        ]];
    }
    glass.hidden = NO;
    [host sendSubviewToBack:glass];
}

@implementation ThemeManager

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod([UINavigationBar class], @selector(didMoveToWindow));
        Method replacement = class_getInstanceMethod([UINavigationBar class], @selector(am_navDidMoveToWindow));
        if (original && replacement) method_exchangeImplementations(original, replacement);
        original = class_getInstanceMethod([UINavigationBar class], @selector(layoutSubviews));
        replacement = class_getInstanceMethod([UINavigationBar class], @selector(am_navLayoutSubviews));
        if (original && replacement) method_exchangeImplementations(original, replacement);
    });
}

+ (ThemeManager *)shared {
    static ThemeManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _interfaceStyle = UIUserInterfaceStyleUnspecified;
        _colorOverrides = [NSMutableDictionary dictionary];
        _backgroundBlurIntensity = 0;
        _uiOpacity = 1.0;
        _cardOpacity = 1.0;
        _uiScale = 1.0;
        // Manual Dark/Light must stick on windows created later (sheets,
        // pickers, dialogs) — they default to Unspecified (follow system).
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowBecameKey:) name:UIWindowDidBecomeKeyNotification object:nil];
        // Keep nav bars (Done/Save/title) on the current theme whenever any
        // appearance value changes; the selector only restyles bars, so the
        // broadcast cannot recurse.
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyNavigationBarTheme) name:ThemeDidChangeNotification object:nil];
        // The "UI panels blur" slider posts this dedicated notification while
        // it is dragged; nav bars should follow the frost change live too.
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyNavigationBarTheme) name:AmethystBlurIntensityDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyNavigationBarTheme) name:LiquidGlassDidChangeNotification object:nil];
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{
            @"amethyst_ui_opacity": @1.0,
            @"amethyst_card_opacity": @1.0,
            @"amethyst_ui_scale": @1.0,
            @"amethyst_ui_border_enabled": @NO,
            @"amethyst_ui_border_width": @1.0,
            @"amethyst_ui_border_radius": @10.0,
            @"amethyst_shell_gap": @0,
            @"amethyst_shell_inner_gap": @0,
            @"amethyst_settings_blur": @55,
            @"amethyst_topbar_blur": @55,
            @"amethyst_sidebar_blur": @55,
            @"amethyst_rightpanel_blur": @55,
            @"amethyst_bar_border_width": @1.0
        }];
        [self loadSavedPreferences];
    }
    return self;
}

- (void)loadSavedPreferences {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSInteger style = [defaults integerForKey:@"amethyst_interface_style"];
    if (style > 0) {
        _interfaceStyle = style;
    }

    NSArray *colorKeys = @[@"amethyst_accent_color", @"amethyst_bg_color", @"amethyst_card_bg_color",
                           @"amethyst_sidebar_bg_color", @"amethyst_topbar_bg_color", @"amethyst_rightpanel_bg_color",
                           @"amethyst_text_color", @"amethyst_secondary_text_color", @"amethyst_ui_border_color"];
    for (NSString *key in colorKeys) {
        [self loadModeColorsForKey:key legacyHex:[defaults stringForKey:key]];
    }

    _backgroundBlurIntensity = [defaults floatForKey:@"amethyst_bg_blur"];
    _uiOpacity = [defaults floatForKey:@"amethyst_ui_opacity"];
    _cardOpacity = [defaults floatForKey:@"amethyst_card_opacity"];
    if (_cardOpacity < 0.0 || _cardOpacity > 1.0) _cardOpacity = 1.0;
    _uiScale = [defaults floatForKey:@"amethyst_ui_scale"];
    if (_uiScale < 0.5 || _uiScale > 1.5) _uiScale = 1.0;
    _uiBorderEnabled = [defaults boolForKey:@"amethyst_ui_border_enabled"];
    _uiBorderWidth = [defaults floatForKey:@"amethyst_ui_border_width"];
    _uiBorderCornerRadius = [defaults floatForKey:@"amethyst_ui_border_radius"];

    NSString *imgPath = [defaults stringForKey:@"amethyst_bg_image"];
    if (imgPath) {
        _backgroundImage = [UIImage imageWithContentsOfFile:imgPath];
        [self processBackgroundBlur];
    }

    NSString *videoPath = [defaults stringForKey:@"amethyst_bg_video"];
    if (videoPath) {
        _backgroundVideoURL = [NSURL fileURLWithPath:videoPath];
    }
}

- (void)loadModeColorsForKey:(NSString *)key legacyHex:(NSString *)legacyHex {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *darkKey = [self modePrefKeyFor:key dark:YES];
    NSString *lightKey = [self modePrefKeyFor:key dark:NO];
    NSString *darkHex = [defaults stringForKey:darkKey];
    NSString *lightHex = [defaults stringForKey:lightKey];

    if (legacyHex && !darkHex && !lightHex) {
        [defaults setObject:legacyHex forKey:darkKey];
        [defaults setObject:legacyHex forKey:lightKey];
        [defaults removeObjectForKey:key];
        _colorOverrides[darkKey] = [self colorFromHex:legacyHex];
        _colorOverrides[lightKey] = [self colorFromHex:legacyHex];
        return;
    }
    if (darkHex) _colorOverrides[darkKey] = [self colorFromHex:darkHex];
    if (lightHex) _colorOverrides[lightKey] = [self colorFromHex:lightHex];
}

- (NSString *)modePrefKeyFor:(NSString *)key dark:(BOOL)dark {
    return [key stringByAppendingFormat:@".%@", dark ? @"dark" : @"light"];
}

- (UIColor *)colorOverrideForKey:(NSString *)key {
    return [self colorOverrideForKey:key darkMode:self.isDarkMode];
}

- (UIColor *)colorOverrideForKey:(NSString *)key darkMode:(BOOL)dark {
    UIColor *color = _colorOverrides[[self modePrefKeyFor:key dark:dark]];
    if (!color) color = _colorOverrides[key];
    if (!color) color = [WitchPluginTheme colorForKey:key dark:dark];
    return color;
}

- (void)setBackgroundImage:(UIImage *)backgroundImage {
    _backgroundImage = backgroundImage;
    _blurredBackgroundImage = nil;
    _backgroundVideoURL = nil;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"amethyst_bg_video"];
    if (backgroundImage && _backgroundBlurIntensity > 0) {
        [self processBackgroundBlur];
    }
    [self broadcastThemeChange];
}

- (void)setBackgroundVideoURL:(NSURL *)backgroundVideoURL {
    _backgroundVideoURL = backgroundVideoURL;
    _backgroundImage = nil;
    _blurredBackgroundImage = nil;
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"amethyst_bg_image"];
    if (backgroundVideoURL) {
        [[NSUserDefaults standardUserDefaults] setObject:backgroundVideoURL.path forKey:@"amethyst_bg_video"];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"amethyst_bg_video"];
    }
    [self broadcastThemeChange];
}

- (BOOL)hasCustomBackground {
    return _backgroundImage != nil || _backgroundVideoURL != nil;
}

- (UIColor *)contentBackgroundColor {
    // With Liquid Glass on, content screens must stay transparent so their
    // glass surface can sample the root background/wallpaper behind them.
    if (self.hasCustomBackground || [UIView lg_isEnabled]) {
        return [UIColor clearColor];
    }
    return self.backgroundColor;
}

- (void)setBackgroundBlurIntensity:(CGFloat)backgroundBlurIntensity {
    _backgroundBlurIntensity = backgroundBlurIntensity;
    [[NSUserDefaults standardUserDefaults] setFloat:backgroundBlurIntensity forKey:@"amethyst_bg_blur"];
    if (_backgroundImage) {
        [self processBackgroundBlur];
    }
    [self broadcastThemeChange];
}

- (void)setUiBorderEnabled:(BOOL)uiBorderEnabled {
    _uiBorderEnabled = uiBorderEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:uiBorderEnabled forKey:@"amethyst_ui_border_enabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self notifyShellBorderChange];
}

- (UIColor *)uiBorderColor {
    return [self colorOverrideForKey:@"amethyst_ui_border_color"] ?: [self.accentColor colorWithAlphaComponent:0.72];
}

- (void)setUiBorderWidth:(CGFloat)uiBorderWidth {
    _uiBorderWidth = MAX(0.0, MIN(uiBorderWidth, 4.0));
    [[NSUserDefaults standardUserDefaults] setFloat:_uiBorderWidth forKey:@"amethyst_ui_border_width"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self notifyShellBorderChange];
}

- (void)setUiBorderCornerRadius:(CGFloat)uiBorderCornerRadius {
    _uiBorderCornerRadius = MAX(0, MIN(uiBorderCornerRadius, 28.0));
    [[NSUserDefaults standardUserDefaults] setFloat:_uiBorderCornerRadius forKey:@"amethyst_ui_border_radius"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self notifyShellBorderChange];
}

- (void)setUiOpacity:(CGFloat)uiOpacity {
    _uiOpacity = MAX(0.0, MIN(uiOpacity, 1.0));
    [[NSUserDefaults standardUserDefaults] setFloat:_uiOpacity forKey:@"amethyst_ui_opacity"];
    [self broadcastThemeChange];
}

- (void)setCardOpacity:(CGFloat)cardOpacity {
    _cardOpacity = MAX(0.0, MIN(cardOpacity, 1.0));
    [[NSUserDefaults standardUserDefaults] setFloat:_cardOpacity forKey:@"amethyst_card_opacity"];
    [self broadcastThemeChange];
}

- (void)setUiScale:(CGFloat)uiScale {
    _uiScale = MAX(0.5, MIN(uiScale, 1.5));
    [[NSUserDefaults standardUserDefaults] setFloat:_uiScale forKey:@"amethyst_ui_scale"];
}

// Browser-zoom scale for the launcher shell: the root view is laid out on a
// virtual canvas of (window / scale) and then scaled to exactly fill the
// window, so the shell always covers the screen edge-to-edge while every
// control inside gets smaller/larger. A bare transform alone shrinks the
// rendered shell toward its center and leaves the window background visible
// around it, which is the bug this replaces. Returns YES when something
// changed (so callers can skip redundant layout passes).
- (BOOL)applyUIScaleToRootView:(UIView *)rootView inWindow:(UIWindow *)window {
    if (!rootView || !window) return NO;
    CGFloat scale = _uiScale;
    if (scale <= 0) scale = 1.0;

    CGRect winBounds = window.bounds;
    CGFloat w = MAX(winBounds.size.width, 1.0);
    CGFloat h = MAX(winBounds.size.height, 1.0);
    CGPoint center = CGPointMake(CGRectGetMidX(winBounds), CGRectGetMidY(winBounds));
    CGAffineTransform wantTransform = (fabs(scale - 1.0) < 0.001)
        ? CGAffineTransformIdentity
        : CGAffineTransformMakeScale(scale, scale);
    CGSize wantBounds = (fabs(scale - 1.0) < 0.001)
        ? CGSizeMake(w, h)
        : CGSizeMake(w / scale, h / scale);

    BOOL unchanged = CGAffineTransformEqualToTransform(rootView.transform, wantTransform) &&
        fabs(rootView.bounds.size.width - wantBounds.width) < 0.5 &&
        fabs(rootView.bounds.size.height - wantBounds.height) < 0.5 &&
        fabs(rootView.center.x - center.x) < 0.5 &&
        fabs(rootView.center.y - center.y) < 0.5;
    if (unchanged) return NO;

    // Clear the transform before touching bounds/center so the frame math
    // happens in plain, untransformed points.
    rootView.transform = CGAffineTransformIdentity;
    rootView.bounds = CGRectMake(0, 0, wantBounds.width, wantBounds.height);
    rootView.center = center;
    rootView.transform = wantTransform;
    return YES;
}

// Browser-zoom for one presented sheet/page view: same math as the root
// shell, but the virtual canvas comes from the view's own frame (the
// system-sized sheet card), so the card keeps its position and size while
// the contents inside zoom. Skips frames that are not laid out yet.
- (void)applyUIScaleToPresentedView:(UIView *)presentedView scale:(CGFloat)scale {
    if (!presentedView) return;
    CGRect frame = presentedView.frame;
    if (frame.size.width < 0.5 || frame.size.height < 0.5) return;
    CGFloat w = frame.size.width;
    CGFloat h = frame.size.height;
    CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    CGAffineTransform wantTransform = (fabs(scale - 1.0) < 0.001)
        ? CGAffineTransformIdentity
        : CGAffineTransformMakeScale(scale, scale);
    CGSize wantBounds = (fabs(scale - 1.0) < 0.001)
        ? CGSizeMake(w, h)
        : CGSizeMake(w / scale, h / scale);

    BOOL unchanged = CGAffineTransformEqualToTransform(presentedView.transform, wantTransform) &&
        fabs(presentedView.bounds.size.width - wantBounds.width) < 0.5 &&
        fabs(presentedView.bounds.size.height - wantBounds.height) < 0.5 &&
        fabs(presentedView.center.x - center.x) < 0.5 &&
        fabs(presentedView.center.y - center.y) < 0.5;
    if (unchanged) return;

    presentedView.transform = CGAffineTransformIdentity;
    presentedView.bounds = CGRectMake(0, 0, wantBounds.width, wantBounds.height);
    presentedView.center = center;
    presentedView.transform = wantTransform;
}

// System-provided presentations keep their own look and physical size —
// alerts, the document/photo pickers and the share sheet render (and hit-test)
// through system machinery, so a zoom transform desynchronizes touches from
// what is on screen (e.g. the Files picker's Open button stops responding).
static BOOL KeepsSystemSizeWhenScaled(UIViewController *vc) {
    if ([vc isKindOfClass:UIAlertController.class]) return YES;
    if ([vc isKindOfClass:[UIDocumentPickerViewController class]]) return YES;
    if ([vc isKindOfClass:[PHPickerViewController class]]) return YES;
    if ([vc isKindOfClass:[UIImagePickerController class]]) return YES;
    if ([vc isKindOfClass:[UIActivityViewController class]]) return YES;
    // The virtual controls editor maps raw screen coordinates into the game,
    // so it must stay 1:1 like the Minecraft surface.
    Class controlsEditorClass = NSClassFromString(@"CustomControlsViewController");
    return controlsEditorClass && [vc isKindOfClass:controlsEditorClass];
}

static void WalkPresentedForScale(UIViewController *from, CGFloat scale, ThemeManager *tm) {
    UIViewController *presented = from.presentedViewController;
    if (!presented) return;
    if (!KeepsSystemSizeWhenScaled(presented)) {
        [tm applyUIScaleToPresentedView:presented.view scale:scale];
        // Sheets can present further pages on top of themselves.
        WalkPresentedForScale(presented, scale, tm);
    }
}

- (void)applyUIScaleToAllWindows {
    Class rootClass = NSClassFromString(@"AmethystRootViewController");
    Class appSheetHostClass = NSClassFromString(@"AppSheetHostVC");
    Class guideClass = NSClassFromString(@"WitchGuideViewController");
    Class gameClass = NSClassFromString(@"SurfaceViewController");
    CGFloat scale = _uiScale;
    if (scale <= 0) scale = 1.0;

    void (^apply)(UIWindow *) = ^(UIWindow *window) {
        if (![window isKindOfClass:[UIWindow class]]) return;
        // Zoom the launcher shell, AppSheet picker windows and every sheet or
        // page presented inside them (Settings, profile pages, pickers...).
        // The Minecraft surface and system keyboards stay at 100%, so game
        // coordinates never change.
        UIViewController *root = window.rootViewController;
        BOOL zoomable = (rootClass && root && [root isKindOfClass:rootClass]) ||
            (root && [root conformsToProtocol:NSProtocolFromString(@"WitchRootHost")]) ||
            (guideClass && root && [root isKindOfClass:guideClass]) ||
            (appSheetHostClass && root && [root isKindOfClass:appSheetHostClass]);
        if (zoomable) {
            [self applyUIScaleToRootView:root.view inWindow:window];
            WalkPresentedForScale(root, scale, self);
            return;
        }
        // In-game: the same window swaps its root to the game controller. The
        // surface itself stays 1:1, but the settings/perf sheets presented on
        // top of it still follow the launcher's UI scale.
        BOOL gameRoot = gameClass && root && [root isKindOfClass:gameClass];
        if (gameRoot) {
            WalkPresentedForScale(root, scale, self);
        }
    };

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) apply(window);
    }
    for (UIWindow *window in UIApplication.sharedApplication.windows) apply(window);
}

- (UINavigationBarAppearance *)navigationBarAppearance {
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    if ([UIView lg_isEnabled]) {
        [appearance configureWithTransparentBackground];
        appearance.backgroundColor = [UIColor clearColor];
    } else {
        // Frost follows the user's "UI panels blur" slider: > 0 keeps the system
        // translucent material (content scrolls under and blurs through it),
        // 0 makes the bar fully opaque. Both are tinted with the top-bar color.
        BOOL frost = [AmethystBlurView blurEnabledForKey:@"amethyst_settings_blur"];
        if (frost) {
            [appearance configureWithDefaultBackground];
        } else {
            [appearance configureWithOpaqueBackground];
        }
        appearance.backgroundColor = self.topBarBackgroundColor;
    }
    appearance.titleTextAttributes = @{NSForegroundColorAttributeName: self.primaryTextColor};
    appearance.largeTitleTextAttributes = @{NSForegroundColorAttributeName: self.primaryTextColor};
    appearance.shadowColor = [UIView lg_isEnabled] ? [UIColor clearColor] : [self.separatorColor colorWithAlphaComponent:0.6];
    appearance.shadowImage = [UIImage new];
    return appearance;
}

- (void)applyNavigationBarAppearanceToBar:(UINavigationBar *)bar {
    if (!bar) return;
    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance *appearance = [self navigationBarAppearance];
        bar.standardAppearance = appearance;
        bar.scrollEdgeAppearance = appearance;
        bar.compactAppearance = appearance;
    }
    bar.tintColor = self.accentColor;
    AmethystUpdateNavBarGlass(bar);
}

static void WalkNavBarsForTheme(UIView *view, UINavigationBarAppearance *appearance, UIColor *tint) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UINavigationBar class]]) {
            UINavigationBar *bar = (UINavigationBar *)sub;
            bar.standardAppearance = appearance;
            bar.scrollEdgeAppearance = appearance;
            bar.compactAppearance = appearance;
            bar.tintColor = tint;
            AmethystUpdateNavBarGlass(bar);
        } else {
            WalkNavBarsForTheme(sub, appearance, tint);
        }
    }
}

- (void)applyNavigationBarTheme {
    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance *appearance = [self navigationBarAppearance];
        UIColor *tint = self.accentColor;

        // Future bars pick this up from the proxy (tintColor is not an
        // appearance selector, so the tint travels via the window's tint).
        [UINavigationBar appearance].standardAppearance = appearance;
        [UINavigationBar appearance].scrollEdgeAppearance = appearance;
        [UINavigationBar appearance].compactAppearance = appearance;

        // ...while bars already on screen are updated directly, because the
        // proxy is only re-resolved for views entering a window. Root-class
        // windows also take the accent as their tint, so every control and
        // future nav bar inside (sheets included) inherits it.
        Class rootClass = NSClassFromString(@"AmethystRootViewController");
        void (^apply)(UIWindow *) = ^(UIWindow *window) {
            WalkNavBarsForTheme(window, appearance, tint);
            if (window.rootViewController &&
                ((rootClass && [window.rootViewController isKindOfClass:rootClass]) ||
                 [window.rootViewController conformsToProtocol:NSProtocolFromString(@"WitchRootHost")])) {
                window.tintColor = tint;
            }
        };
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) apply(window);
        }
        for (UIWindow *window in UIApplication.sharedApplication.windows) apply(window);
    }
}

- (void)updateBackgroundBlur {
    if (_backgroundImage && _backgroundBlurIntensity > 0) {
        [self processBackgroundBlur];
    } else {
        _blurredBackgroundImage = nil;
    }
    [self broadcastThemeChange];
}

- (void)processBackgroundBlur {
    if (!_backgroundImage || _backgroundBlurIntensity <= 0) {
        _blurredBackgroundImage = nil;
        return;
    }
    CGImageRef cgImage = _backgroundImage.CGImage;
    if (!cgImage) {
        _blurredBackgroundImage = nil;
        return;
    }
    NSUInteger generation = ++_backgroundBlurGeneration;
    CGFloat radius = _backgroundBlurIntensity;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        CIImage *inputImage = [CIImage imageWithCGImage:cgImage];
        CGRect extent = inputImage.extent;

        // Clamp the edge pixels outward before blurring: CIGaussianBlur
        // samples outside the image as transparent black, which produced a
        // dark border around the blurred background. Clamping extends the
        // outermost pixels so the blur fades into real content instead.
        CIFilter *clampFilter = [CIFilter filterWithName:@"CIAffineClamp"];
        [clampFilter setValue:inputImage forKey:kCIInputImageKey];
        [clampFilter setValue:[NSValue valueWithCGAffineTransform:CGAffineTransformIdentity] forKey:@"inputTransform"];

        CIFilter *filter = [CIFilter filterWithName:@"CIGaussianBlur"];
        [filter setValue:clampFilter.outputImage forKey:kCIInputImageKey];
        [filter setValue:@(radius) forKey:kCIInputRadiusKey];

        // Crop back to the original extent so the (larger) blurred output
        // matches the source image dimensions exactly.
        CIContext *context = [CIContext contextWithOptions:nil];
        CGImageRef cgImage = [context createCGImage:filter.outputImage fromRect:extent];
        UIImage *blurred = cgImage ? [UIImage imageWithCGImage:cgImage] : nil;
        if (cgImage) CGImageRelease(cgImage);

        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_backgroundBlurGeneration) return;
            self->_blurredBackgroundImage = blurred ?: self->_backgroundImage;
            [self broadcastThemeChange];
        });
    });
}

- (UIColor *)colorFromHex:(NSString *)hex {
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 6) {
        unsigned int rgb = 0;
        [[NSScanner scannerWithString:hex] scanHexInt:&rgb];
        return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0
                               alpha:1.0];
    }
    return self.accentColor;
}

- (UIColor *)lighterColor:(UIColor *)color {
    CGFloat h, s, b, a;
    if ([color getHue:&h saturation:&s brightness:&b alpha:&a]) {
        return [UIColor colorWithHue:h saturation:MAX(s - 0.1, 0) brightness:MIN(b + 0.15, 1.0) alpha:a];
    }
    return color;
}

- (BOOL)isDarkMode {
    if (_interfaceStyle == UIUserInterfaceStyleUnspecified) {
        return UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    return _interfaceStyle == UIUserInterfaceStyleDark;
}

- (UIColor *)accentColor {
    // Default look is monochrome: black buttons in light mode, white in dark.
    // Any saved custom color still wins over this fallback.
    return [self colorOverrideForKey:@"amethyst_accent_color"]
        ?: ([self isDarkMode] ? [UIColor whiteColor] : [UIColor blackColor]);
}

- (UIColor *)accentHoverColor {
    return [self lighterColor:self.accentColor];
}

- (UIColor *)backgroundColor {
    UIColor *override = [self colorOverrideForKey:@"amethyst_bg_color"];
    UIColor *color = override;
    if (!color) color = [self isDarkMode] ? [UIColor colorWithRed:0.039 green:0.039 blue:0.047 alpha:1.0] : [UIColor colorWithRed:0.949 green:0.949 blue:0.957 alpha:1.0];
    return [color colorWithAlphaComponent:_uiOpacity];
}

- (UIColor *)cardBackgroundColor {
    UIColor *override = [self colorOverrideForKey:@"amethyst_card_bg_color"];
    UIColor *color = override;
    if (!color) color = [self isDarkMode] ? [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1.0] : [UIColor whiteColor];
    CGFloat alpha = _uiOpacity * _cardOpacity;
    // When Liquid Glass is on, let the glass surface under tables/cards show
    // through instead of covering it with an opaque card fill.
    if ([UIView lg_isEnabled]) {
        alpha *= 0.45;
    }
    return [color colorWithAlphaComponent:alpha];
}

- (UIColor *)sidebarBackgroundColor {
    UIColor *override = [self colorOverrideForKey:@"amethyst_sidebar_bg_color"];
    UIColor *color = override;
    if (!color) color = [self isDarkMode] ? [UIColor colorWithRed:0.051 green:0.051 blue:0.059 alpha:1.0] : [UIColor colorWithRed:0.969 green:0.969 blue:0.973 alpha:1.0];
    return [color colorWithAlphaComponent:_uiOpacity];
}

- (UIColor *)topBarBackgroundColor {
    UIColor *override = [self colorOverrideForKey:@"amethyst_topbar_bg_color"];
    UIColor *color = override;
    if (!color) color = [self isDarkMode] ? [UIColor colorWithRed:0.055 green:0.055 blue:0.063 alpha:1.0] : [UIColor colorWithRed:0.973 green:0.973 blue:0.976 alpha:1.0];
    return [color colorWithAlphaComponent:_uiOpacity];
}

- (UIColor *)rightPanelBackgroundColor {
    UIColor *override = [self colorOverrideForKey:@"amethyst_rightpanel_bg_color"];
    UIColor *color = override;
    if (!color) color = [self isDarkMode] ? [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1.0] : [UIColor whiteColor];
    return [color colorWithAlphaComponent:_uiOpacity];
}

- (UIColor *)primaryTextColor {
    return [self colorOverrideForKey:@"amethyst_text_color"]
        ?: ([self isDarkMode] ? [UIColor whiteColor] : [UIColor blackColor]);
}

- (UIColor *)secondaryTextColor {
    return [self colorOverrideForKey:@"amethyst_secondary_text_color"]
        ?: ([self isDarkMode] ? [UIColor colorWithRed:0.596 green:0.596 blue:0.620 alpha:1.0] : [UIColor colorWithRed:0.557 green:0.557 blue:0.576 alpha:1.0]);
}

- (UIColor *)separatorColor {
    return [self isDarkMode] ? [UIColor colorWithRed:0.220 green:0.220 blue:0.227 alpha:1.0] : [UIColor colorWithRed:0.780 green:0.780 blue:0.800 alpha:1.0];
}

- (UIColor *)successColor {
    return [UIColor colorWithRed:0.384 green:1.0 blue:0.541 alpha:1.0];
}

- (UIColor *)warningColor {
    return [UIColor colorWithRed:1.0 green:0.937 blue:0.459 alpha:1.0];
}

- (UIColor *)errorColor {
    return [UIColor colorWithRed:1.0 green:0.388 blue:0.357 alpha:1.0];
}

- (UIColor *)contrastTextColorForBackground:(UIColor *)background {
    // Contrast against the given background so text stays readable on
    // both black/white defaults and user-picked colors.
    CGFloat r, g, b, a;
    if ([background getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat luminance = 0.299 * r + 0.587 * g + 0.114 * b;
        return luminance > 0.55 ? [UIColor blackColor] : [UIColor whiteColor];
    }
    return [self isDarkMode] ? [UIColor blackColor] : [UIColor whiteColor];
}

- (UIColor *)buttonTextColor {
    return [self contrastTextColorForBackground:self.accentColor];
}

- (void)styleSegmentedControl:(UISegmentedControl *)seg {
    if (!seg) return;
    UIColor *selBg = self.accentColor;
    seg.selectedSegmentTintColor = selBg;
    UIColor *selText = [self contrastTextColorForBackground:selBg];
    NSDictionary *normal = [seg titleTextAttributesForState:UIControlStateNormal];
    NSDictionary *selected = [seg titleTextAttributesForState:UIControlStateSelected];
    UIFont *normalFont = normal[NSFontAttributeName];
    UIFont *selectedFont = selected[NSFontAttributeName];
    if (![normalFont isKindOfClass:[UIFont class]]) {
        normalFont = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    }
    if (![selectedFont isKindOfClass:[UIFont class]]) {
        selectedFont = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    }
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: self.primaryTextColor, NSFontAttributeName: normalFont} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: selText, NSFontAttributeName: selectedFont} forState:UIControlStateSelected];
}

// Theme a UISearchBar so it never shows the system's opaque white/gray
// chrome (iOS 26 paints Minimal-style bars with a heavy glass fill that
// covers the launcher theme). The bar itself goes transparent and the field
// uses the same translucent fill recipe as AppSheet text inputs, so search
// rows blend with any background and follow the user's colors.
- (void)styleSearchBar:(UISearchBar *)bar {
    if (!bar) return;
    bar.backgroundColor = [UIColor clearColor];
    bar.barTintColor = [UIColor clearColor];
    bar.backgroundImage = [UIImage new];
    bar.tintColor = self.accentColor;
    if (@available(iOS 13.0, *)) {
        UITextField *field = bar.searchTextField;
        field.backgroundColor = [self.separatorColor colorWithAlphaComponent:0.35];
        field.textColor = self.primaryTextColor;
        if (field.leftView) field.leftView.tintColor = self.secondaryTextColor;
    }
    NSString *placeholder = bar.placeholder;
    if (placeholder.length > 0) {
        if (@available(iOS 13.0, *)) {
            bar.searchTextField.attributedPlaceholder =
                [[NSAttributedString alloc] initWithString:placeholder
                attributes:@{NSForegroundColorAttributeName: self.secondaryTextColor}];
        }
    }
}

- (void)applyAccentColor:(UIColor *)color {
    [self applyAccentColor:color darkMode:self.isDarkMode];
}

- (void)applyAccentColor:(UIColor *)color darkMode:(BOOL)dark {
    NSString *modeKey = [self modePrefKeyFor:@"amethyst_accent_color" dark:dark];
    _colorOverrides[modeKey] = color;
    NSString *hex = [self hexStringFromColor:color];
    [[NSUserDefaults standardUserDefaults] setObject:hex forKey:modeKey];
    [self broadcastThemeChange];
}

- (void)applyColor:(UIColor *)color forKey:(NSString *)key {
    [self applyColor:color forKey:key darkMode:self.isDarkMode];
}

- (void)applyColor:(UIColor *)color forKey:(NSString *)key darkMode:(BOOL)dark {
    NSString *modeKey = [self modePrefKeyFor:key dark:dark];
    _colorOverrides[modeKey] = color;
    NSString *hex = [self hexStringFromColor:color];
    [[NSUserDefaults standardUserDefaults] setObject:hex forKey:modeKey];
    [self broadcastThemeChange];
}

- (NSString *)hexStringFromColor:(UIColor *)color {
    CGFloat r, g, b, a;
    [color getRed:&r green:&g blue:&b alpha:&a];
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)(r * 255), (int)(g * 255), (int)(b * 255)];
}

- (void)applyInterfaceStyle:(UIUserInterfaceStyle)style {
    _interfaceStyle = style;
    [[NSUserDefaults standardUserDefaults] setInteger:style forKey:@"amethyst_interface_style"];
    [self broadcastThemeChange];
}

- (void)applyThemeToAllWindows {
    // Iterate scenes: sharedApplication.windows can miss the key window,
    // which left manual Dark/Light switches with no visible effect.
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            window.overrideUserInterfaceStyle = _interfaceStyle;
        }
    }
    // Fallback for any window not attached to a scene yet.
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        window.overrideUserInterfaceStyle = _interfaceStyle;
    }
    [self applyUIScaleToAllWindows];
    [self applyNavigationBarTheme];
    [self broadcastThemeChange];
}

- (void)windowBecameKey:(NSNotification *)note {
    UIWindow *window = note.object;
    if ([window isKindOfClass:[UIWindow class]]) {
        if (_interfaceStyle != UIUserInterfaceStyleUnspecified) {
            window.overrideUserInterfaceStyle = _interfaceStyle;
        }
        [self applyUIScaleToAllWindows];
        // Newly presented sheets create their nav bar just before becoming
        // key; give it the themed appearance here so it never flashes the
        // default system look.
        [self applyNavigationBarTheme];
    }
}

- (void)broadcastThemeChange {
    [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
}

- (void)notifyShellBorderChange {
    // Cheap path: only the root shell redraws the outline right now.
    [[NSNotificationCenter defaultCenter] postNotificationName:ShellBorderDidChangeNotification object:nil];
    // Everything else (panels, cells) gets one full broadcast once the
    // slider settles, instead of one per drag tick.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fireCoalescedThemeBroadcast) object:nil];
    [self performSelector:@selector(fireCoalescedThemeBroadcast) withObject:nil afterDelay:0.3];
}

- (void)fireCoalescedThemeBroadcast {
    [self broadcastThemeChange];
}

- (BOOL)shouldApplyBorderToView:(UIView *)view {
    return NO;
}

- (BOOL)shouldSkipCornerRadiusForView:(UIView *)view {
    return YES;
}

- (void)applyBorderStyleToViewTree:(UIView *)view {
}

- (void)applyBorderStyleToAllWindows {
}

- (void)resetAppearance {
    [_colorOverrides removeAllObjects];

    // The border color is an appearance color like the others; leaving it out
    // made it survive a reset (it was read back on the next launch).
    NSArray *colorKeys = @[@"amethyst_accent_color", @"amethyst_bg_color", @"amethyst_card_bg_color",
                           @"amethyst_sidebar_bg_color", @"amethyst_topbar_bg_color", @"amethyst_rightpanel_bg_color",
                           @"amethyst_text_color", @"amethyst_secondary_text_color", @"amethyst_ui_border_color"];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in colorKeys) {
        [defaults removeObjectForKey:[self modePrefKeyFor:key dark:YES]];
        [defaults removeObjectForKey:[self modePrefKeyFor:key dark:NO]];
        [defaults removeObjectForKey:key];
    }

    // Reset every visual preference shown in Appearance, not just the colors:
    // panel blurs, border/shell values and the remaining sliders used to keep
    // their old values after tapping Reset Appearance.
    NSArray *appearanceKeys = @[@"amethyst_bg_image", @"amethyst_bg_video", @"amethyst_bg_blur",
                                @"amethyst_ui_opacity", @"amethyst_card_opacity", @"amethyst_ui_scale",
                                @"amethyst_settings_blur", @"amethyst_topbar_blur",
                                @"amethyst_sidebar_blur", @"amethyst_rightpanel_blur",
                                @"amethyst_ui_border_enabled", @"amethyst_ui_border_width",
                                @"amethyst_ui_border_radius", @"amethyst_shell_gap",
                                @"amethyst_shell_inner_gap"];
    for (NSString *key in appearanceKeys) {
        [defaults removeObjectForKey:key];
    }

    _backgroundImage = nil;
    _blurredBackgroundImage = nil;
    _backgroundVideoURL = nil;
    _backgroundBlurIntensity = 0;
    _uiOpacity = 1.0;
    _cardOpacity = 1.0;
    _uiScale = 1.0;
    // The border properties are plain ivars cached at launch; removing the
    // defaults alone left the old outline on screen until the next launch.
    _uiBorderEnabled = NO;
    _uiBorderWidth = 1.0;
    _uiBorderCornerRadius = 10.0;

    NSString *imgPath = amethyst_hidden_path(@"amethyst_bg.png");
    [[NSFileManager defaultManager] removeItemAtPath:imgPath error:nil];
    NSString *videoPath = amethyst_hidden_path(@"amethyst_bg.mp4");
    [[NSFileManager defaultManager] removeItemAtPath:videoPath error:nil];

    [self applyUIScaleToAllWindows];
    [self broadcastThemeChange];
}

@end

@implementation UINavigationBar (AmethystLiquidGlass)

- (void)am_navDidMoveToWindow {
    [self am_navDidMoveToWindow];
    if (self.window) {
        __weak UINavigationBar *weakBar = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            UINavigationBar *bar = weakBar;
            if (bar) [[ThemeManager shared] applyNavigationBarAppearanceToBar:bar];
        });
    }
}

- (void)am_navLayoutSubviews {
    [self am_navLayoutSubviews];
    if (self.window) AmethystUpdateNavBarGlass(self);
}

@end

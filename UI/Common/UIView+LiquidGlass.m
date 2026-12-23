#import "UIView+LiquidGlass.h"
#import "ThemeManager.h"
#import "LauncherPreferences.h"
#import <LiquidGlassKit/LiquidGlassKit-Swift.h>
#import <objc/runtime.h>

NSString * const LiquidGlassDidChangeNotification = @"LiquidGlassDidChangeNotification";
NSString * const kLiquidGlassTag = @"__lg_glass_view";

static void * const kLiquidGlassConfigKey = (void *)&kLiquidGlassConfigKey;

@interface AmethystLiquidGlassConfig : NSObject
@property (nonatomic, strong) UIColor *tintColor;
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic) CACornerMask maskedCorners;
@property (nonatomic, strong) UIColor *baseColor;
@property (nonatomic) BOOL baseColorCaptured;
@property (nonatomic) BOOL requiresUIToggle;
@property (nonatomic, strong) UIView *effectView;
@end

@implementation AmethystLiquidGlassConfig
@end

static UIColor *LGAdaptiveTint(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traitCollection) {
        return traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:1.0 alpha:0.08]
            : [UIColor colorWithWhite:0.0 alpha:0.05];
    }];
}

static UICornerConfiguration *LGConfigurationForRadius(CGFloat radius, CACornerMask mask) API_AVAILABLE(ios(26.0));
static UICornerConfiguration *LGConfigurationForRadius(CGFloat radius, CACornerMask mask) {
    UICornerRadius *rounded = [UICornerRadius fixedRadius:MAX(0.0, radius)];
    UICornerRadius *square = [UICornerRadius fixedRadius:0.0];
    return [UICornerConfiguration configurationWithTopLeftRadius:(mask & kCALayerMinXMinYCorner ? rounded : square)
                                                topRightRadius:(mask & kCALayerMaxXMinYCorner ? rounded : square)
                                              bottomLeftRadius:(mask & kCALayerMinXMaxYCorner ? rounded : square)
                                             bottomRightRadius:(mask & kCALayerMaxXMaxYCorner ? rounded : square)];
}

@interface AmethystLiquidGlassCenter : NSObject
+ (instancetype)shared;
@property (nonatomic, assign) BOOL refreshPending;
@end

@implementation AmethystLiquidGlassCenter

+ (instancetype)shared {
    static AmethystLiquidGlassCenter *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(surfaceConfigurationChanged:) name:LiquidGlassDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance selector:@selector(surfaceConfigurationChanged:) name:ThemeDidChangeNotification object:nil];
    });
    return instance;
}

- (void)surfaceConfigurationChanged:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self surfaceConfigurationChanged:notification];
        });
        return;
    }
    /* Theme broadcasts arrive in bursts (launch, settings pages, trait
     * changes, style imports). One full view-tree walk per burst is enough:
     * coalesce the posts and refresh once, 0.3s after the last one. */
    if (self.refreshPending) {
        return;
    }
    self.refreshPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        weakSelf.refreshPending = NO;
        [UIView lg_refreshAllInWindows];
    });
}

@end

@interface UIView (AmethystLiquidGlassPrivate)
- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor
                         cornerRadius:(CGFloat)radius
                        maskedCorners:(CACornerMask)maskedCorners
                     requiresUIToggle:(BOOL)requiresUIToggle;
@end

static void LGEnsureCenter(void) {
    (void)[AmethystLiquidGlassCenter shared];
}

@implementation UIView (LiquidGlass)

+ (BOOL)lg_isNativeGlassAvailable {
    if (@available(iOS 26.0, *)) {
        return NSClassFromString(@"UIGlassEffect") != nil;
    }
    return NO;
}

+ (BOOL)lg_isAvailable {
    if ([self lg_isNativeGlassAvailable]) return YES;
    return NSClassFromString(@"LGKLiquidGlassView") != nil;
}

+ (BOOL)lg_isEnabled {
    if (![self lg_isAvailable]) return NO;
    LGEnsureCenter();
    return getPrefBool(@"general.liquid_glass");
}

+ (BOOL)lg_isFallbackGlassActive {
    return [self lg_isEnabled] && ![self lg_isNativeGlassAvailable];
}

+ (BOOL)lg_usesCPURenderer {
    Class glassClass = NSClassFromString(@"LGKLiquidGlassView");
    SEL selector = NSSelectorFromString(@"usesCPURenderer");
    if (!glassClass || ![glassClass respondsToSelector:selector]) return NO;
    BOOL (*fn)(id, SEL) = (BOOL (*)(id, SEL))[glassClass methodForSelector:selector];
    return fn ? fn(glassClass, selector) : NO;
}

+ (void)lg_setUsesCPURenderer:(BOOL)useCPU {
    Class glassClass = NSClassFromString(@"LGKLiquidGlassView");
    SEL selector = NSSelectorFromString(@"setUsesCPURenderer:");
    if (!glassClass || ![glassClass respondsToSelector:selector]) return;
    void (*fn)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))[glassClass methodForSelector:selector];
    if (fn) fn(glassClass, selector, useCPU);
}

+ (UIVisualEffect *)lg_makeEffectWithTint:(UIColor *)tintColor {
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        effect.interactive = NO;
        effect.tintColor = tintColor ?: LGAdaptiveTint();
        return effect;
    }
    return nil;
}

+ (void)lg_configureGlassEffectView:(UIVisualEffectView *)effectView
                       cornerRadius:(CGFloat)radius
                      maskedCorners:(CACornerMask)maskedCorners {
    effectView.layer.cornerRadius = MAX(0.0, radius);
    effectView.layer.maskedCorners = maskedCorners;
    if (@available(iOS 26.0, *)) {
        effectView.cornerConfiguration = LGConfigurationForRadius(radius, maskedCorners);
    }
}

- (UIView *)lg_addGlassEffect {
    return [self lg_addGlassEffectWithTint:nil cornerRadius:14.0];
}

- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius {
    return [self lg_addGlassEffectWithTint:tintColor cornerRadius:radius maskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
}

- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners {
    return [self lg_addGlassEffectWithTint:tintColor cornerRadius:radius maskedCorners:maskedCorners requiresUIToggle:YES];
}

- (UIView *)lg_addControlGlassEffectWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners {
    return [self lg_addGlassEffectWithTint:tintColor cornerRadius:radius maskedCorners:maskedCorners requiresUIToggle:NO];
}

- (UIView *)lg_addGlassEffectWithTint:(UIColor *)tintColor
                         cornerRadius:(CGFloat)radius
                        maskedCorners:(CACornerMask)maskedCorners
                      requiresUIToggle:(BOOL)requiresUIToggle {
    if (![UIView lg_isAvailable]) return nil;
    LGEnsureCenter();
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    if (!config) {
        config = [[AmethystLiquidGlassConfig alloc] init];
        config.baseColor = self.backgroundColor;
        config.baseColorCaptured = YES;
        objc_setAssociatedObject(self, kLiquidGlassConfigKey, config, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    config.requiresUIToggle = requiresUIToggle;
    config.tintColor = tintColor;
    config.cornerRadius = MAX(0.0, radius);
    config.maskedCorners = maskedCorners;
    [self lg_refreshLiquidGlass];
    return config.effectView;
}

- (void)lg_enableLiquidGlassWithTint:(UIColor *)tintColor cornerRadius:(CGFloat)radius maskedCorners:(CACornerMask)maskedCorners {
    [self lg_addGlassEffectWithTint:tintColor cornerRadius:radius maskedCorners:maskedCorners];
}

- (void)lg_refreshLiquidGlass {
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    if (!config) return;

    if (config.requiresUIToggle && ![UIView lg_isEnabled]) {
        [self lg_removeGlassEffect];
        return;
    }

    BOOL nativeGlass = NO;
    if (@available(iOS 26.0, *)) {
        nativeGlass = NSClassFromString(@"UIGlassEffect") != nil;
    }
    BOOL needsNewView = !config.effectView || config.effectView.superview != self;
    if (!needsNewView) {
        BOOL isNativeView = [config.effectView isKindOfClass:[UIVisualEffectView class]];
        needsNewView = (isNativeView != nativeGlass);
    }
    if (needsNewView) {
        [config.effectView removeFromSuperview];
        UIView *effectView;
        if (nativeGlass) {
            effectView = [[UIVisualEffectView alloc] initWithEffect:nil];
        } else {
            LGKLiquidGlassView *glassView = [[LGKLiquidGlassView alloc] initWithTintColor:config.tintColor
                                                                              cornerRadius:config.cornerRadius
                                                                             maskedCorners:(NSUInteger)config.maskedCorners];
            // A launcher can show several glass surfaces at once (sidebar,
            // top bar, quick panel, sheets). 24 FPS keeps them responsive
            // without saturating the GPU with capture + shader work.
            glassView.preferredFramesPerSecond = 24;
            effectView = glassView;
        }
        effectView.translatesAutoresizingMaskIntoConstraints = NO;
        effectView.userInteractionEnabled = NO;
        effectView.clipsToBounds = YES;
        effectView.isAccessibilityElement = NO;
        effectView.accessibilityElementsHidden = YES;
        effectView.accessibilityIdentifier = kLiquidGlassTag;
        [self insertSubview:effectView atIndex:0];

        NSLayoutYAxisAnchor *topAnchor;
        NSLayoutYAxisAnchor *bottomAnchor;
        NSLayoutXAxisAnchor *leadingAnchor;
        NSLayoutXAxisAnchor *trailingAnchor;
        if ([self isKindOfClass:[UIScrollView class]]) {
            UIScrollView *scrollView = (UIScrollView *)self;
            topAnchor = scrollView.frameLayoutGuide.topAnchor;
            bottomAnchor = scrollView.frameLayoutGuide.bottomAnchor;
            leadingAnchor = scrollView.frameLayoutGuide.leadingAnchor;
            trailingAnchor = scrollView.frameLayoutGuide.trailingAnchor;
        } else {
            topAnchor = self.topAnchor;
            bottomAnchor = self.bottomAnchor;
            leadingAnchor = self.leadingAnchor;
            trailingAnchor = self.trailingAnchor;
        }

        [NSLayoutConstraint activateConstraints:@[
            [effectView.topAnchor constraintEqualToAnchor:topAnchor],
            [effectView.bottomAnchor constraintEqualToAnchor:bottomAnchor],
            [effectView.leadingAnchor constraintEqualToAnchor:leadingAnchor],
            [effectView.trailingAnchor constraintEqualToAnchor:trailingAnchor],
        ]];
        config.effectView = effectView;
    }

    if (nativeGlass) {
        UIVisualEffectView *effectView = (UIVisualEffectView *)config.effectView;
        effectView.effect = [UIView lg_makeEffectWithTint:config.tintColor];
        if (@available(iOS 26.0, *)) {
            [UIView lg_configureGlassEffectView:effectView cornerRadius:config.cornerRadius maskedCorners:config.maskedCorners];
        }
    } else {
        LGKLiquidGlassView *glassView = (LGKLiquidGlassView *)config.effectView;
        [glassView updateWithTintColor:config.tintColor cornerRadius:config.cornerRadius maskedCorners:(NSUInteger)config.maskedCorners];
    }
    self.backgroundColor = [UIColor clearColor];
}

- (void)lg_setLiquidGlassBaseColor:(UIColor *)color {
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    if (!config) return;
    config.baseColor = color;
    config.baseColorCaptured = YES;
    if (![self lg_hasGlassEffect]) {
        self.backgroundColor = color;
    }
}

- (void)lg_removeGlassEffect {
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    if (!config) return;
    [config.effectView removeFromSuperview];
    config.effectView = nil;
    if (config.baseColorCaptured) {
        self.backgroundColor = config.baseColor;
    }
}

- (void)lg_discardLiquidGlass {
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    if (!config) return;
    [config.effectView removeFromSuperview];
    config.effectView = nil;
    if (config.baseColorCaptured) {
        self.backgroundColor = config.baseColor;
    }
    objc_setAssociatedObject(self, kLiquidGlassConfigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (BOOL)lg_hasGlassEffect {
    AmethystLiquidGlassConfig *config = objc_getAssociatedObject(self, kLiquidGlassConfigKey);
    return config.effectView != nil && config.effectView.superview == self;
}

+ (void)lg_refreshAllInWindows {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self lg_refreshAllInWindows];
        });
        return;
    }
    /* sharedApplication is nil before UIKit has started (a broadcast can fire
     * during app bootstrap), and connectedScenes / windows can evaluate to
     * nil mid-launch — e.g. before a scene has connected. The iOS 26/27 SDK
     * resolves countByEnumeratingWithState: into a class-resolved direct
     * dispatch that dereferences the receiver instead of silently skipping
     * it, so fast-enumerating any nil expression crashed right at startup
     * with SIGSEGV 0x10 the first time a theme broadcast ran. Guard every
     * enumerated expression against nil here; an object-return method called
     * on nil stays safe through objc_msgSend (it returns nil), which the
     * `?: @[]` paths below rely on. */
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) {
        return;
    }
    NSSet<UIScene *> *connectedScenes = app.connectedScenes ?: NSSet.set;
    NSArray<UIWindow *> *appWindows = app.windows ?: NSArray.array;

    /* Collect configured views first, then refresh the snapshot. Each refresh
     * inserts/removes an effect subview, so walking the live tree while
     * mutating it is exactly the kind of re-entrancy this walk must avoid;
     * the strong references held by the snapshot also keep every target alive
     * for the whole pass. */
    NSMutableArray<UIView *> *targets = [NSMutableArray array];
    __block __weak void (^weakCollect)(UIView *);
    void (^collect)(UIView *);
    weakCollect = collect = ^(UIView *view) {
        if (!view) {
            return;
        }
        if (objc_getAssociatedObject(view, kLiquidGlassConfigKey)) {
            [targets addObject:view];
        }
        NSArray<UIView *> *children = [view.subviews copy] ?: @[];
        for (UIView *subview in children) {
            weakCollect(subview);
        }
    };
    for (UIScene *scene in connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        NSArray<UIWindow *> *sceneWindows = ((UIWindowScene *)scene).windows ?: NSArray.array;
        for (UIWindow *window in sceneWindows) {
            collect(window);
        }
    }
    for (UIWindow *window in appWindows) {
        collect(window);
    }
    collect = nil;
    weakCollect = nil;

    for (UIView *target in targets) {
        [target lg_refreshLiquidGlass];
    }
}

@end

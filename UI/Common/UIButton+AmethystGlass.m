#import "UIButton+AmethystGlass.h"
#import "UIView+LiquidGlass.h"
#import "ThemeManager.h"
#import "LauncherPreferences.h"
#import <LiquidGlassKit/LiquidGlassKit-Swift.h>
#import <objc/runtime.h>

NSString * const AmethystButtonGlassDidChangeNotification = @"AmethystButtonGlassDidChangeNotification";

static const void * const kAmethystButtonAppliedKey = &kAmethystButtonAppliedKey;
static const void * const kAmethystButtonDesiredBackgroundKey = &kAmethystButtonDesiredBackgroundKey;
static const void * const kAmethystButtonRadiusKey = &kAmethystButtonRadiusKey;
static const void * const kAmethystButtonOpacityKey = &kAmethystButtonOpacityKey;
static const void * const kAmethystButtonTintKey = &kAmethystButtonTintKey;
static const void * const kAmethystButtonLastRadiusKey = &kAmethystButtonLastRadiusKey;
static const void * const kAmethystButtonLastTintKey = &kAmethystButtonLastTintKey;
static const void * const kAmethystButtonOriginalRadiusKey = &kAmethystButtonOriginalRadiusKey;
static const void * const kAmethystButtonDisabledKey = &kAmethystButtonDisabledKey;

static IMP gAmethystOriginalSetBackgroundColorIMP;

static BOOL AmethystSwizzleInstanceMethod(Class cls, SEL originalSelector, SEL swizzledSelector) {
    Method original = class_getInstanceMethod(cls, originalSelector);
    Method swizzled = class_getInstanceMethod(cls, swizzledSelector);
    if (!original || !swizzled) return NO;
    BOOL added = class_addMethod(cls, originalSelector,
                                 method_getImplementation(swizzled),
                                 method_getTypeEncoding(swizzled));
    if (added) {
        class_replaceMethod(cls, swizzledSelector,
                            method_getImplementation(original),
                            method_getTypeEncoding(original));
    } else {
        method_exchangeImplementations(original, swizzled);
    }
    return YES;
}

static void AmethystUpdateButtonGlass(UIButton *button);
static void AmethystScheduleButtonGlassRefresh(void);

static BOOL AmethystColorIsClear(UIColor * _Nullable color) {
    if (!color) return YES;
    return CGColorGetAlpha(color.CGColor) <= 0.01;
}

static BOOL AmethystColorsEqual(UIColor * _Nullable first, UIColor * _Nullable second) {
    if (first == second) return YES;
    if (!first || !second) return NO;
    if ([first isEqual:second]) return YES;
    return CGColorEqualToColor(first.CGColor, second.CGColor);
}

static UIColor * _Nullable AmethystDesiredButtonBackground(UIButton *button) {
    id stored = objc_getAssociatedObject(button, kAmethystButtonDesiredBackgroundKey);
    if ([stored isKindOfClass:UIColor.class]) return stored;
    return button.backgroundColor;
}

static void AmethystSetButtonBackgroundRaw(UIButton *button, UIColor * _Nullable color) {
    if (!gAmethystOriginalSetBackgroundColorIMP) return;
    ((void (*)(id, SEL, UIColor * _Nullable))gAmethystOriginalSetBackgroundColorIMP)(button, @selector(setBackgroundColor:), color);
}

static BOOL AmethystButtonHasGlassAncestor(UIButton *button) {
    for (UIView *view = button.superview; view; view = view.superview) {
        if ([view lg_hasGlassEffect]) return YES;
    }
    return NO;
}

static BOOL AmethystButtonGlassEnabled(void) {
    if (![UIView lg_isAvailable]) return NO;
    return getPrefBool(@"general.liquid_glass_buttons");
}

static BOOL AmethystButtonIsEligible(UIButton *button, BOOL alreadyApplied) {
    if (!AmethystButtonGlassEnabled()) return NO;
    if ([objc_getAssociatedObject(button, kAmethystButtonDisabledKey) boolValue]) return NO;
    if (!button.window) return NO;
    CGSize size = button.bounds.size;
    if (size.width < 20.0 || size.height < 20.0) return NO;

    if (button.buttonType != UIButtonTypeSystem && button.buttonType != UIButtonTypeCustom) return NO;
    NSString *className = NSStringFromClass(button.class);
    if ([className hasPrefix:@"_"]) return NO;

    for (UIView *ancestor = button.superview; ancestor; ancestor = ancestor.superview) {
        NSString *ancestorClass = NSStringFromClass(ancestor.class);
        if ([ancestor isKindOfClass:UITabBar.class] ||
            [ancestor isKindOfClass:UIToolbar.class] ||
            [ancestor isKindOfClass:UINavigationBar.class] ||
            [ancestor isKindOfClass:UISearchBar.class] ||
            [ancestor isKindOfClass:UISegmentedControl.class] ||
            [ancestor isKindOfClass:UISlider.class] ||
            [ancestor isKindOfClass:UISwitch.class] ||
            [ancestorClass containsString:@"Alert"] ||
            [ancestorClass containsString:@"Keyboard"] ||
            [ancestorClass containsString:@"Input"]) {
            return NO;
        }
    }

    if (!alreadyApplied && [button lg_hasGlassEffect]) return NO;
    if (!alreadyApplied && AmethystButtonHasGlassAncestor(button) &&
        AmethystColorIsClear(AmethystDesiredButtonBackground(button))) {
        return NO;
    }
    return YES;
}

static void AmethystRemoveButtonGlass(UIButton *button) {
    UIColor *desired = objc_getAssociatedObject(button, kAmethystButtonDesiredBackgroundKey);
    id originalRadius = objc_getAssociatedObject(button, kAmethystButtonOriginalRadiusKey);
    objc_setAssociatedObject(button, kAmethystButtonAppliedKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kAmethystButtonLastRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kAmethystButtonLastTintKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [button lg_discardLiquidGlass];
    objc_setAssociatedObject(button, kAmethystButtonDesiredBackgroundKey, desired, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    AmethystSetButtonBackgroundRaw(button, desired);
    if (originalRadius) {
        button.layer.cornerRadius = [originalRadius doubleValue];
        objc_setAssociatedObject(button, kAmethystButtonOriginalRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIColor * _Nullable AmethystResolvedButtonTint(UIButton *button, CGFloat opacity) {
    id custom = objc_getAssociatedObject(button, kAmethystButtonTintKey);
    UIColor *tint = [custom isKindOfClass:UIColor.class] ? custom : nil;
    if (!tint) {
        UIColor *desired = AmethystDesiredButtonBackground(button);
        if (!AmethystColorIsClear(desired)) {
            tint = [desired colorWithAlphaComponent:0.30];
        }
    }
    if (tint && opacity < 0.999) {
        CGFloat baseAlpha = CGColorGetAlpha(tint.CGColor);
        tint = [tint colorWithAlphaComponent:baseAlpha * MAX(0.0, opacity)];
    } else if (!tint && opacity < 0.999) {
        tint = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            CGFloat base = traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.08 : 0.05;
            return [UIColor colorWithWhite:(traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 1.0 : 0.0)
                                    alpha:base * MAX(0.0, opacity)];
        }];
    }
    return tint;
}

static void AmethystTuneGlassCadence(UIButton *button) {
    Class glassClass = NSClassFromString(@"LGKLiquidGlassView");
    if (!glassClass) return;
    for (UIView *subview in button.subviews) {
        if ([subview isKindOfClass:glassClass]) {
            ((LGKLiquidGlassView *)subview).preferredFramesPerSecond = 15;
        }
    }
}

static void AmethystUpdateButtonGlass(UIButton *button) {
    if (!button) return;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ AmethystUpdateButtonGlass(button); });
        return;
    }

    BOOL wasApplied = [objc_getAssociatedObject(button, kAmethystButtonAppliedKey) boolValue];
    if (!AmethystButtonIsEligible(button, wasApplied)) {
        if (wasApplied) AmethystRemoveButtonGlass(button);
        return;
    }

    UIColor *desired = AmethystDesiredButtonBackground(button);
    if (!objc_getAssociatedObject(button, kAmethystButtonDesiredBackgroundKey) && desired) {
        objc_setAssociatedObject(button, kAmethystButtonDesiredBackgroundKey, desired, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat explicitRadius = [button amethystGlassCornerRadius];
    if (explicitRadius < 0.0) {
        id originalRadius = objc_getAssociatedObject(button, kAmethystButtonOriginalRadiusKey);
        if (originalRadius) {
            button.layer.cornerRadius = [originalRadius doubleValue];
            objc_setAssociatedObject(button, kAmethystButtonOriginalRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    CGFloat radius = explicitRadius;
    if (radius < 0.0) {
        radius = button.layer.cornerRadius > 0.01 ? button.layer.cornerRadius : ThemeManager.shared.uiBorderCornerRadius;
    } else if (!objc_getAssociatedObject(button, kAmethystButtonOriginalRadiusKey)) {
        objc_setAssociatedObject(button, kAmethystButtonOriginalRadiusKey, @(button.layer.cornerRadius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGFloat maxRadius = MIN(button.bounds.size.width, button.bounds.size.height) / 2.0;
    radius = MIN(MAX(0.0, radius), MAX(0.0, maxRadius));
    if (explicitRadius >= 0.0) {
        button.layer.cornerRadius = radius;
    }

    id opacityValue = objc_getAssociatedObject(button, kAmethystButtonOpacityKey);
    CGFloat opacity = opacityValue ? MAX(0.0, MIN(1.0, [opacityValue doubleValue])) : 1.0;
    UIColor *tint = AmethystResolvedButtonTint(button, opacity);

    NSNumber *lastRadius = objc_getAssociatedObject(button, kAmethystButtonLastRadiusKey);
    id lastTint = objc_getAssociatedObject(button, kAmethystButtonLastTintKey);
    BOOL sameTint = AmethystColorsEqual(lastTint, tint);
    if (wasApplied && [button lg_hasGlassEffect] &&
        lastRadius && fabs(lastRadius.doubleValue - radius) < 0.01 && sameTint) {
        return;
    }

    objc_setAssociatedObject(button, kAmethystButtonAppliedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [button lg_addControlGlassEffectWithTint:tint
                                 cornerRadius:radius
                                maskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    objc_setAssociatedObject(button, kAmethystButtonLastRadiusKey, @(radius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kAmethystButtonLastTintKey, tint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    AmethystTuneGlassCadence(button);
}

static void AmethystWalkButtonsForGlass(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:UIButton.class]) {
        AmethystUpdateButtonGlass((UIButton *)view);
    }
    NSArray<UIView *> *subviews = [view.subviews copy];
    for (UIView *subview in subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"LGKLiquidGlassView")]) continue;
        AmethystWalkButtonsForGlass(subview);
    }
}

@interface AmethystButtonGlassCenter : NSObject
+ (instancetype)shared;
- (void)scheduleRefresh;
@end

@implementation AmethystButtonGlassCenter {
    BOOL _refreshPending;
}

+ (instancetype)shared {
    static AmethystButtonGlassCenter *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(themeChanged:)
                                                     name:AmethystButtonGlassDidChangeNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(themeChanged:)
                                                     name:ThemeDidChangeNotification
                                                   object:nil];
    });
    return instance;
}

- (void)themeChanged:(NSNotification *)notification {
    AmethystScheduleButtonGlassRefresh();
}

- (void)scheduleRefresh {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self scheduleRefresh]; });
        return;
    }
    if (_refreshPending) return;
    _refreshPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AmethystButtonGlassCenter *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_refreshPending = NO;
        [strongSelf refreshAll];
    });
}

- (void)refreshAll {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    NSSet<UIScene *> *scenes = app.connectedScenes ?: NSSet.set;
    for (UIScene *scene in scenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        NSArray<UIWindow *> *sceneWindows = ((UIWindowScene *)scene).windows ?: @[];
        [windows addObjectsFromArray:sceneWindows];
    }
    [windows addObjectsFromArray:app.windows ?: @[]];
    for (UIWindow *window in windows) {
        AmethystWalkButtonsForGlass(window);
    }
}

@end

static void AmethystScheduleButtonGlassRefresh(void) {
    [[AmethystButtonGlassCenter shared] scheduleRefresh];
}

@implementation UIButton (AmethystGlass)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod([UIButton class], @selector(setBackgroundColor:));
        gAmethystOriginalSetBackgroundColorIMP = method_getImplementation(original);
        IMP override = method_getImplementation(class_getInstanceMethod([self class], @selector(am_buttonSetBackgroundColor:)));
        if (original && override) {
            if (!class_addMethod([UIButton class], @selector(setBackgroundColor:), override, method_getTypeEncoding(original))) {
                class_replaceMethod([UIButton class], @selector(setBackgroundColor:), override, method_getTypeEncoding(original));
            }
        }

        AmethystSwizzleInstanceMethod([UIButton class], @selector(didMoveToWindow), @selector(am_buttonDidMoveToWindow));
        AmethystSwizzleInstanceMethod([UIButton class], @selector(layoutSubviews), @selector(am_buttonLayoutSubviews));

        (void)[AmethystButtonGlassCenter shared];
    });
}

- (CGFloat)amethystGlassCornerRadius {
    id value = objc_getAssociatedObject(self, kAmethystButtonRadiusKey);
    return value ? [value doubleValue] : -1.0;
}

- (void)setAmethystGlassCornerRadius:(CGFloat)amethystGlassCornerRadius {
    objc_setAssociatedObject(self, kAmethystButtonRadiusKey, @(amethystGlassCornerRadius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self amethyst_refreshGlassAppearance];
}

- (CGFloat)amethystGlassOpacity {
    id value = objc_getAssociatedObject(self, kAmethystButtonOpacityKey);
    return value ? MAX(0.0, MIN(1.0, [value doubleValue])) : 1.0;
}

- (void)setAmethystGlassOpacity:(CGFloat)amethystGlassOpacity {
    objc_setAssociatedObject(self, kAmethystButtonOpacityKey, @(MAX(0.0, MIN(1.0, amethystGlassOpacity))), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self amethyst_refreshGlassAppearance];
}

- (UIColor *)amethystGlassTintColor {
    id value = objc_getAssociatedObject(self, kAmethystButtonTintKey);
    return [value isKindOfClass:UIColor.class] ? value : nil;
}

- (void)setAmethystGlassTintColor:(UIColor *)amethystGlassTintColor {
    objc_setAssociatedObject(self, kAmethystButtonTintKey, amethystGlassTintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self amethyst_refreshGlassAppearance];
}

- (BOOL)amethystGlassDisabled {
    return [objc_getAssociatedObject(self, kAmethystButtonDisabledKey) boolValue];
}

- (void)setAmethystGlassDisabled:(BOOL)amethystGlassDisabled {
    objc_setAssociatedObject(self, kAmethystButtonDisabledKey, @(amethystGlassDisabled), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self amethyst_refreshGlassAppearance];
}

- (void)amethyst_refreshGlassAppearance {
    AmethystUpdateButtonGlass(self);
    [self setNeedsLayout];
}

- (void)am_buttonSetBackgroundColor:(UIColor *)color {
    BOOL applied = [objc_getAssociatedObject(self, kAmethystButtonAppliedKey) boolValue];
    if (applied) {
        if (!AmethystColorIsClear(color)) {
            id previous = objc_getAssociatedObject(self, kAmethystButtonDesiredBackgroundKey);
            BOOL changed = !(previous == color || [previous isEqual:color]);
            objc_setAssociatedObject(self, kAmethystButtonDesiredBackgroundKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (changed) AmethystScheduleButtonGlassRefresh();
        }
        color = [UIColor clearColor];
    } else {
        objc_setAssociatedObject(self, kAmethystButtonDesiredBackgroundKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    AmethystSetButtonBackgroundRaw(self, color);
}

- (void)am_buttonDidMoveToWindow {
    [self am_buttonDidMoveToWindow];
    AmethystUpdateButtonGlass(self);
}

- (void)am_buttonLayoutSubviews {
    [self am_buttonLayoutSubviews];
    AmethystUpdateButtonGlass(self);
}

@end

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "LauncherPreferences.h"
#import "UIKit+hook.h"
#import "utils.h"
#import "SurfaceViewController.h"
#import "ThemeManager.h"
#import "AmethystFloatingKeyboard.h"

__weak UIWindow *mainWindow, *externalWindow;

void swizzle(Class class, SEL originalAction, SEL swizzledAction) {
    method_exchangeImplementations(class_getInstanceMethod(class, originalAction), class_getInstanceMethod(class, swizzledAction));
}

void swizzleClass(Class class, SEL originalAction, SEL swizzledAction) {
    method_exchangeImplementations(class_getClassMethod(class, originalAction), class_getClassMethod(class, swizzledAction));
}

void swizzleUIImageMethod(SEL originalAction, SEL swizzledAction) {
    Class class = [UIImage class];
    Method originalMethod = class_getInstanceMethod(class, originalAction);
    Method swizzledMethod = class_getInstanceMethod(class, swizzledAction);
    
    if (originalMethod && swizzledMethod) {
        method_exchangeImplementations(originalMethod, swizzledMethod);
    } else {
        NSLog(@"[UIKit+hook] Warning: Could not swizzle UIImage methods (%@ and %@)", 
              NSStringFromSelector(originalAction), 
              NSStringFromSelector(swizzledAction));
    }
}

// iOS 26/27: CFStringGetFastestEncoding <-> -[NSString _fastestEncodingInCFStringEncoding]
// recurse until the UIKit eventfetch thread blows its stack (crash to SpringBoard).
// Return a constant encoding so the cycle cannot start.
static NSStringEncoding WitchNSStringFastestEncoding(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NSUTF8StringEncoding;
}

static void installFastestEncodingGuard(void) {
    if (@available(iOS 26.0, *)) {
        IMP imp = (IMP)WitchNSStringFastestEncoding;
        const char *types = "Q@:";
        Class nscf = NSClassFromString(@"__NSCFString");
        Class nsstring = [NSString class];
        class_replaceMethod(nsstring, @selector(fastestEncoding), imp, types);
        if (nscf) {
            class_replaceMethod(nscf, @selector(fastestEncoding), imp, types);
        }
        NSLog(@"[UIKit+hook] Installed NSString fastestEncoding guard");
    }
}

@interface AmethystFloatingKeyboard (AmethystHook)
- (void)systemResponderDidBecome:(UIResponder *)responder;
- (void)systemResponderDidResign:(UIResponder *)responder;
@end

static void amethyst_swizzleSafely(Class cls, SEL originalSelector, SEL swizzledSelector) {
    Method originalMethod = class_getInstanceMethod(cls, originalSelector);
    Method swizzledMethod = class_getInstanceMethod(cls, swizzledSelector);
    if (originalMethod == NULL || swizzledMethod == NULL) return;
    BOOL added = class_addMethod(cls, originalSelector, method_getImplementation(swizzledMethod), method_getTypeEncoding(swizzledMethod));
    if (added) {
        class_replaceMethod(cls, swizzledSelector, method_getImplementation(originalMethod), method_getTypeEncoding(originalMethod));
    } else {
        method_exchangeImplementations(originalMethod, swizzledMethod);
    }
}

@implementation UITextField (AmethystFloatingKeyboardHook)

- (BOOL)amethyst_becomeFirstResponder {
    AmethystFloatingKeyboard *controller = AmethystFloatingKeyboard.shared;
    if ([controller prepareResponder:self]) {
        if ([self amethyst_becomeFirstResponder]) {
            [controller presentForResponder:self];
            return YES;
        }
        [controller restoreResponder:self];
        return NO;
    }
    [AmethystFloatingKeyboard attachDoneAccessoryToResponder:self];
    BOOL result = [self amethyst_becomeFirstResponder];
    if (result) {
        [controller systemResponderDidBecome:self];
    }
    return result;
}

- (BOOL)amethyst_resignFirstResponder {
    AmethystFloatingKeyboard *controller = AmethystFloatingKeyboard.shared;
    BOOL wasPrepared = [controller isPreparedResponder:self];
    BOOL result = [self amethyst_resignFirstResponder];
    if (result) {
        if (wasPrepared) {
            [controller responderDidResign:self];
        } else {
            [controller systemResponderDidResign:self];
        }
    }
    return result;
}

@end

@implementation UITextView (AmethystFloatingKeyboardHook)

- (BOOL)amethyst_becomeFirstResponder {
    AmethystFloatingKeyboard *controller = AmethystFloatingKeyboard.shared;
    if ([controller prepareResponder:self]) {
        if ([self amethyst_becomeFirstResponder]) {
            [controller presentForResponder:self];
            return YES;
        }
        [controller restoreResponder:self];
        return NO;
    }
    [AmethystFloatingKeyboard attachDoneAccessoryToResponder:self];
    BOOL result = [self amethyst_becomeFirstResponder];
    if (result) {
        [controller systemResponderDidBecome:self];
    }
    return result;
}

- (BOOL)amethyst_resignFirstResponder {
    AmethystFloatingKeyboard *controller = AmethystFloatingKeyboard.shared;
    BOOL wasPrepared = [controller isPreparedResponder:self];
    BOOL result = [self amethyst_resignFirstResponder];
    if (result) {
        if (wasPrepared) {
            [controller responderDidResign:self];
        } else {
            [controller systemResponderDidResign:self];
        }
    }
    return result;
}

@end

static void installFloatingKeyboardHooks(void) {
    amethyst_swizzleSafely(UITextField.class, @selector(becomeFirstResponder), @selector(amethyst_becomeFirstResponder));
    amethyst_swizzleSafely(UITextField.class, @selector(resignFirstResponder), @selector(amethyst_resignFirstResponder));
    amethyst_swizzleSafely(UITextView.class, @selector(becomeFirstResponder), @selector(amethyst_becomeFirstResponder));
    amethyst_swizzleSafely(UITextView.class, @selector(resignFirstResponder), @selector(amethyst_resignFirstResponder));
}

void init_hookUIKitConstructor(void) {
    installFastestEncodingGuard();
    installFloatingKeyboardHooks();
    UIUserInterfaceIdiom idiom = getPrefBool(@"debug.debug_ipad_ui") ? UIUserInterfaceIdiomPad : UIUserInterfaceIdiomPhone;
    [UIDevice.currentDevice _setActiveUserInterfaceIdiom:idiom];
    [UIScreen.mainScreen _setUserInterfaceIdiom:idiom];
    
    swizzle(UIImageView.class, @selector(setImage:), @selector(hook_setImage:));
    if(UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        swizzle(UIPointerInteraction.class, @selector(_updateInteractionIsEnabled), @selector(hook__updateInteractionIsEnabled));
    }
    
    // Add this line to swizzle the _imageWithSize: method
    swizzleUIImageMethod(NSSelectorFromString(@"_imageWithSize:"), @selector(hook_imageWithSize:));

    // Re-apply the user's UI scale whenever anything is presented, so new
    // sheets/pages (including ones opened from inside an open sheet) zoom
    // immediately instead of waiting for the next theme broadcast.
    swizzle(UIViewController.class, @selector(presentViewController:animated:completion:), @selector(hook_presentViewController:animated:completion:));

    if (realUIIdiom == UIUserInterfaceIdiomTV) {
        if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            // If you are about to test iPadOS idiom on tvOS, there's no better way for this
            class_setSuperclass(NSClassFromString(@"UITableConstants_Pad"), NSClassFromString(@"UITableConstants_TV"));
#pragma clang diagnostic pop
        }
        swizzle(UINavigationController.class, @selector(toolbar), @selector(hook_toolbar));
        swizzle(UINavigationController.class, @selector(setToolbar:), @selector(hook_setToolbar:));
        swizzleClass(UISwitch.class, @selector(visualElementForTraitCollection:), @selector(hook_visualElementForTraitCollection:));
   }
}

@implementation UIBarButtonItem(addition)
- (UIView *)buttonGlassView {
    return self.view.superview.superview.superview.superview;
}
@end

// Keep the user's UI scale on every presentation. The scale pass is
// idempotent and only touches allowlisted windows (launcher shell + AppSheet
// hosts), so system presentations are unaffected.
@implementation UIViewController(hook)

- (void)hook_presentViewController:(UIViewController *)viewControllerToPresent
                          animated:(BOOL)flag
                        completion:(void (^)(void))completion {
    void (^wrapped)(void) = completion;
    if (completion) {
        wrapped = ^{
            if (completion) completion();
            dispatch_async(dispatch_get_main_queue(), ^{
                [ThemeManager.shared applyUIScaleToAllWindows];
            });
        };
    }
    [self hook_presentViewController:viewControllerToPresent animated:flag completion:wrapped];
    // The presented view exists with its final frame right after the call;
    // an async pass covers it when no completion was supplied.
    dispatch_async(dispatch_get_main_queue(), ^{
        [ThemeManager.shared applyUIScaleToAllWindows];
    });
}

@end

@implementation UIDevice(hook)

- (NSString *)completeOSVersion {
    return [NSString stringWithFormat:@"%@ %@ (%@)", self.systemName, self.systemVersion, self.buildVersion];
}

@end

// Patch: emulate scaleToFill for table views
@implementation UIImageView(hook)

- (BOOL)isSizeFixed {
    return [objc_getAssociatedObject(self, @selector(isSizeFixed)) boolValue];
}

- (void)setIsSizeFixed:(BOOL)fixed {
    objc_setAssociatedObject(self, @selector(isSizeFixed), @(fixed), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)hook_setImage:(UIImage *)image {
    if (self.isSizeFixed) {
        UIImage *resizedImage = [image _imageWithSize:self.frame.size];
        [self hook_setImage:resizedImage];
    } else {
        [self hook_setImage:image];
    }
}

@end

// Implementation of UIImage hook for proper sizing across iOS versions
@implementation UIImage(hook)

- (UIImage *)hook_imageWithSize:(CGSize)size {
    if (CGSizeEqualToSize(self.size, size)) {
        return self;
    }
    
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = self.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    
    UIImage *newImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        // Calculate proper proportions
        CGFloat widthRatio = size.width / self.size.width;
        CGFloat heightRatio = size.height / self.size.height;
        CGFloat ratio = MIN(widthRatio, heightRatio);
        
        CGFloat newWidth = self.size.width * ratio;
        CGFloat newHeight = self.size.height * ratio;
        
        // Center the image
        CGFloat x = (size.width - newWidth) / 2;
        CGFloat y = (size.height - newHeight) / 2;
        
        [self drawInRect:CGRectMake(x, y, newWidth, newHeight)];
    }];
    
    return [newImage imageWithRenderingMode:self.renderingMode];
}

@end

// Patch: unimplemented get/set UIToolbar functions on tvOS
@implementation UINavigationController(hook)

- (UIToolbar *)hook_toolbar {
    UIToolbar *toolbar = objc_getAssociatedObject(self, @selector(toolbar));
    if (toolbar == nil) {
        toolbar = [[UIToolbar alloc] initWithFrame:
            CGRectMake(self.view.bounds.origin.x, self.view.bounds.size.height - 100,
            self.view.bounds.size.width, 100)];
        toolbar.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleWidth;
        toolbar.backgroundColor = UIColor.systemBackgroundColor;
        objc_setAssociatedObject(self, @selector(toolbar), toolbar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self performSelector:@selector(_configureToolbar)];
    }
    return toolbar;
}

- (void)hook_setToolbar:(UIToolbar *)toolbar {
    objc_setAssociatedObject(self, @selector(toolbar), toolbar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end

// Patch: UISwitch crashes if platform == tvOS
@implementation UISwitch(hook)
+ (id)hook_visualElementForTraitCollection:(UITraitCollection *)collection {
    if (collection.userInterfaceIdiom == UIUserInterfaceIdiomTV) {
        UITraitCollection *override = [UITraitCollection traitCollectionWithUserInterfaceIdiom:UIUserInterfaceIdiomPad];
        UITraitCollection *new = [UITraitCollection traitCollectionWithTraitsFromCollections:@[collection, override]];
        return [self hook_visualElementForTraitCollection:new];
    }
    return [self hook_visualElementForTraitCollection:collection];
}
@end

@implementation UITraitCollection(hook)

- (UIUserInterfaceSizeClass)horizontalSizeClass {
    return UIUserInterfaceSizeClassRegular;
}

- (UIUserInterfaceSizeClass)verticalSizeClass {
    return UIUserInterfaceSizeClassRegular;
}

@end

@implementation UIWindow(hook)

+ (UIWindow *)mainWindow {
    return mainWindow;
}

+ (UIWindow *)externalWindow {
    return externalWindow;
}

- (UIViewController *)visibleViewController {
    UIViewController *current = self.rootViewController;
    while (current.presentedViewController) {
        if ([current.presentedViewController isKindOfClass:UIAlertController.class] || [current.presentedViewController isKindOfClass:NSClassFromString(@"UIInputWindowController")]) {
            break;
        }
        current = current.presentedViewController;
    }
    if ([current isKindOfClass:UINavigationController.class] && [current respondsToSelector:@selector(visibleViewController)]) {
        return [(UINavigationController *)current visibleViewController];
    } else {
        return current;
    }
}

@end

// This forces the navigation bar to keep its height (44dp) in landscape
@implementation UINavigationBar(forceFullHeightInLandscape)
- (BOOL)forceFullHeightInLandscape {
    return YES;
    //UIScreen.mainScreen.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
}
@end

@interface AmethystHiddenPointerInteractionDelegate : NSObject <UIPointerInteractionDelegate>
@end

@implementation AmethystHiddenPointerInteractionDelegate

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    return [UIPointerStyle hiddenPointerStyle];
}

@end

static char hiddenPointerInteractionKey;

void AmethystSetSystemPointerHidden(UIView *view, BOOL hidden) {
    if (@available(iOS 13.4, *)) {
        UIPointerInteraction *interaction = objc_getAssociatedObject(view, &hiddenPointerInteractionKey);
        if (!interaction) {
            static AmethystHiddenPointerInteractionDelegate *delegate;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                delegate = [[AmethystHiddenPointerInteractionDelegate alloc] init];
            });
            interaction = [[UIPointerInteraction alloc] initWithDelegate:delegate];
            [view addInteraction:interaction];
            objc_setAssociatedObject(view, &hiddenPointerInteractionKey, interaction, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (interaction.enabled != hidden) {
            interaction.enabled = hidden;
            [interaction invalidate];
        }
    }
}

// Patch: allow UIHoverGestureRecognizer on iPhone
// from TrollPad (https://github.com/khanhduytran0/TrollPad/commit/8eab1b20315e73ed7d5319ff0833564fe2819b30#diff-98dd369a9e94e4f3a4b45dc0288b6b5ec666b35eae93c9cde4375921cbb20e48)
@implementation UIPointerInteraction(hook)
- (void)hook__updateInteractionIsEnabled {
    UIView *view = self.view;
    
    // Determine if we're in menu state or in-game state
    // Game state: SurfaceViewController is visible (contains the Minecraft game view)
    // Menu state: Other UI views are visible (preferences, navigation, etc.)
    UIViewController* visibleVC = currentVC();
    BOOL enabled = NO;
    
    if ([visibleVC isKindOfClass:[SurfaceViewController class]]) {
        // In game state: keep pointer interaction for game controls
        enabled = view != nil;
    } else {
        // In menu state: disable pointer interaction for menu UI
        enabled = NO;
    }
    
    if([self respondsToSelector:@selector(drivers)]) {
        for(id<_UIPointerInteractionDriver> driver in self.drivers) {
            driver.view = enabled ? view : nil;
        }
    } else {
        self.driver.view = enabled ? view : nil;
    }
    
    // to keep it fast, ivar offset is cached for later direct access
    static ptrdiff_t ivarOff = 0;
    if(!ivarOff) {
        ivarOff = ivar_getOffset(class_getInstanceVariable(self.class, "_observingPresentationNotification"));
    }
    
    BOOL *observingPresentationNotification = (BOOL *)((uint64_t)(__bridge void *)self + ivarOff);
    if(!enabled && *observingPresentationNotification) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:UIPresentationControllerPresentationTransitionWillBeginNotification object:nil];
        *observingPresentationNotification = NO;
    }
}
@end

UIViewController* currentVC() {
    // Check if visible view controller is SurfaceViewController (game state)
    UIWindow *mainWindow = UIWindow.mainWindow;
    UIViewController *visibleVC = mainWindow.visibleViewController;
    
    if ([visibleVC isKindOfClass:[SurfaceViewController class]]) {
        // Game state - keep pointer interaction for game
        return visibleVC;
    }
    
    // Menu state - pointer interaction should be disabled
    return visibleVC;
}

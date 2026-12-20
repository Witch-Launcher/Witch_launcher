/*
 * TouchController iOS Keyboard Implementation
 * Shows/hides the iOS soft keyboard
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static UIViewController *AmethystKeyboardTopViewController(UIWindow *window) {
    UIViewController *vc = window.rootViewController;
    while (vc.presentedViewController != nil) {
        vc = vc.presentedViewController;
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *visible = ((UINavigationController *)vc).visibleViewController;
        if (visible != nil) {
            vc = visible;
        }
    }
    return vc;
}

static BOOL AmethystInvokeKeyboardSelector(UIViewController *vc, NSString *selectorName) {
    if (vc == nil) return NO;
    SEL selector = NSSelectorFromString(selectorName);
    if (![vc respondsToSelector:selector]) return NO;
    void (*fn)(id, SEL) = (void (*)(id, SEL))[vc methodForSelector:selector];
    if (fn == NULL) return NO;
    fn(vc, selector);
    return YES;
}

static UIWindow *AmethystKeyboardWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *candidate in windowScene.windows) {
            if (candidate.isKeyWindow) return candidate;
        }
        if (fallback == nil) {
            fallback = windowScene.windows.firstObject;
        }
    }
    return fallback;
}

static BOOL AmethystInvokeOnHierarchy(UIWindow *window, UIViewController *top, NSString *selectorName) {
    if (AmethystInvokeKeyboardSelector(top, selectorName)) return YES;
    UIViewController *vc = top.presentingViewController;
    while (vc != nil) {
        if (AmethystInvokeKeyboardSelector(vc, selectorName)) return YES;
        vc = vc.presentingViewController;
    }
    return AmethystInvokeKeyboardSelector(window.rootViewController, selectorName);
}

void touchcontroller_showKeyboard() {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = AmethystKeyboardWindow();
        if (window == nil) return;
        UIViewController *top = AmethystKeyboardTopViewController(window);
        if (AmethystInvokeOnHierarchy(window, top, @"showTextInput")) return;
        // Find the game view (SurfaceViewController's view) and make it first responder
        UIView* rootView = window.rootViewController.view;
        if ([rootView respondsToSelector:@selector(becomeFirstResponder)]) {
            [rootView becomeFirstResponder];
        }
    });
}

void touchcontroller_hideKeyboard() {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = AmethystKeyboardWindow();
        if (window == nil) return;
        UIViewController *top = AmethystKeyboardTopViewController(window);
        if (AmethystInvokeOnHierarchy(window, top, @"hideTextInput")) return;
        [window endEditing:YES];
    });
}

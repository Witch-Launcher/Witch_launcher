#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <string.h>

#import "AmethystRootViewController.h"
#import "MainCoordinator.h"
#import "ThemeManager.h"
#import "FontManager.h"
#import "LauncherPreferences.h"
#import "PLPreferences.h"
#import "PLProfiles.h"
#import "WitchIntroViewController.h"
#import "WitchLegalViewController.h"
#import "WitchLegalService.h"
#import "WitchLaunchGateViewController.h"
#import "RuntimeDownloadViewController.h"
#import "StorageManagerViewController.h"
#import "LauncherUpdateViewController.h"
#import "utils.h"
#import "ios_uikit_bridge.h"

static BOOL WitchMacEnvFlag(const char *name) {
    const char *value = getenv(name);
    return value != NULL && value[0] != '\0' && strcmp(value, "0") != 0;
}

static void WitchMacCompatNoopSetter(id self, SEL _cmd, id arg) {
    (void)self;
    (void)_cmd;
    (void)arg;
}

static IMP gWitchMacOriginalButtonLayoutSubviews;

static void WitchMacApplyButtonStyle(UIButton *button) {
    UIUserInterfaceStyle style = UIUserInterfaceStyleUnspecified;
    UIColor *background = button.backgroundColor;
    if (background) {
        UIColor *resolved = [background resolvedColorWithTraitCollection:button.traitCollection];
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([resolved getRed:&r green:&g blue:&b alpha:&a] && a >= 0.5) {
            CGFloat luminance = 0.299 * r + 0.587 * g + 0.114 * b;
            style = luminance > 0.55 ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        }
    }
    if (button.overrideUserInterfaceStyle != style) {
        button.overrideUserInterfaceStyle = style;
    }
}

static void WitchMacButtonLayoutSubviews(UIButton *self, SEL _cmd) {
    ((void (*)(id, SEL))gWitchMacOriginalButtonLayoutSubviews)(self, _cmd);
    WitchMacApplyButtonStyle(self);
}


static void WitchMacDumpView(UIView *view, NSInteger depth, NSInteger maxDepth) {
    if (!view || depth > maxDepth) return;
    BOOL isButton = [view isKindOfClass:UIButton.class];
    BOOL isLabel = [view isKindOfClass:UILabel.class];
    if (isButton || isLabel || depth <= 2) {
        NSMutableString *line = [NSMutableString string];
        for (NSInteger i = 0; i < depth; i++) [line appendString:@"  "];
        [line appendFormat:@"%@ f=%@ hidden=%d alpha=%.2f bg=%@", NSStringFromClass(view.class), NSStringFromCGRect(view.frame), view.hidden, view.alpha, view.backgroundColor];
        if (isButton) {
            UIButton *button = (UIButton *)view;
            [line appendFormat:@" title=%@ tcolor=%@ tint=%@ img=%@ enabled=%d", [button titleForState:UIControlStateNormal], [button titleColorForState:UIControlStateNormal], button.tintColor, button.currentImage, button.enabled];
            if (button.titleLabel) [line appendFormat:@" labelColor=%@ font=%@", button.titleLabel.textColor, button.titleLabel.font];
            for (UIView *bwSub in button.subviews) {
                NSLog(@"[ViewDump]       buttonSub %@ f=%@ hidden=%d bg=%@", NSStringFromClass(bwSub.class), NSStringFromCGRect(bwSub.frame), bwSub.hidden, bwSub.backgroundColor);
            }
        }
        if (isLabel) {
            UILabel *label = (UILabel *)view;
            [line appendFormat:@" text=%@ color=%@", label.text, label.textColor];
        }
        NSLog(@"[ViewDump] %@", line);
    }
    for (UIView *sub in view.subviews) WitchMacDumpView(sub, depth + 1, maxDepth);
}

static void WitchMacInstallCatalystCompat(void) {
    NSArray<NSString *> *sliderSelectors = @[
        @"setMinimumTrackTintColor:",
        @"setMaximumTrackTintColor:",
        @"setThumbTintColor:"
    ];
    for (NSString *name in sliderSelectors) {
        Method method = class_getInstanceMethod([UISlider class], NSSelectorFromString(name));
        if (method) method_setImplementation(method, (IMP)WitchMacCompatNoopSetter);
    }

    NSArray<NSString *> *switchSelectors = @[
        @"setOnTintColor:",
        @"setThumbTintColor:"
    ];
    for (NSString *name in switchSelectors) {
        Method method = class_getInstanceMethod([UISwitch class], NSSelectorFromString(name));
        if (method) method_setImplementation(method, (IMP)WitchMacCompatNoopSetter);
    }

    for (Class scrollClass in @[[UIScrollView class], [UITableView class]]) {
        Method method = class_getInstanceMethod(scrollClass, @selector(setRefreshControl:));
        if (method) method_setImplementation(method, (IMP)WitchMacCompatNoopSetter);
    }
    Method refreshDidMove = class_getInstanceMethod([UIRefreshControl class], @selector(didMoveToSuperview));
    if (refreshDidMove) method_setImplementation(refreshDidMove, (IMP)WitchMacCompatNoopSetter);

    Method buttonLayoutMethod = class_getInstanceMethod([UIButton class], @selector(layoutSubviews));
    if (buttonLayoutMethod) {
        gWitchMacOriginalButtonLayoutSubviews = method_getImplementation(buttonLayoutMethod);
        method_setImplementation(buttonLayoutMethod, (IMP)WitchMacButtonLayoutSubviews);
    }
}

static NSString *WitchMacHomeDirectory(void) {
    const char *override = getenv("WITCH_MAC_HOME");
    if (override && override[0] != '\0') {
        return [NSString stringWithUTF8String:override];
    }
    const char *existing = getenv("POJAV_HOME");
    if (existing && existing[0] != '\0') {
        return [NSString stringWithUTF8String:existing];
    }
    NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    return [support stringByAppendingPathComponent:@"Witch"];
}

static void WitchMacCreateDirectory(NSString *path) {
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

static void WitchMacConfigureDirectories(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = WitchMacHomeDirectory();
    WitchMacCreateDirectory(home);
    setenv("POJAV_HOME", home.fileSystemRepresentation, 1);
    setenv("BUNDLE_PATH", NSBundle.mainBundle.bundlePath.fileSystemRepresentation, 1);

    NSString *hidden = [home stringByAppendingPathComponent:@".amethyst"];
    setenv("POJAV_HIDDEN_HOME", hidden.fileSystemRepresentation, 1);

    WitchMacCreateDirectory([hidden stringByAppendingPathComponent:@"accounts"]);
    WitchMacCreateDirectory([home stringByAppendingPathComponent:@"java_runtimes"]);
    WitchMacCreateDirectory([home stringByAppendingPathComponent:@"instances"]);

    loadPreferences(NO);

    NSString *instanceName = getPrefObject(@"general.game_directory");
    if (![instanceName isKindOfClass:[NSString class]] || instanceName.length == 0) {
        instanceName = @"default";
        setPrefObject(@"general.game_directory", instanceName);
    }
    NSString *instancePath = [[home stringByAppendingPathComponent:@"instances"] stringByAppendingPathComponent:instanceName];
    WitchMacCreateDirectory(instancePath);

    NSString *linkParent = [home stringByAppendingPathComponent:@"Library/Application Support"];
    NSString *minecraftLink = [linkParent stringByAppendingPathComponent:@"minecraft"];
    WitchMacCreateDirectory(linkParent);
    NSString *currentTarget = [fm destinationOfSymbolicLinkAtPath:minecraftLink error:nil];
    if (![currentTarget isEqualToString:instancePath]) {
        [fm removeItemAtPath:minecraftLink error:nil];
        [fm createSymbolicLinkAtPath:minecraftLink withDestinationPath:instancePath error:nil];
    }

    [fm changeCurrentDirectoryPath:instancePath];
    setenv("POJAV_GAME_DIR", instancePath.fileSystemRepresentation, 1);
    [PLProfiles updateCurrent];
}

@interface WitchMacAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation WitchMacAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    [FontManager install];
    [WitchLegalService.shared prefetchIfNeeded];
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                                   options:(UISceneConnectionOptions *)options {
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                          sessionRole:connectingSceneSession.role];
}

@end

@interface WitchMacSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) AmethystRootViewController *rootVC;
@property (nonatomic, strong) MainCoordinator *coordinator;
@end

@implementation WitchMacSceneDelegate

- (void)presentRootViewController:(UIViewController *)rootVC animated:(BOOL)animated {
    if (!animated) {
        self.window.rootViewController = rootVC;
        [self.window makeKeyAndVisible];
        [ThemeManager.shared applyThemeToAllWindows];
        [ThemeManager.shared applyUIScaleToAllWindows];
        return;
    }
    [UIView transitionWithView:self.window
                      duration:0.35
                       options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{
        self.window.rootViewController = rootVC;
    } completion:^(BOOL finished) {
        [self.window makeKeyAndVisible];
        [ThemeManager.shared applyThemeToAllWindows];
    }];
}

- (void)schedulePreviewInitialActions {
    NSString *initial = @(getenv("WITCH_PREVIEW_INITIAL") ?: "main");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([initial isEqualToString:@"settings"]) {
            [self.coordinator showSettings];
        } else if ([initial isEqualToString:@"account"]) {
            [self.coordinator showAccount];
        } else if ([initial isEqualToString:@"downloads"]) {
            [self.coordinator showDownloadHub];
        } else if ([initial isEqualToString:@"files"]) {
            [self.coordinator showFileManager];
        } else if ([initial isEqualToString:@"mod"]) {
            [self.coordinator switchToTab:SidebarTabMod];
        } else if ([initial isEqualToString:@"addversion"]) {
            [self.coordinator showAddVersion];
        } else if ([initial isEqualToString:@"backup"]) {
            [self.coordinator showBackupHistory];
        } else if ([initial isEqualToString:@"downloadtasks"]) {
            [self.coordinator showDownloadTasks];
        } else if ([initial isEqualToString:@"launch"]) {
            UIKit_launchMinecraftSurfaceVC(self.window, @{});
        } else if ([initial isEqualToString:@"runtime"] || [initial isEqualToString:@"storage"] || [initial isEqualToString:@"update"]) {
            UIViewController *vc = nil;
            if ([initial isEqualToString:@"runtime"]) vc = [[RuntimeDownloadViewController alloc] init];
            else if ([initial isEqualToString:@"storage"]) vc = [[StorageManagerViewController alloc] init];
            else vc = [[LauncherUpdateViewController alloc] init];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            nav.modalPresentationStyle = UIModalPresentationFormSheet;
            [self.rootVC presentViewController:nav animated:YES completion:nil];
        }
    });
}

- (void)schedulePreviewCapture {
    NSString *screenshot = @(getenv("WITCH_PREVIEW_SCREENSHOT") ?: "");
    if (screenshot.length == 0) return;
    double delay = getenv("WITCH_PREVIEW_DELAY") ? atof(getenv("WITCH_PREVIEW_DELAY")) : 3.2;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
        format.scale = 2.0;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.window.bounds format:format];
        UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [self.window drawViewHierarchyInRect:self.window.bounds afterScreenUpdates:YES];
        }];
        NSData *png = UIImagePNGRepresentation(image);
        NSError *error = nil;
        [png writeToFile:screenshot options:NSDataWritingAtomic error:&error];
        NSLog(@"[MacCore] screenshot %@ (%@)", screenshot, error ?: @"ok");
        NSArray<UIWindow *> *allWindows = UIApplication.sharedApplication.windows;
        NSLog(@"[MacCore] windows count=%lu", (unsigned long)allWindows.count);
        NSUInteger winIndex = 0;
        for (UIWindow *win in allWindows) {
            if (CGRectIsEmpty(win.bounds) || win.isHidden) {
                winIndex++;
                continue;
            }
            UIGraphicsImageRenderer *winRenderer = [[UIGraphicsImageRenderer alloc] initWithBounds:win.bounds format:format];
            UIImage *winImage = [winRenderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [win drawViewHierarchyInRect:win.bounds afterScreenUpdates:YES];
            }];
            NSString *path = [screenshot stringByDeletingPathExtension];
            path = [path stringByAppendingFormat:@"-win%lu.%@", (unsigned long)winIndex, screenshot.pathExtension.length ? screenshot.pathExtension : @"png"];
            [UIImagePNGRepresentation(winImage) writeToFile:path options:NSDataWritingAtomic error:nil];
            NSLog(@"[MacCore] window[%lu] %@ frame=%@ hidden=%d -> %@", (unsigned long)winIndex, NSStringFromClass(win.class), NSStringFromCGRect(win.frame), win.isHidden, path);
            if (getenv("WITCH_MAC_DUMP_VIEWS") != NULL) {
                WitchMacDumpView(win, 0, 30);
            }
            winIndex++;
        }
        if (getenv("WITCH_PREVIEW_EXIT") != NULL) {
            exit(0);
        }
    });
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.frame = windowScene.coordinateSpace.bounds;
    self.window.backgroundColor = UIColor.systemBackgroundColor;

    self.rootVC = [[AmethystRootViewController alloc] init];
    self.coordinator = [[MainCoordinator alloc] initWithRootVC:self.rootVC];
    self.rootVC.coordinator = self.coordinator;

    BOOL gatesDisabled = WitchMacEnvFlag("WITCH_MAC_SKIP_GATES");
    BOOL showIntro = !gatesDisabled && [WitchIntroViewController shouldShowIntro];
    BOOL needsLegal = !gatesDisabled && [WitchLegalViewController shouldPresent];
    if (showIntro || needsLegal) {
        WitchLaunchGateViewController *gateVC = [[WitchLaunchGateViewController alloc] initWithContentViewController:self.rootVC];
        gateVC.showIntro = showIntro;
        __weak typeof(self) weakSelf = self;
        gateVC.onFinished = ^{
            WitchMacSceneDelegate *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf presentRootViewController:strongSelf.rootVC animated:YES];
            [strongSelf schedulePreviewInitialActions];
        };
        self.window.rootViewController = gateVC;
        [self.window makeKeyAndVisible];
        [ThemeManager.shared applyThemeToAllWindows];
        [self schedulePreviewCapture];
        return;
    }

    [self presentRootViewController:self.rootVC animated:NO];
    [self schedulePreviewInitialActions];
    [self schedulePreviewCapture];
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    (void)scene;
}

- (void)sceneWillResignActive:(UIScene *)scene {
    (void)scene;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        WitchMacConfigureDirectories();
        WitchMacInstallCatalystCompat();
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([WitchMacAppDelegate class]));
    }
}

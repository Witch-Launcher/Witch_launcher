#import "authenticator/BaseAuthenticator.h"
#import "AppDelegate.h"
#import "SceneDelegate.h"
#import "LauncherPreferences.h"
#import "PLLogOutputView.h"
#import "SurfaceViewController.h"
#import "AmethystRootViewController.h"
#import "MainCoordinator.h"
#import "ThemeManager.h"
#import "VersionDirectoryManager.h"
#import "PLProfiles.h"
#import "WitchPluginRuntime.h"
#import "WitchRootHost.h"
#import "WitchIntroViewController.h"
#import "WitchLegalViewController.h"
#import "MemSampler.h"

#include <objc/runtime.h>
#include "ios_uikit_bridge.h"
#import "AppSheet.h"
#include "utils.h"
#import "AppErrorDialog.h"

static UIViewController<WitchRootHost> *WitchRootHostForLaunch(void);

void internal_showDialog(NSString* title, NSString* message) {
    NSLog(@"[UI] Dialog shown: %@: %@", title, message);

    // Route every legacy showDialog() through the global AppErrorDialog so all
    // launcher errors share one frosted card + kind icon (tintable SF Symbol,
    // no sticker/emoji) + haptic. Localize here so every caller gets the
    // launcher language for free; dynamic messages pass through untouched.
    NSString *lt = title ? localize(title, nil) : nil;
    NSString *lm = message ? localize(message, nil) : nil;
    // AppErrorDialog localizes again (idempotent) and picks its own window.
    [AppErrorDialog presentLegacyTitle:lt message:lm];
}

void showDialog(NSString* title, NSString* message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        internal_showDialog(title, message);
    });
}

JNIEXPORT void JNICALL Java_net_kdt_pojavlaunch_uikit_UIKit_showError(JNIEnv* env, jclass clazz, jstring title, jstring message, jboolean exitIfOk) {
    const char *title_c = (*env)->GetStringUTFChars(env, title, 0);
    const char *message_c = (*env)->GetStringUTFChars(env, message, 0);
    NSString *title_o = @(title_c);
    NSString *message_o = @(message_c);
    (*env)->ReleaseStringUTFChars(env, title, title_c);
    (*env)->ReleaseStringUTFChars(env, message, message_c);

    if (SurfaceViewController.isRunning) {
        NSLog(@"%@\n%@", title_o, message_o);
        [PLLogOutputView handleExitCode:1];
        return;
    }

dispatch_async(dispatch_get_main_queue(), ^{

    // Launcher-styled sheet (Copy / OK) instead of a raw system alert.
    [AppSheet showOptionsWithTitle:title_o message:message_o options:@[
        @{@"title": localize(@"Copy", nil), @"icon": @"doc.on.doc"},
        @{@"title": localize(@"OK", nil), @"icon": @"checkmark"},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0) {
            UIPasteboard.generalPasteboard.string = message_o;
        }
        if (exitIfOk == JNI_TRUE) {
            exit(-1);
        }
    }];
});
}

jstring UIKit_accessClipboard(JNIEnv* env, jint action, jbyteArray copySrc) {
    if (action == CLIPBOARD_PASTE) {
        // paste request
        if (UIPasteboard.generalPasteboard.hasStrings) {
            return (*env)->NewStringUTF(env, [UIPasteboard.generalPasteboard.string UTF8String]);
        } else {
            return (*env)->NewStringUTF(env, "");
        }
    } else if (action == CLIPBOARD_COPY) {
        // copy request
        const char* copySrcC = (*env)->GetByteArrayElements(env, copySrc, 0);
        if (copySrcC) {
            UIPasteboard.generalPasteboard.string = @(copySrcC);
            (*env)->ReleaseByteArrayElements(env, copySrc, copySrcC, 0);
        }
        return NULL;
    } else {
        // unknown request
        NSLog(@"Warning: unknown clipboard action: %x", action);
        return NULL;
    }
}

void UIKit_launchMinecraftSurfaceVC(UIWindow* window, NSDictionary* metadata) {
    // Leave this pref, might be useful later for launching with Quick Actions/Shortcuts/URL Scheme
    //setPreference(@"internal_launch_on_boot", getPreference(@"restart_before_launch"));
    setPrefObject(@"internal.selected_account", BaseAuthenticator.current.authData[@"username"]);
    dispatch_async(dispatch_get_main_queue(), ^{
        tmpRootVC = window.rootViewController;
        [UIView animateWithDuration:0.2 animations:^{
            window.alpha = 0;
        } completion:^(BOOL b){
            [window resignKeyWindow];
            window.alpha = 1;
            window.rootViewController = [[SurfaceViewController alloc] initWithMetadata:metadata];
            [window makeKeyAndVisible];
            // The launcher UI may be zoomed; the game surface must stay 1:1.
            [ThemeManager.shared applyUIScaleToAllWindows];
        }];
    });
}

void UIKit_launchJarFile(UIWindow* window, NSString* jarPath) {
    UIKit_launchJarFileWithArgs(window, jarPath, nil, 8);
}

void UIKit_launchJarFileWithArgs(UIWindow* window, NSString* jarPath, NSArray<NSString *> *args, int minJavaVersion) {
    setPrefObject(@"internal.selected_account", BaseAuthenticator.current.authData[@"username"]);

    // Set up game directory so the jar runs in the profile's Minecraft environment
    NSString *versionId = VersionDirectoryManager.shared.currentVersion;
    if (versionId.length == 0) {
        versionId = PLProfiles.current.selectedProfile[@"lastVersionId"];
    }
    if (versionId.length > 0) {
        [VersionDirectoryManager.shared prepareGameDirectoryForVersion:versionId];
        NSMutableDictionary *profile = PLProfiles.current.selectedProfile;
        if (profile && [profile isKindOfClass:NSMutableDictionary.class]) {
            profile[@"gameDir"] = [NSString stringWithFormat:@"versions/%@", versionId];
            [PLProfiles.current save];
        } else if (profile) {
            NSMutableDictionary *mutableProfile = profile.mutableCopy;
            mutableProfile[@"gameDir"] = [NSString stringWithFormat:@"versions/%@", versionId];
            PLProfiles.current.profiles[PLProfiles.current.selectedProfileName] = mutableProfile;
            [PLProfiles.current save];
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        tmpRootVC = window.rootViewController;
        [UIView animateWithDuration:0.2 animations:^{
            window.alpha = 0;
        } completion:^(BOOL b){
            [window resignKeyWindow];
            window.alpha = 1;
            window.rootViewController = [[SurfaceViewController alloc] initWithJarPath:jarPath args:args minJavaVersion:minJavaVersion];
            [window makeKeyAndVisible];
            [ThemeManager.shared applyUIScaleToAllWindows];
        }];
    });
}

UIInterfaceOrientationMask amethyst_orientation_mask(void) {
    NSString *mode = getPrefObject(@"general.orientation_lock");
    if ([mode isEqualToString:@"portrait"]) {
        return UIInterfaceOrientationMaskPortrait;
    }
    if ([mode isEqualToString:@"landscape"]) {
        return UIInterfaceOrientationMaskLandscape;
    }
    if ([mode isEqualToString:@"off"] || !mode.length) {
        return UIInterfaceOrientationMaskAllButUpsideDown;
    }
    if (getPrefBool(@"general.lock_landscape")) {
        return UIInterfaceOrientationMaskLandscape;
    }
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

// Home-screen icon is fixed at build time (APP_ICON / asset catalog).
// The runtime switchers below were removed: the alternate names they used
// were never in Info.plist, so iOS fell back to the wrong default icon.

void UIKit_returnToSplitView() {
    // The game session is over (normal exit, crash screen, or installer).
    // Stop the 2s footprint sampler so it does not keep a timer, a serial
    // queue and stdout logging alive on the launcher screen.
    WitchMemSamplerStop();
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = UIWindow.mainWindow;

        [UIView animateWithDuration:0.2 animations:^{
            window.alpha = 0;
        } completion:^(BOOL b){
            [window resignKeyWindow];
            window.alpha = 1;
            if (tmpRootVC) {
                window.rootViewController = tmpRootVC;
                tmpRootVC = nil;
            } else {
                UIViewController<WitchRootHost> *rootVC = WitchRootHostForLaunch();
                MainCoordinator *coordinator = [[MainCoordinator alloc] initWithRootVC:rootVC];
                rootVC.coordinator = coordinator;
                window.rootViewController = rootVC;
            }
            [window makeKeyAndVisible];
            [ThemeManager.shared applyUIScaleToAllWindows];
        }];
    });
    // A headless installer run (Forge/NeoForge) writes versions/<id> while the
    // JVM was running, so rescan the versions directory when we come back.
    [[NSNotificationCenter defaultCenter] postNotificationName:@"VersionDidChangeNotification" object:nil userInfo:@{}];
}

static UIViewController<WitchRootHost> *WitchRootHostForLaunch(void) {
    UIViewController *customRoot = [WitchPluginRuntime.shared createCustomRootViewController];
    if (customRoot && [customRoot conformsToProtocol:@protocol(WitchRootHost)]) {
        return (UIViewController<WitchRootHost> *)customRoot;
    }
    return (UIViewController<WitchRootHost> *)[[AmethystRootViewController alloc] init];
}

static BOOL WitchIntroShownThisProcess = NO;

static void WitchPresentPostLaunchGates(UIViewController *rootVC) {
    [WitchLegalViewController presentIfNeededFromViewController:rootVC];
}

void launchInitialViewController(UIWindow *window) {
    UIViewController<WitchRootHost> *rootVC = WitchRootHostForLaunch();
    MainCoordinator *coordinator = [[MainCoordinator alloc] initWithRootVC:rootVC];
    rootVC.coordinator = coordinator;

    if (!WitchIntroShownThisProcess && [WitchIntroViewController shouldShowIntro]) {
        WitchIntroShownThisProcess = YES;
        WitchIntroViewController *introVC = [[WitchIntroViewController alloc] init];
        __weak UIWindow *weakWindow = window;
        introVC.completion = ^{
            [WitchIntroViewController markIntroShown];
            UIWindow *strongWindow = weakWindow;
            if (!strongWindow) return;
            [UIView transitionWithView:strongWindow duration:0.35
                               options:UIViewAnimationOptionTransitionCrossDissolve
                            animations:^{
                strongWindow.rootViewController = rootVC;
            } completion:^(BOOL finished) {
                [strongWindow makeKeyAndVisible];
                WitchPresentPostLaunchGates(rootVC);
            }];
        };
        window.rootViewController = introVC;
        [window makeKeyAndVisible];
        [ThemeManager.shared applyThemeToAllWindows];
        return;
    }

    window.rootViewController = rootVC;
    [window makeKeyAndVisible];
    [ThemeManager.shared applyThemeToAllWindows];
    WitchPresentPostLaunchGates(rootVC);
}

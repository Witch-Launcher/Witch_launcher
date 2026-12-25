#import "MainCoordinator.h"
#import <sys/time.h>
#import "AmethystRootViewController.h"
#import "RightPanelViewController.h"
#import "FileListViewController.h"

#import "MainMenuViewController.h"
#import "GameListViewController.h"
#import "ModListViewController.h"
#import "ModpackListViewController.h"
#import "ShaderListViewController.h"
#import "SettingsViewController.h"
#import "WitchGuideViewController.h"
#import "AccountViewController.h"
#import "DownloadHubViewController.h"
#import "DownloadTasksViewController.h"
#import "VersionBrowserViewController.h"
#import "ResourcePackListViewController.h"
#import "MapListViewController.h"
#import "ModDetailViewController.h"
#import "FileBrowserViewController.h"
#import "ProfileTabbedPageViewController.h"
#import "ErrorPresenter.h"
#import "AppSheet.h"

#import "PLProfiles.h"
#import "MinecraftResourceDownloadTask.h"
#import "DownloadProgressOverlay.h"
#import "AmethystBlurView.h"
#import "authenticator/BaseAuthenticator.h"
#import "SurfaceViewController.h"
#import "ios_uikit_bridge.h"
#import "LauncherPreferences.h"
#import "utils.h"
#import "VersionDirectoryManager.h"
#import "PLProfiles.h"
#import "MinecraftResourceUtils.h"
#import "ElySkinHead.h"
#import "SkinTextureManager.h"
#import "WitchJITCoordinator.h"
#import "WitchJITSettingsViewController.h"
#import "BackupManager.h"
#import "BackupHistoryViewController.h"

static const NSTimeInterval kLaunchAutoHideDelay = 3.0;

@interface MainCoordinator () <UIAlertViewDelegate> {
    CGFloat _lastMsTime;
    NSUInteger _lastCompletedUnitCount;
    NSTimeInterval _lastSpeedUpdateTime;
    NSString *_cachedSpeed;
    NSString *_cachedEta;
    BOOL _isObservingProgress;
}
@property (nonatomic) NSMutableDictionary<NSNumber *, UIViewController *> *tabViewControllers;
@property (nonatomic) MainMenuViewController *mainMenuVC;
@property (nonatomic) MinecraftResourceDownloadTask *downloadTask;
@property (nonatomic) DownloadTask *launchProgressTask;
@property (nonatomic, strong) DownloadProgressOverlay *progressOverlay;
@property (nonatomic) NSTimer *autoHideLaunchTimer;
@property (nonatomic) UIAlertController *jitAlert;

@property (nonatomic) ModListViewController *modListVC;
@property (nonatomic) ShaderListViewController *shaderListVC;
@property (nonatomic) ModpackListViewController *modpackListVC;
@property (nonatomic) ResourcePackListViewController *resourcePackListVC;
@property (nonatomic) MapListViewController *mapListVC;
@property (nonatomic) BOOL guidePromptScheduled;
@end

@implementation MainCoordinator

- (instancetype)initWithRootVC:(id<WitchRootHost>)rootVC {
    self = [super init];
    if (self) {
        _rootVC = rootVC;
        _tabViewControllers = [NSMutableDictionary dictionary];
        _downloadManager = [DownloadManager shared];
    }
    return self;
}

- (void)start {
    _mainMenuVC = [[MainMenuViewController alloc] init];
    _mainMenuVC.coordinator = self;
    [self.rootVC switchContentTo:_mainMenuVC animated:NO];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountDidChange) name:@"AccountDidChangeNotification" object:nil];
    [self accountDidChange];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [MinecraftResourceUtils refreshLocalVersionList];
    });
    [MinecraftResourceUtils refreshRemoteVersionList];
    [self showPendingObjcCrashReportIfNeeded];
    [self scheduleGuidePrompt];
}

- (void)scheduleGuidePrompt {
    if (self.guidePromptScheduled) return;
    self.guidePromptScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.85 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf attemptGuidePromptWithAttempt:0];
    });
}

- (void)attemptGuidePromptWithAttempt:(NSInteger)attempt {
    if (![WitchGuideViewController shouldShowGuide]) return;
    UIViewController *root = (UIViewController *)self.rootVC;
    if (!root || ![root respondsToSelector:@selector(witchTourTargetViewForIdentifier:)]) return;
    if (!root.view.window || root.presentedViewController) {
        if (attempt < 6) {
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf attemptGuidePromptWithAttempt:attempt + 1];
            });
        }
        return;
    }
    [self showGuideTour];
}

- (void)showGuideTour {
    if (![WitchGuideViewController shouldShowGuide]) return;
    [self presentGuideTourStartingImmediately:NO];
}

- (void)replayGuideTour {
    [self presentGuideTourStartingImmediately:YES];
}

- (void)presentGuideTourStartingImmediately:(BOOL)immediately {
    UIViewController *root = (UIViewController *)self.rootVC;
    if (!root || root.presentedViewController) return;
    if (![root respondsToSelector:@selector(witchTourTargetViewForIdentifier:)]) return;
    WitchGuideViewController *vc = [[WitchGuideViewController alloc] init];
    vc.startsTourImmediately = immediately;
    [vc presentWithHostRoot:self.rootVC];
}

// If the previous run died on an ObjC exception, the handler in main.m wrote
// crash-reports/objc_last_crash.txt (name+reason+stack — the .ips never has
// the message). Surface it once with Copy so it can be sent to the dev.
- (void)showPendingObjcCrashReportIfNeeded {
    const char *home = getenv("POJAV_HOME");
    if (!home) return;
    NSString *reportPath = [[NSString stringWithUTF8String:home] stringByAppendingPathComponent:@"crash-reports/objc_last_crash.txt"];
    NSString *report = [NSString stringWithContentsOfFile:reportPath encoding:NSUTF8StringEncoding error:nil];
    if (![report isKindOfClass:[NSString class]] || report.length == 0) return;
    // Show once: remove so it doesn't nag every launch.
    [[NSFileManager defaultManager] removeItemAtPath:reportPath error:nil];
    NSString *shown = report.length > 1500 ? [[report substringToIndex:1500] stringByAppendingString:@"\n…(full report kept in crash-reports/)"] : report;
    [ErrorPresenter showWithKind:AppErrorKindError
                           title:@"Previous crash detected"
                         message:shown
                    primaryTitle:@"OK"
                  secondaryTitle:@"Copy"
                       onPrimary:nil
                     onSecondary:^{
                         UIPasteboard.generalPasteboard.string = report;
                     }];
}

- (void)accountDidChange {
    NSDictionary *authData = BaseAuthenticator.current.authData;
    NSString *name = authData[@"username"];
    BOOL isEly = [authData[@"accountType"] isEqualToString:@"elyby"];
    RightPanelViewController *panel = self.rootVC.rightPanelVC;
    if (!panel) return;

    if (isEly && name.length > 0) {
        UIImage *cached = [ElySkinHead cachedHeadForUsername:name size:60];
        [panel updateAccountWithName:name skin:cached];
        __weak typeof(self) weakSelf = self;
        [ElySkinHead headForUsername:name size:60 completion:^(UIImage *head) {
            if (!head) return;
            MainCoordinator *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *currentName = BaseAuthenticator.current.authData[@"username"];
            if (![name isEqualToString:currentName]) return;
            [strongSelf.rootVC.rightPanelVC updateAccountWithName:name skin:head];
        }];
        return;
    }

    // Local, demo and Microsoft accounts all use the same resolver. Microsoft
    // goes through the official sessionserver + texture URL (cached on disk),
    // so the real custom skin head is shown instead of Steve/Alex.
    [panel updateAccountWithName:name skin:nil];
    if (name.length == 0 || !authData) return;
    __weak typeof(self) weakSelf = self;
    [[SkinTextureManager shared] headImageForAccount:authData size:60 completion:^(UIImage *head) {
        if (!head) return;
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *currentName = BaseAuthenticator.current.authData[@"username"];
        if (![name isEqualToString:currentName]) return;
        [strongSelf.rootVC.rightPanelVC updateAccountWithName:name skin:head];
    }];
}

- (SidebarTab)currentSidebarTab {
    UIViewController *content = self.rootVC.currentContentVC;
    if ([content isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)content;
        content = nav.viewControllers.firstObject ?: nav.topViewController ?: content;
    }
    if ([content isKindOfClass:[ModListViewController class]]) return SidebarTabMod;
    if ([content isKindOfClass:[ModpackListViewController class]]) return SidebarTabModpack;
    if ([content isKindOfClass:[ShaderListViewController class]]) return SidebarTabShader;
    if ([content isKindOfClass:[ResourcePackListViewController class]]) return SidebarTabResourcePack;
    if ([content isKindOfClass:[MapListViewController class]]) return SidebarTabMap;
    return SidebarTabGame;
}

- (void)switchToTab:(SidebarTab)tab {
    UIViewController *vc = self.tabViewControllers[@(tab)];
    if (!vc) {
        switch (tab) {
            case SidebarTabGame:
                vc = self.mainMenuVC;
                break;
            case SidebarTabMod:
                if (!_modListVC) {
                    _modListVC = [[ModListViewController alloc] init];
                    _modListVC.coordinator = self;
                }
                if (!_modListVC.navigationController) {
                    vc = [[UINavigationController alloc] initWithRootViewController:_modListVC];
                } else {
                    vc = _modListVC.navigationController;
                }
                break;
            case SidebarTabModpack:
                if (!_modpackListVC) {
                    _modpackListVC = [[ModpackListViewController alloc] init];
                    _modpackListVC.coordinator = self;
                }
                vc = _modpackListVC;
                break;
            case SidebarTabShader:
                if (!_shaderListVC) {
                    _shaderListVC = [[ShaderListViewController alloc] init];
                    _shaderListVC.coordinator = self;
                }
                vc = _shaderListVC;
                break;
            case SidebarTabResourcePack:
                if (!_resourcePackListVC) {
                    _resourcePackListVC = [[ResourcePackListViewController alloc] init];
                    _resourcePackListVC.coordinator = self;
                }
                vc = _resourcePackListVC;
                break;
            case SidebarTabMap:
                if (!_mapListVC) {
                    _mapListVC = [[MapListViewController alloc] init];
                    _mapListVC.coordinator = self;
                }
                vc = _mapListVC;
                break;
        }
        if (vc && tab != SidebarTabGame) {
            self.tabViewControllers[@(tab)] = vc;
        }
    }
    if (vc) {
        [self.rootVC switchContentTo:vc animated:YES];
    }
}

- (void)showAccount {
    [self showAccountWithCompletion:nil];
}

- (void)showAccountWithCompletion:(nullable void (^)(void))completion {
    // Full-screen page: no navigation bar / sheet chrome, so the account
    // manager uses the whole display (the panel has its own close button).
    AccountViewController *vc = [[AccountViewController alloc] init];
    vc.coordinator = self;
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [self.rootVC presentViewController:vc animated:YES completion:completion];
}

- (void)dismissTopSheet {
    [self.rootVC dismissViewControllerAnimated:YES completion:nil];
}

- (void)showSettings {
    SettingsViewController *vc = [[SettingsViewController alloc] init];
    vc.coordinator = self;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self.rootVC presentContentAsSheet:nav];
}

- (void)showBackupHistory {
    BackupHistoryViewController *vc = [[BackupHistoryViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self.rootVC presentContentAsSheet:nav];
}

- (void)showFileManager {
    FileBrowserViewController *vc = [[FileBrowserViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self.rootVC presentViewController:nav animated:YES completion:nil];
}

- (void)showVersionPicker {
    __weak typeof(self) weakSelf = self;
    [AppSheet showPromptWithTitle:localize(@"Select Version", nil) message:nil placeholder:@"e.g. 1.21.4" initialText:VersionDirectoryManager.shared.currentVersion onConfirm:^(NSString *ver) {
        if (ver.length > 0) {
            VersionDirectoryManager.shared.currentVersion = ver;
            [weakSelf.rootVC.rightPanelVC refreshVersions];
        }
    }];
}

- (void)showModLoaderPicker {
    NSArray *loaders = @[@"Vanilla", @"Fabric", @"Forge", @"Quilt", @"NeoForge"];
    NSString *current = getPrefObject(@"internal.mod_loader");
    if (![current isKindOfClass:[NSString class]]) current = @"";
    NSMutableArray *opts = [NSMutableArray array];
    for (NSString *loader in loaders) {
        [opts addObject:@{@"title": loader, @"icon": @"cpu"}];
    }
    NSInteger sel = [loaders indexOfObject:current];
    [AppSheet showOptionsWithTitle:localize(@"Mod Loader", nil) message:nil options:opts selectedIndex:(sel == NSNotFound ? NSNotFound : (NSInteger)sel) selection:^(NSInteger idx) {
        setPrefObject(@"internal.mod_loader", loaders[idx]);
    }];
}

- (void)showDownloadHub {
    DownloadHubViewController *vc = [[DownloadHubViewController alloc] init];
    vc.coordinator = self;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self.rootVC presentViewController:nav animated:YES completion:nil];
}

- (void)showDownloadTasks {
    DownloadTasksViewController *vc = [[DownloadTasksViewController alloc] initWithHubTasks];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self.rootVC presentViewController:nav animated:YES completion:nil];
}

- (void)showDownloadTasksForLaunch {
    if (!self.downloadTask) return;
    DownloadTasksViewController *vc = [[DownloadTasksViewController alloc] initWithLaunchTask:self.downloadTask];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    UIViewController *presenter = self.rootVC.presentedViewController ?: (UIViewController *)self.rootVC;
    [presenter presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Version Management

- (void)showAddVersion {
    VersionBrowserViewController *vc = [[VersionBrowserViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self.rootVC presentViewController:nav animated:YES completion:nil];
}

- (void)showAddVersionWithCompletion:(nullable void (^)(void))completion {
    VersionBrowserViewController *vc = [[VersionBrowserViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
#if TARGET_OS_MACCATALYST
    vc.prefersInlineImportAction = YES;
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
#else
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
#endif
    [self.rootVC presentViewController:nav animated:YES completion:completion];
}

- (void)removeVersion:(NSString *)versionName {
    [AppSheet showConfirmWithTitle:[NSString stringWithFormat:localize(@"Delete %@?", nil), versionName]
                           message:localize(@"This will permanently delete this profile and version. This action cannot be undone.", nil)
                      confirmTitle:localize(@"Delete", nil)
                       destructive:YES
                         onConfirm:^{
        NSString *path = [VersionDirectoryManager.shared versionPathForVersion:versionName];
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [self.rootVC.rightPanelVC refreshVersions];
    }];
}

- (void)selectVersion:(NSString *)versionName {
    VersionDirectoryManager.shared.currentVersion = versionName;
    [self.rootVC.rightPanelVC refreshVersions];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"VersionDidChangeNotification" object:nil userInfo:@{@"version": versionName}];
}

- (void)editVersion:(NSString *)versionName {
    NSMutableDictionary *targetProfile = nil;
    NSString *targetKey = nil;
    for (NSString *key in PLProfiles.current.profiles) {
        NSMutableDictionary *profile = PLProfiles.current.profiles[key];
        if ([profile[@"lastVersionId"] isEqualToString:versionName]) {
            targetProfile = profile;
            targetKey = key;
            break;
        }
    }
    BOOL isNew = NO;
    if (!targetProfile) {
        targetProfile = @{
            @"name": versionName,
            @"lastVersionId": versionName,
        }.mutableCopy;
        PLProfiles.current.profiles[versionName] = targetProfile;
        targetKey = versionName;
        isNew = YES;
    }
    [PLProfiles.current save];

    PLProfiles.current.selectedProfileName = targetProfile[@"name"] ?: targetKey;

    // Full-page floating-overlay page: real Back button,
    // inner tabs (Overview / Mods / Shaders / Resources / Worlds) inside.
    ProfileTabbedPageViewController *vc = [[ProfileTabbedPageViewController alloc] initWithProfile:targetProfile isNew:isNew];
    [self.rootVC pushContent:vc animated:YES];
}

#pragma mark - Launch

- (void)launchGame {
    if (self.launchProgressTask) return;

    NSString *accountName = BaseAuthenticator.current.authData[@"username"];
    if (!accountName) {
        __weak typeof(self) weakSelf = self;
        [ErrorPresenter showMissingAccountWithAction:^{
            [weakSelf showAccount];
        }];
        return;
    }

    if ([accountName hasPrefix:@"Demo."]) {
        [ErrorPresenter showDemoAccount];
        return;
    }

    NSString *versionStr = VersionDirectoryManager.shared.currentVersion;
    if (versionStr.length == 0) {
        [ErrorPresenter showMissingVersion];
        return;
    }

    [self runPreLaunchBackupIfNeeded:^{
        [self refreshCurrentAccountIfNeeded:^{
            [self showProgressAlert:localize(@"launcher.checking", nil)];
            [self downloadAndLaunchVersion:versionStr];
        }];
    }];
}

- (void)launchWithServer:(NSDictionary *)server {
    if (self.launchProgressTask) return;

    NSString *accountName = BaseAuthenticator.current.authData[@"username"];
    if (!accountName) {
        __weak typeof(self) weakSelf = self;
        [ErrorPresenter showMissingAccountWithAction:^{
            [weakSelf showAccount];
        }];
        return;
    }

    if ([accountName hasPrefix:@"Demo."]) {
        [ErrorPresenter showDemoAccount];
        return;
    }

    NSString *versionStr = VersionDirectoryManager.shared.currentVersion;
    if (versionStr.length == 0) {
        [ErrorPresenter showMissingVersion];
        return;
    }
    setPrefObject(@"internal.last_server", server);

    [self runPreLaunchBackupIfNeeded:^{
        [self showProgressAlert:localize(@"launcher.checking", nil)];
        [self downloadAndLaunchVersion:versionStr];
    }];
}

- (void)runPreLaunchBackupIfNeeded:(void (^)(void))completion {
    BackupManager *manager = [BackupManager shared];
    if (!manager.isEnabled || ![manager isTriggerEnabled:@"launch"] || manager.isRunningGame) {
        completion();
        return;
    }
    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showBlurredInView:self.rootVC.view title:localize(@"Backing up...", nil) blurred:YES];
    [overlay updateProgress:0.15 message:localize(@"Preparing backup...", nil)];
    [self waitForBackupIdleThen:^{
        if ([BackupManager shared].busy) {
            [overlay dismiss];
            completion();
            return;
        }
        [overlay updateProgress:0.35 message:localize(@"Compressing game data", nil)];
        [[BackupManager shared] backupIfNeededForTrigger:@"launch" completion:^(BackupRecord *record, NSError *error) {
            (void)record;
            [overlay dismiss];
            if (error) {
                [ErrorPresenter showWarning:localize(@"Backup", nil) message:error.localizedDescription];
            }
            completion();
        }];
    } attempts:600];
}

- (void)waitForBackupIdleThen:(void (^)(void))block attempts:(NSInteger)attempts {
    if (![BackupManager shared].busy || attempts <= 0) {
        block();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self waitForBackupIdleThen:block attempts:attempts - 1];
    });
}

- (void)refreshCurrentAccountIfNeeded:(void (^)(void))completion {
    BaseAuthenticator *auth = BaseAuthenticator.current;
    if (![auth isKindOfClass:[ElyAuthenticator class]]) {
        completion();
        return;
    }

    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showInView:self.rootVC.view title:@"Ely.by Session"];
    __weak typeof(self) weakSelf = self;
    [auth refreshTokenWithCallback:^(id status, BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (success && status != nil) {
                [overlay updateProgress:0.5 message:[status isKindOfClass:NSString.class] ? status : @"Refreshing session..."];
                return;
            }
            [overlay dismiss];
            if (!success) {
                NSString *errMsg = [status isKindOfClass:NSError.class] ? [(NSError *)status localizedDescription] : ([status isKindOfClass:NSString.class] ? status : @"Failed to refresh session.");
                [ErrorPresenter showError:localize(@"Error", nil) message:errMsg];
                return;
            }
            if (weakSelf) completion();
        });
    }];
}

- (void)downloadAndLaunchVersion:(NSString *)versionStr {
    NSURL *manifestURL = [NSURL URLWithString:@"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"];
    [[NSURLSession.sharedSession dataTaskWithURL:manifestURL completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *launchError = error ?: [NSError errorWithDomain:@"WitchLaunch" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Failed to fetch version manifest"}];
                [self completeLaunchProgressTaskWithError:launchError];
                [self dismissProgressAlert];
                [ErrorPresenter showNetworkError:error message:@"Failed to fetch version manifest"];
            });
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (!json[@"versions"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *launchError = [NSError errorWithDomain:@"WitchLaunch" code:-2 userInfo:@{NSLocalizedDescriptionKey: @"Invalid version manifest."}];
                [self completeLaunchProgressTaskWithError:launchError];
                [self dismissProgressAlert];
                [ErrorPresenter showError:@"Error" message:@"Invalid version manifest."];
            });
            return;
        }

        remoteVersionList = [NSMutableArray arrayWithArray:json[@"versions"]];

        NSString *lookupId = versionStr;
        NSString *versionDir = [VersionDirectoryManager.shared versionPathForVersion:lookupId];
        BOOL isLocal = [[NSFileManager defaultManager] fileExistsAtPath:versionDir];
        NSLog(@"[Launch] Checking for version at: %@, isLocal=%d", versionDir, isLocal);

        NSDictionary *versionObj = nil;
        if (isLocal) {
            versionObj = @{@"id": lookupId, @"type": @"custom"};
        } else {
            NSString *targetId = versionStr;
            for (NSDictionary *v in remoteVersionList) {
                if ([v[@"id"] isEqualToString:targetId]) {
                    versionObj = v;
                    break;
                }
            }
            if (!versionObj && remoteVersionList.count > 0) {
                versionObj = remoteVersionList.firstObject;
            }
        }
        if (!versionObj) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *launchError = [NSError errorWithDomain:@"WitchLaunch" code:-3 userInfo:@{NSLocalizedDescriptionKey: @"Cannot find version data."}];
                [self completeLaunchProgressTaskWithError:launchError];
                [self dismissProgressAlert];
                [ErrorPresenter showError:@"Error" message:@"Cannot find version data."];
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self.downloadTask = [[MinecraftResourceDownloadTask alloc] init];
            __weak typeof(self) weakSelf = self;
            self.downloadTask.handleError = ^{
                MainCoordinator *strongSelf = weakSelf;
                if (!strongSelf) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [strongSelf safeRemoveProgressObserver];
                    strongSelf.downloadTask = nil;
                    NSError *launchError = [NSError errorWithDomain:@"WitchLaunch" code:-4 userInfo:@{NSLocalizedDescriptionKey: @"Failed to download Minecraft resources."}];
                    [strongSelf completeLaunchProgressTaskWithError:launchError];
                    [strongSelf dismissProgressAlert];
                    [ErrorPresenter showError:@"Download Error" message:@"Failed to download Minecraft resources."];
                });
            };

            [self.downloadTask.progress addObserver:self forKeyPath:@"fractionCompleted" options:NSKeyValueObservingOptionNew context:(__bridge void * _Nullable)(self.downloadTask)];
            _isObservingProgress = YES;

            [self updateProgressAlert:localize(@"launcher.download", nil)];

            [weakSelf.downloadTask downloadVersion:versionObj];
        });
    }] resume];
}

- (void)safeRemoveProgressObserver {
    if (_isObservingProgress && self.downloadTask.progress) {
        @try {
            [self.downloadTask.progress removeObserver:self forKeyPath:@"fractionCompleted"];
        } @catch (NSException *e) {
            NSLog(@"[MainCoordinator] KVO remove exception (safe): %@", e);
        }
        _isObservingProgress = NO;
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqualToString:@"fractionCompleted"] && [object isKindOfClass:[NSProgress class]]) {
        NSProgress *progress = (NSProgress *)object;

        if (progress.finished) {
            [self safeRemoveProgressObserver];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self completeLaunchProgressTaskWithError:nil];
                [self.progressOverlay finishWithMessage:localize(@"progress.msg.verifying", nil)];
                [self performJITCheckAndLaunch];
            });
            return;
        }

        NSString *description = self.downloadTask.textProgress.localizedDescription;
        if (!description || [description isEqualToString:@"launcher.download"]) {
            NSProgress *fileProgress = nil;
            for (NSProgress *p in self.downloadTask.progressList) {
                if (p.completedUnitCount > 0 && p.completedUnitCount < p.totalUnitCount) {
                    fileProgress = p;
                    break;
                }
            }
            description = fileProgress.localizedDescription ?: @"Downloading...";
        }

        NSProgress *fileProgress = nil;
        for (NSProgress *p in self.downloadTask.progressList) {
            if (p.completedUnitCount > 0 && p.completedUnitCount < p.totalUnitCount) {
                fileProgress = p;
                break;
            }
        }
        NSString *additional = fileProgress.localizedAdditionalDescription;

        NSUInteger completed = progress.totalUnitCount * progress.fractionCompleted;
        struct timeval tv;
        gettimeofday(&tv, NULL);
        CGFloat now = tv.tv_sec + tv.tv_usec / 1000000.0;

        if (!_cachedSpeed) _cachedSpeed = @"--";
        if (!_cachedEta) _cachedEta = @"--";

        if (now - _lastSpeedUpdateTime >= 1.0) {
            CGFloat dt = now - _lastMsTime;
            CGFloat throughput = dt > 0 ? (completed - _lastCompletedUnitCount) / dt : 0;
            if (throughput > 0) {
                _cachedSpeed = [self formatBytes:(NSUInteger)throughput];
                NSUInteger remaining = progress.totalUnitCount - completed;
                NSTimeInterval eta = remaining / throughput;
                _cachedEta = [self formatTimeRemaining:eta];
            }
            _lastCompletedUnitCount = completed;
            _lastMsTime = now;
            _lastSpeedUpdateTime = now;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.launchProgressTask) {
                [self.downloadManager updateProgress:progress.fractionCompleted forTask:self.launchProgressTask];
            }
            [self.progressOverlay updateWithFraction:progress.fractionCompleted
                                         description:description
                              additionalDescription:additional
                                               speed:_cachedSpeed ?: @"--"
                                                 eta:_cachedEta ?: @"--"];
        });
    }
}

- (void)performJITCheckAndLaunch {
    if (isJITEnabled(false)) {
        [self finishLaunch];
        return;
    }
    if (getPrefBool(@"debug.debug_skip_wait_jit")) {
        NSLog(@"Debug option skipped waiting for JIT.");
        [self finishLaunch];
        return;
    }

    NSString *method = WitchJITCoordinator.shared.resolvedMethod;
    NSLog(@"[JIT] Launch method: %@ (selected=%@)", method, WitchJITCoordinator.shared.selectedMethod);
    if ([method isEqualToString:@"builtin"]) {
        [self performBuiltInJITAndLaunch];
        return;
    }
    if (![method isEqualToString:@"wait"]) {
        [WitchJITCoordinator.shared requestExternalJITEnable];
    }
    [self presentWaitJITAlertForMethod:method];
}

- (void)presentWaitJITAlertForMethod:(NSString *)method {
    BOOL hasTrollStoreJIT = getEntitlementValue(@"com.apple.private.local.sandboxed-jit");
    NSString *waitMessage;
    if ([method isEqualToString:@"trollstore"] || hasTrollStoreJIT) {
        waitMessage = localize(@"launcher.wait_jit_trollstore.message", nil);
    } else if (DeviceNeedsDebugJITMapping()) {
        waitMessage = localize(@"launcher.wait_jit_stikdebug.message", nil);
    } else {
        waitMessage = localize(@"launcher.wait_jit.message", nil);
    }

    self.jitAlert = [UIAlertController alertControllerWithTitle:localize(@"launcher.wait_jit.title", nil)
        message:waitMessage
        preferredStyle:UIAlertControllerStyleAlert];
    [self.rootVC presentViewController:self.jitAlert animated:YES completion:nil];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        while (!isJITEnabled(false)) {
            usleep(200 * 1000);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.jitAlert dismissViewControllerAnimated:YES completion:^{
                [self finishLaunch];
            }];
        });
    });
}

- (void)performBuiltInJITAndLaunch {
    self.jitAlert = [UIAlertController alertControllerWithTitle:localize(@"jit.starting.title", nil)
        message:localize(@"jit.starting.message", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [self.rootVC presentViewController:self.jitAlert animated:YES completion:nil];

    __weak typeof(self) weakSelf = self;
    [WitchJITCoordinator.shared enableBuiltInJITWithCompletion:^(BOOL success, NSString *errorMessage) {
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.jitAlert dismissViewControllerAnimated:YES completion:^{
            strongSelf.jitAlert = nil;
            if (success) {
                [strongSelf finishLaunch];
            } else {
                [strongSelf presentBuiltInJITFailure:errorMessage];
            }
        }];
    }];
}

- (void)presentBuiltInJITFailure:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"jit.failed.title", nil)
        message:message ?: localize(@"jit.failed.message", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"jit.open_settings", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        WitchJITSettingsViewController *vc = [WitchJITSettingsViewController new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [self.rootVC presentViewController:nav animated:YES completion:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"jit.use_stikdebug", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [WitchJITCoordinator.shared requestExternalJITEnable];
        [self presentWaitJITAlertForMethod:@"stikdebug"];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self.rootVC presentViewController:alert animated:YES completion:nil];
}

- (void)finishLaunch {
    [self completeLaunchProgressTaskWithError:nil];
    [self dismissProgressAlert];
    if (self.downloadTask.metadata) {
        // Prepare version directory: set POJAV_GAME_DIR to instance root + symlink → version dir
        [VersionDirectoryManager.shared prepareGameDirectoryForVersion:VersionDirectoryManager.shared.currentVersion];

        // Set up PLProfiles gameDir so JavaLauncher computes the correct gameDir
        NSString *versionId = VersionDirectoryManager.shared.currentVersion;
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

        UIKit_launchMinecraftSurfaceVC(self.rootVC.view.window, self.downloadTask.metadata);
    } else {
        [ErrorPresenter showError:@"Error" message:@"No version metadata available."];
    }
}

#pragma mark - Progress Alert helpers

- (void)showProgressAlert:(NSString *)message {
    [self presentProgressOverlayWithMessage:message];
    [self scheduleAutoHideLaunchOverlay];

    struct timeval tv;
    gettimeofday(&tv, NULL);
    CGFloat startTime = tv.tv_sec + tv.tv_usec / 1000000.0;
    _lastMsTime = startTime;
    _lastSpeedUpdateTime = startTime;
    _lastCompletedUnitCount = 0;
    _cachedSpeed = @"--";
    _cachedEta = @"--";
}

- (void)presentProgressOverlayWithMessage:(NSString *)message {
    self.progressOverlay = [DownloadProgressOverlay showBlurredInView:self.rootVC.view title:localize(@"launcher.launching", nil) blurred:YES];
    self.progressOverlay.statusLabel.text = message;

    __weak typeof(self) weakSelf = self;
    self.progressOverlay.cancelBlock = ^{
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf cancelLaunchProgress];
    };
    self.progressOverlay.hideBlock = ^{
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf hideProgressAlert];
    };
    self.progressOverlay.infoBlock = ^{
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf showDownloadTasksForLaunch];
    };
}

- (void)updateProgressAlert:(NSString *)message {
    if (self.progressOverlay) {
        [self.progressOverlay updateProgress:self.downloadTask.progress.fractionCompleted message:message];
    }
    if (self.launchProgressTask) {
        [self.downloadManager updateProgress:self.downloadTask.progress.fractionCompleted forTask:self.launchProgressTask];
    }
}

- (void)scheduleAutoHideLaunchOverlay {
    [self.autoHideLaunchTimer invalidate];
    self.autoHideLaunchTimer = nil;
    if (!getPrefBool(@"general.auto_hide_launching")) return;

    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kLaunchAutoHideDelay repeats:NO block:^(NSTimer *timer) {
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.autoHideLaunchTimer = nil;
        if (!getPrefBool(@"general.auto_hide_launching")) return;
        [strongSelf hideProgressAlert];
    }];
    self.autoHideLaunchTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)hideProgressAlert {
    [self.autoHideLaunchTimer invalidate];
    self.autoHideLaunchTimer = nil;
    if (!self.progressOverlay) return;

    [self ensureLaunchProgressTask];
    [self.progressOverlay dismiss];
    self.progressOverlay = nil;
}

- (void)ensureLaunchProgressTask {
    if (self.launchProgressTask) return;

    self.launchProgressTask = [self.downloadManager beginTaskWithName:localize(@"launcher.launching", nil) type:DownloadTypeLaunch];
    __weak typeof(self) weakSelf = self;
    self.launchProgressTask.cancelBlock = ^{
        MainCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.launchProgressTask = nil;
        [strongSelf cancelLaunchDownload];
    };
    if (self.downloadTask) {
        [self.downloadManager updateProgress:self.downloadTask.progress.fractionCompleted forTask:self.launchProgressTask];
    }
}

- (void)cancelLaunchProgress {
    DownloadTask *task = self.launchProgressTask;
    self.launchProgressTask = nil;
    if (task) {
        [self.downloadManager cancelTask:task];
    } else {
        [self cancelLaunchDownload];
    }
}

- (void)cancelLaunchDownload {
    [self safeRemoveProgressObserver];
    if (self.downloadTask) {
        @try {
            [self.downloadTask cancelAll];
        } @catch (NSException *e) {
            NSLog(@"[MainCoordinator] cancelAll exception: %@", e);
        }
        self.downloadTask = nil;
    }
    [self dismissProgressAlert];
}

- (void)completeLaunchProgressTaskWithError:(NSError *)error {
    DownloadTask *task = self.launchProgressTask;
    if (!task) return;
    self.launchProgressTask = nil;
    [self.downloadManager completeTask:task error:error];
}

- (void)dismissProgressAlert {
    [self.autoHideLaunchTimer invalidate];
    self.autoHideLaunchTimer = nil;
    if (self.progressOverlay) {
        [self.progressOverlay dismiss];
        self.progressOverlay = nil;
    }
}

- (NSString *)formatBytes:(NSUInteger)bytes {
    if (bytes >= 1048576) return [NSString stringWithFormat:@"%.1f MB/s", bytes / 1048576.0];
    if (bytes >= 1024) return [NSString stringWithFormat:@"%.1f KB/s", bytes / 1024.0];
    return [NSString stringWithFormat:@"%lu B/s", (unsigned long)bytes];
}

- (NSString *)formatTimeRemaining:(NSTimeInterval)seconds {
    if (seconds <= 0 || seconds >= 86400) return @"--";
    if (seconds >= 3600) return [NSString stringWithFormat:@"%dh %dm", (int)(seconds / 3600), (int)((int)seconds % 3600 / 60)];
    if (seconds >= 60) return [NSString stringWithFormat:@"%dm %ds", (int)(seconds / 60), (int)((int)seconds % 60)];
    return [NSString stringWithFormat:@"%ds", (int)seconds];
}

#pragma mark - Modal helpers

- (void)showModDetail:(NSDictionary *)modData {
    ModDetailViewController *vc = [[ModDetailViewController alloc] initWithMod:modData];
    vc.coordinator = self;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self.rootVC presentViewController:nav animated:YES completion:nil];
}

- (void)showDownload {
    [self showDownloadHub];
}

- (void)showServerDetail:(NSDictionary *)serverData {
    NSString *name = serverData[@"name"] ?: @"Server";
    NSString *desc = serverData[@"description"] ?: @"";
    NSDictionary *players = serverData[@"players"];
    NSString *info = desc;
    if (players) {
        info = [NSString stringWithFormat:@"%@\n\nPlayers: %@/%@", desc, players[@"online"] ?: @"?", players[@"max"] ?: @"?"];
    }
    [AppSheet showOptionsWithTitle:name message:info options:@[
        @{@"title": localize(@"common.connect", nil), @"icon": @"cable.connector"},
        @{@"title": localize(@"Cancel", nil), @"icon": @"xmark"},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0) [self launchWithServer:serverData];
    }];
}

#pragma mark - UIViewControllerTransitioningDelegate

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented presentingController:(UIViewController *)presenting sourceController:(UIViewController *)source {
    return nil;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
    return nil;
}

- (void)dealloc {
    [self.autoHideLaunchTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdio.h>

#import "LauncherPreferences.h"
#import "PLPreferences.h"
#import "utils.h"
#import "ios_uikit_bridge.h"
#import "JavaLauncher.h"
#import "PerfRecorder.h"
#import "system_monitor.h"
#import "WitchJREPatcher.h"
#import "RamDonor/WitchRamBudget.h"
#import "RamDonor/WitchRamDonor.h"
#import "authenticator/BaseAuthenticator.h"

BOOL debugLogEnabled = NO;
BOOL isJailbroken = NO;

UIViewController *tmpRootVC = nil;
NSString * const WitchPluginsDidChangeNotification = @"WitchPluginsDidChangeNotification";

void customNSLog(const char *file, int lineNumber, const char *functionName, NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    fprintf(stderr, "%s", body.UTF8String);
    if (![body hasSuffix:@"\n"]) fprintf(stderr, "\n");
}

NSString *amethyst_home_dir(void) {
    const char *home = getenv("POJAV_HOME");
    return home ? @(home) : NSTemporaryDirectory();
}

NSString *amethyst_hidden_path(NSString *subpath) {
    NSString *base = [amethyst_home_dir() stringByAppendingPathComponent:@".amethyst"];
    return subpath.length > 0 ? [base stringByAppendingPathComponent:subpath] : base;
}

NSString *amethyst_hidden_dir(NSString *subpath) {
    NSString *path = amethyst_hidden_path(subpath);
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return path;
}

NSString *amethyst_control_path(NSString *subpath) {
    NSString *base = [amethyst_home_dir() stringByAppendingPathComponent:@"controlmap"];
    return subpath.length > 0 ? [base stringByAppendingPathComponent:subpath] : base;
}

NSString *amethyst_control_dir(NSString *subpath) {
    NSString *path = amethyst_control_path(subpath);
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return path;
}

void amethyst_migrate_legacy_home(void) {}

BOOL getEntitlementValue(NSString *key) {
    (void)key;
    return NO;
}

NSMutableDictionary *parseJSONFromFile(NSString *path) {
    NSError *error = nil;
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
    if (content == nil) {
        return [@{@"NSErrorObject": error ?: [NSError errorWithDomain:@"WitchMac" code:1 userInfo:nil]} mutableCopy];
    }
    NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
    if (![obj isKindOfClass:[NSMutableDictionary class]]) {
        return [@{@"NSErrorObject": error ?: [NSError errorWithDomain:@"WitchMac" code:2 userInfo:nil]} mutableCopy];
    }
    return obj;
}

NSError *saveJSONToFile(NSDictionary *dict, NSString *path) {
    NSError *error = nil;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&error];
    if (!jsonData) return error;
    BOOL ok = [jsonData writeToFile:path options:NSDataWritingAtomic error:&error];
    return ok ? nil : error;
}

static NSString *WitchMacBestMatchLanguage(void) {
    const char *env = getenv("WITCH_PREVIEW_LANG");
    if (env && env[0]) return @(env);
    NSBundle *main = NSBundle.mainBundle;
    NSMutableArray<NSString *> *available = [NSMutableArray array];
    NSRegularExpression *tagExpr = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z]{2,3}(-[A-Za-z0-9]+)*$"
                                                                             options:0 error:nil];
    for (NSString *path in [main pathsForResourcesOfType:@"lproj" inDirectory:nil]) {
        NSString *code = path.lastPathComponent.stringByDeletingPathExtension;
        if (code.length == 0 || [code isEqualToString:@"Base"]) continue;
        if ([tagExpr numberOfMatchesInString:code options:0 range:NSMakeRange(0, code.length)] == 0) continue;
        [available addObject:code];
    }
    if (available.count == 0) return @"en";
    NSString *best = [NSBundle preferredLocalizationsFromArray:available
                                                forPreferences:NSLocale.preferredLanguages].firstObject;
    return (best && [main pathForResource:best ofType:@"lproj"]) ? best : @"en";
}

NSString *localize(NSString *key, NSString *comment) {
    (void)comment;
    if (!key) return @"";
    if ([key containsString:@" "]) return key;
    NSString *lang = WitchMacBestMatchLanguage();
    NSString *path = [[NSBundle mainBundle] pathForResource:lang ofType:@"lproj"];
    if (path) {
        NSBundle *bundle = [NSBundle bundleWithPath:path];
        NSString *value = [bundle localizedStringForKey:key value:nil table:nil];
        if (value && ![value isEqualToString:key]) return value;
    }
    NSString *enPath = [[NSBundle mainBundle] pathForResource:@"en" ofType:@"lproj"];
    if (enPath) {
        NSBundle *bundle = [NSBundle bundleWithPath:enPath];
        NSString *value = [bundle localizedStringForKey:key value:nil table:nil];
        if (value && ![value isEqualToString:key]) return value;
    }
    return key;
}

UIViewController *currentVC(void) {
    UIWindow *keyWindow = UIApplication.sharedApplication.keyWindow;
    if (!keyWindow) {
        for (UIWindow *win in UIApplication.sharedApplication.windows) {
            if (win.rootViewController && !CGRectIsEmpty(win.bounds)) {
                keyWindow = win;
                break;
            }
        }
    }
    UIViewController *vc = keyWindow.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

void openLink(UIViewController *sender, NSURL *link) {
    (void)sender;
    if (link) {
        [[UIApplication sharedApplication] openURL:link options:@{} completionHandler:nil];
    }
}

void setButtonPointerInteraction(UIButton *button) {
    (void)button;
}

CGFloat MathUtils_dist(CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2) {
    return hypot(x2 - x1, y2 - y1);
}

CGFloat MathUtils_map(CGFloat x, CGFloat in_min, CGFloat in_max, CGFloat out_min, CGFloat out_max) {
    if (in_max == in_min) return out_min;
    return (x - in_min) * (out_max - out_min) / (in_max - in_min) + out_min;
}

CGFloat dpToPx(CGFloat dp) {
    return dp * UIScreen.mainScreen.scale;
}

CGFloat pxToDp(CGFloat px) {
    return px / UIScreen.mainScreen.scale;
}

void showDialog(NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *presenter = currentVC();
        if (presenter) [presenter presentViewController:alert animated:YES completion:nil];
    });
}

void internal_showDialog(NSString *title, NSString *message) {
    showDialog(title, message);
}

BOOL isJITEnabled(BOOL checkCSOps) {
    (void)checkCSOps;
    return YES;
}

BOOL DeviceHasJITFlags(JITFlags flags) {
    (void)flags;
    return NO;
}

JITFlags DeviceGetJITFlags(BOOL refresh) {
    (void)refresh;
    return 0;
}

BOOL DeviceNeedsDebugJITMapping(void) { return NO; }
BOOL DeviceHasTXMReal(void) { return NO; }
BOOL DeviceHasTXM(void) { return NO; }
BOOL JIT26IsLikelyDebuggerKeepAttached(void) { return NO; }
void requestExternalJITEnable(void) {}
void init_setupUniversalJITScript(BOOL copyToClipboard) { (void)copyToClipboard; }
void JITReportInit(void) {}
void JITReportLine(NSString *format, ...) { (void)format; }
void init_setupMultiDir(void) {}
BOOL processIsCurrentlyDebugged(void) { return NO; }
NSString *WitchHardwareMachine(void) { return @"macOS"; }
NSString *WitchChipName(void) { return nil; }
BOOL DeviceCanCreateRXMap(void) { return NO; }
void handle_fatal_exit(int code) { exit(code); }
void crashScreenCloseLauncher(void) {}

int tm_cpu_usage(tm_cpu_usage_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    return -1;
}
double tm_cpu_usage_percent(void) { return -1; }
double tm_gpu_usage_percent(void) { return -1; }
int tm_temperature_read(tm_temperature_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    return -1;
}
int tm_temperature_available(void) { return 0; }
double tm_battery_temperature_celsius(void) { return -1; }
double tm_battery_percent(void) { return -1; }
int tm_battery_is_charging(void) { return -1; }
int tm_network_speed(tm_network_speed_t *out) {
    if (out) memset(out, 0, sizeof(*out));
    return -1;
}
double tm_network_ping_ms(const char *host, int port, int timeout_ms) {
    (void)host; (void)port; (void)timeout_ms;
    return -1;
}

WitchJREMirrorStatus witch_jre_libjvm_mirror_status(const char *jreDir) {
    (void)jreDir;
    return WitchJREMirrorStatusMissingLibjvm;
}

bool witch_jre_patch_libjvm_mirror_brk(const char *libjvmPath) { (void)libjvmPath; return false; }
bool witch_jre_patch_libjvm_jit_alloc(const char *libjvmPath) { (void)libjvmPath; return false; }
bool witch_jre_ensure_jit_ready(const char *jreDir) { (void)jreDir; return false; }

void UIKit_launchMinecraftSurfaceVC(UIWindow *window, NSDictionary *metadata) {
    (void)metadata;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Witch for macOS"
                                                                       message:@"The launcher core is running natively. The Minecraft runtime still needs the macOS Java/LWJGL backend port."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *presenter = window.rootViewController;
        if (!presenter) presenter = currentVC();
        while (presenter.presentedViewController) presenter = presenter.presentedViewController;
        if (presenter) [presenter presentViewController:alert animated:YES completion:nil];
    });
}

void UIKit_launchJarFile(UIWindow *window, NSString *jarPath) {
    (void)window;
    (void)jarPath;
    UIKit_launchMinecraftSurfaceVC(nil, nil);
}

void UIKit_launchJarFileWithArgs(UIWindow *window, NSString *jarPath, NSArray<NSString *> *args, int minJavaVersion) {
    (void)window;
    (void)jarPath;
    (void)args;
    (void)minJavaVersion;
    UIKit_launchMinecraftSurfaceVC(nil, nil);
}

void UIKit_returnToSplitView(void) {}
UIInterfaceOrientationMask amethyst_orientation_mask(void) { return UIInterfaceOrientationMaskAll; }
int launchJVM(NSString *username, id launchTarget, int width, int height, int minVersion) {
    (void)username; (void)launchTarget; (void)width; (void)height; (void)minVersion;
    return -1;
}
int launchJVMWithArgs(NSString *username, id launchTarget, int width, int height, int minVersion, NSArray<NSString *> *jarArgs) {
    (void)username; (void)launchTarget; (void)width; (void)height; (void)minVersion; (void)jarArgs;
    return -1;
}

NSArray<NSString *> *PerfMetricNames(void) { return @[]; }

@implementation PerfRecorder
+ (instancetype)shared { static PerfRecorder *shared; static dispatch_once_t once; dispatch_once(&once, ^{ shared = [self new]; }); return shared; }
- (BOOL)isRecording { return NO; }
- (void)startWithMetadata:(NSDictionary *)metadata { (void)metadata; }
- (void)startManuallyWithMetadata:(NSDictionary *)metadata { (void)metadata; }
- (void)stopWithReason:(PerfStopReason)reason { (void)reason; }
- (void)noteCrash {}
+ (NSString *)perfDirectory { return NSTemporaryDirectory(); }
+ (void)finalizeDanglingSessions {}
@end

NSString *WitchRedactSensitiveLogText(NSString *text) { return text ?: @""; }
BOOL WitchWriteSanitizedLogFile(NSString *srcPath, NSString *dstPath) { (void)srcPath; (void)dstPath; return NO; }

BOOL WitchRamDonorIsAvailable(void) { return NO; }
BOOL WitchRamDonorIsRunningInLiveContainer(void) { return NO; }
BOOL WitchRamDonorLiveContainerHelperSupportKnown(void) { return NO; }
BOOL WitchRamDonorLiveContainerHelperSupportEnabled(void) { return NO; }
BOOL WitchRamDonorPrepare(uint64_t bytes) { (void)bytes; return NO; }
void WitchRamDonorReleasePrepared(void) {}
BOOL WitchRamDonorOverlayAt(uintptr_t address, uint64_t length) { (void)address; (void)length; return NO; }
void WitchRamDonorKillDonors(void) {}
void WitchRamDonorSetKillAfterMapping(BOOL killAfterMapping) { (void)killAfterMapping; }
uint64_t WitchRamDonorPreparedBytes(void) { return 0; }
NSUInteger WitchRamDonorLiveCount(void) { return 0; }
BOOL WitchRamDonorHasPreparedMemory(void) { return NO; }
NSString *WitchRamDonorStatusText(void) { return @""; }
NSString *WitchRamDonorLastError(void) { return nil; }
void WitchRamDonorShutdown(void) {}
void WitchRamDonorInstallJVMBridge(void) {}
void WitchRamDonorArmHeap(uint64_t heapBytes, uint64_t maxMapBytes, NSInteger fallbackJetsamMB) {
    (void)heapBytes; (void)maxMapBytes; (void)fallbackJetsamMB;
}

NSInteger WitchDefaultNativeMemoryMB(void) { return 832; }
NSInteger WitchMaxHeapMBForNative(NSInteger nativeMB) { return MAX(384, (NSInteger)(4096 - nativeMB)); }
NSInteger WitchSafeHeapMBForNative(NSInteger nativeMB) { return WitchMaxHeapMBForNative(nativeMB); }
NSInteger WitchAutoHeapMBForNative(NSInteger nativeMB) { return MIN(2048, WitchMaxHeapMBForNative(nativeMB)); }
uint64_t WitchRamDonationPoolBytesForHeapMB(NSInteger heapMB) { (void)heapMB; return 0; }
WitchRamPlan WitchResolveRamPlan(void) {
    WitchRamPlan plan = {0};
    plan.physicalMB = 8192;
    plan.nativeMB = 832;
    plan.heapMB = 2048;
    plan.totalMB = plan.nativeMB + plan.heapMB;
    plan.safeHeapMB = 4096;
    plan.maxHeapMB = 4096;
    plan.autoHeap = YES;
    return plan;
}
void WitchStoreRamPlan(WitchRamPlan plan) { (void)plan; }
NSInteger WitchJetsamFootprintMB(void) { return 2048; }
void WitchSetJetsamLimitMB(NSInteger limitMB) { (void)limitMB; }

@interface WitchLogReporter : NSObject @end
@implementation WitchLogReporter @end

#define WITCH_STUB_CLASS(name) \
@interface name : NSObject @end \
@implementation name @end

WITCH_STUB_CLASS(WitchLogCheckpoint)
WITCH_STUB_CLASS(WitchLogFileInfo)
WITCH_STUB_CLASS(WitchLogIndexer)
WITCH_STUB_CLASS(WitchLogReader)
WITCH_STUB_CLASS(WitchLogSnapshotter)

WITCH_STUB_CLASS(WitchAIService)
WITCH_STUB_CLASS(WitchPluginInstallOptions)
WITCH_STUB_CLASS(WitchPluginRiskReport)
WITCH_STUB_CLASS(WitchPluginSandboxReport)
WITCH_STUB_CLASS(WitchPluginUpdateService)
WITCH_STUB_CLASS(WitchPluginVersion)
WITCH_STUB_CLASS(CustomControlsViewController)
WITCH_STUB_CLASS(JavaGUIViewController)
WITCH_STUB_CLASS(ProfileInstalledItemsViewController)
WITCH_STUB_CLASS(DependencyDownloadViewController)
WITCH_STUB_CLASS(TelexInput)
WITCH_STUB_CLASS(ZinkConfig)
WITCH_STUB_CLASS(SimpleFPEConfig)
WITCH_STUB_CLASS(UZKArchive)
WITCH_STUB_CLASS(RomajiConverter)
WITCH_STUB_CLASS(TelexComposer)

@interface WitchPluginManager : NSObject
+ (instancetype)shared;
+ (void)reload;
@end
@implementation WitchPluginManager
+ (instancetype)shared { return nil; }
+ (void)reload {}
@end

@interface WitchPluginTheme : NSObject
+ (void)reload;
+ (UIColor *)colorForKey:(NSString *)key dark:(BOOL)dark;
@end
@implementation WitchPluginTheme
+ (void)reload {}
+ (UIColor *)colorForKey:(NSString *)key dark:(BOOL)dark { (void)key; (void)dark; return nil; }
@end

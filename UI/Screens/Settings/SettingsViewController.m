#import "SettingsViewController.h"
#import "MainCoordinator.h"
#import "AmethystGlassControl.h"
#import "AmethystFloatingKeyboard.h"
#import "ThemeManager.h"
#import "LauncherPreferences.h"
#import "LauncherLogoManager.h"
#import "utils.h"
#import "HapticManager.h"
#import "ios_uikit_bridge.h"
#import "CurseForgeService.h"
#import "CreditsService.h"
#import "config.h"
#import "CustomControlsViewController.h"
#import "AmethystBlurView.h"
#import "UIView+LiquidGlass.h"
#import "UIButton+AmethystGlass.h"
#import "AppSheet.h"
#import "DebugServer.h"
#import "FontManager.h"
#import "UILabel+AmethystMarquee.h"
#import "system_monitor.h"
#import "RamDonor/WitchRamDonor.h"
#import "RamDonor/WitchRamBudget.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>


static NSArray<NSString *> *WitchSplashVideoExtensions(void) {
    return @[@"mp4", @"mov", @"m4v"];
}

static NSArray<NSString *> *WitchSplashImageExtensions(void) {
    return @[@"png", @"jpg", @"jpeg", @"heic"];
}

static NSArray<NSString *> *WitchSplashAllowedExtensions(void) {
    return [WitchSplashVideoExtensions() arrayByAddingObjectsFromArray:WitchSplashImageExtensions()];
}

static NSString *WitchSplashDirectoryPath(void) {
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [documents stringByAppendingPathComponent:@"Splash"];
}

static NSString *WitchSplashMediaKindInDirectory(NSString *directory) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:nil];
    if (![names isKindOfClass:[NSArray class]]) return nil;
    BOOL video = NO, image = NO;
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        NSString *ext = name.pathExtension.lowercaseString;
        if ([WitchSplashVideoExtensions() containsObject:ext]) video = YES;
        if ([WitchSplashImageExtensions() containsObject:ext]) image = YES;
    }
    if (video) return @"video";
    if (image) return @"image";
    return nil;
}

static NSString *WitchSplashBundleMediaKind(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    for (NSString *ext in WitchSplashVideoExtensions()) {
        if ([bundle pathForResource:@"splash" ofType:ext inDirectory:@"Splash"].length > 0) return @"video";
    }
    for (NSString *ext in WitchSplashImageExtensions()) {
        if ([bundle pathForResource:@"splash" ofType:ext inDirectory:@"Splash"].length > 0) return @"image";
    }
    return nil;
}

// Preferences whose slider is shown in percent while the preference itself
// holds a factor (0.25..1.0 etc). Without the conversion the slider wrote
// e.g. 70 into the preference and the launcher clamped it back to the
// default - the FidelityFX render scale could never be changed.
static BOOL isPercentPrefKey(NSString *key) {
    if (!key) return NO;
    return [key isEqualToString:@"fsr3.resolution_scale"]
        || [key isEqualToString:@"fsr3.sharpness"];
}

@interface SettingsViewController () <UITableViewDelegate, UITableViewDataSource, UIScrollViewDelegate, UIColorPickerViewControllerDelegate, UINavigationControllerDelegate, UIImagePickerControllerDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UISearchBarDelegate>
@property (nonatomic) BOOL importingFont;
@property (nonatomic) BOOL splashPicking;
@property (nonatomic) NSArray *sections;
@property (nonatomic) UIScrollView *tabBarScroll;
@property (nonatomic) UIView *tabBarGlassHost;
@property (nonatomic) NSLayoutConstraint *tabWidthConstraint;
@property (nonatomic) NSArray<NSLayoutConstraint *> *chromeConstraints;
@property (nonatomic) BOOL chromeIsPortrait;
@property (nonatomic) NSMutableArray *tabButtons;
@property (nonatomic) UIScrollView *pageScroll;
@property (nonatomic) NSMutableArray *pageTables;
@property (nonatomic) NSInteger currentPage;
@property (nonatomic) BOOL skipOffsetSync;
@property (nonatomic, copy) void (^pendingColorPickCallback)(UIColor *);
@property (nonatomic) AmethystBlurView *panelBlur;
// Search
@property (nonatomic, strong) UISearchBar *settingsSearchBar;
@property (nonatomic, strong) UITableView *searchResultsTable;
@property (nonatomic, strong) UIView *searchBackdrop;
@property (nonatomic, strong) NSArray *searchResults; // array of @{@"tab":title, @"tabIndex":@, @"item":dict, @"row":@}
@property (nonatomic) BOOL searchActive;
@end

@implementation SettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self buildSections];
    [self setup];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(creditsDidUpdate) name:CreditsDidUpdateNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadTables) name:LauncherLogoDidChangeNotification object:nil];
    [self updateColors];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Fallback for keyboard/VoiceOver adjustments that never send touch-up.
    [ThemeManager.shared applyUIScaleToAllWindows];
}

- (void)buildSections {
    NSArray *rendererOptions = [self getRendererOptions];

    NSArray *lwjglOptions = getLwjglVersionsWithAuto();
    NSMutableArray *lwjglItems = [NSMutableArray array];
    for (NSString *ver in lwjglOptions) {
        [lwjglItems addObject:ver];
    }

    NSArray *glVersions = @[@"0", @"3.0", @"3.1", @"3.2", @"3.3", @"4.0", @"4.1", @"4.2", @"4.3", @"4.4", @"4.5", @"4.6"];
    NSArray *zinkOptLevels = @[@"-1", @"0", @"1", @"2", @"3", @"4", @"5"];

    // Group header row (uses the plain "label" cell style).
    NSDictionary *(^header)(NSString *) = ^NSDictionary *(NSString *titleKey) {
        return @{@"type": @"label", @"label": localize(titleKey, nil)};
    };

    // Temperature is only offered when the device exposes a readable sensor.
    // Some iPhones publish no SoC die channel and no battery gauge; showing a
    // switch that can never produce a number would be a dead setting.
    BOOL tempAvailable = tm_temperature_available() != 0;
    NSMutableArray *widgetItems = [NSMutableArray arrayWithArray:@[
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_menu", nil), @"key": @"general.widget_menu"},
        header(@"settings.group.widget_layout"),
        @{@"type": @"picker", @"label": localize(@"preference.title.widget_design", nil), @"key": @"general.widget_design", @"default": @"sleek-compact", @"options": @[
            @{@"key": @"sleek-compact", @"name": localize(@"preference.title.widget_design.sleek_compact", nil)},
            @{@"key": @"simple-sleek", @"name": localize(@"preference.title.widget_design.simple_sleek", nil)},
            @{@"key": @"sleek", @"name": localize(@"preference.title.widget_design.sleek", nil)},
            @{@"key": @"sleek-meters", @"name": localize(@"preference.title.widget_design.sleek_meters", nil)},
            @{@"key": @"sleek-rings", @"name": localize(@"preference.title.widget_design.sleek_rings", nil)},
            @{@"key": @"sleek-side", @"name": localize(@"preference.title.widget_design.sleek_side", nil)},
            @{@"key": @"performance", @"name": localize(@"preference.title.widget_design.performance", nil)},
            @{@"key": @"minibar", @"name": localize(@"preference.title.widget_design.minibar", nil)},
            @{@"key": @"island", @"name": localize(@"preference.title.widget_design.island", nil)},
            @{@"key": @"island-time", @"name": localize(@"preference.title.widget_design.island_time", nil)},
            @{@"key": @"card", @"name": localize(@"preference.title.widget_design.card", nil)},
            @{@"key": @"notch", @"name": localize(@"preference.title.widget_design.notch", nil)},
            @{@"key": @"tv-pill", @"name": localize(@"preference.title.widget_design.tv_pill", nil)},
            @{@"key": @"tv-line", @"name": localize(@"preference.title.widget_design.tv_line", nil)},
            @{@"key": @"tv-box", @"name": localize(@"preference.title.widget_design.tv_box", nil)},
            @{@"key": @"tv-side", @"name": localize(@"preference.title.widget_design.tv_side", nil)},
        ]},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_size", nil), @"key": @"general.widget_scale", @"min": @50, @"max": @200, @"suffix": @"%"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_bg_opacity", nil), @"key": @"general.widget_bg_opacity", @"min": @0, @"max": @80, @"suffix": @"%"},

        header(@"settings.group.widget_graph"),
        @{@"type": @"picker", @"label": localize(@"preference.title.widget_graph_style", nil), @"key": @"general.widget_graph_style", @"default": @"line", @"options": @[
            @{@"key": @"line", @"name": localize(@"preference.title.widget_graph_style.line", nil)},
            @{@"key": @"bars", @"name": localize(@"preference.title.widget_graph_style.bars", nil)},
            @{@"key": @"off", @"name": localize(@"preference.title.widget_graph_style.off", nil)},
        ]},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_window", nil), @"key": @"general.widget_window", @"min": @5, @"max": @120, @"suffix": @"s"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_low_window", nil), @"key": @"general.widget_low_window", @"min": @5, @"max": @120, @"suffix": @"s"},
        @{@"type": @"picker", @"label": localize(@"preference.title.widget_low_mode", nil), @"key": @"general.widget_low_mode", @"default": @"average", @"options": @[
            @{@"key": @"average", @"name": localize(@"preference.title.widget_low_mode.average", nil)},
            @{@"key": @"percentile", @"name": localize(@"preference.title.widget_low_mode.percentile", nil)},
        ]},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_target_fps", nil), @"key": @"general.widget_target_fps", @"min": @30, @"max": @240, @"suffix": @"fps"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_target", nil), @"key": @"general.widget_show_target"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_include_fg", nil), @"key": @"general.widget_include_fg"},

        header(@"settings.group.widget_thresholds"),
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_usage_warn", nil), @"key": @"general.widget_usage_warn", @"min": @1, @"max": @99, @"suffix": @"%"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_usage_critical", nil), @"key": @"general.widget_usage_critical", @"min": @2, @"max": @100, @"suffix": @"%"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_fps_warn", nil), @"key": @"general.widget_fps_warn", @"min": @2, @"max": @240, @"suffix": @"fps"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_fps_critical", nil), @"key": @"general.widget_fps_critical", @"min": @1, @"max": @239, @"suffix": @"fps"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_soc_temp_warn", nil), @"key": @"general.widget_soc_temp_warn", @"min": @20, @"max": @120, @"suffix": @"°C"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_soc_temp_critical", nil), @"key": @"general.widget_soc_temp_critical", @"min": @21, @"max": @125, @"suffix": @"°C"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_batt_temp_warn", nil), @"key": @"general.widget_batt_temp_warn", @"min": @20, @"max": @80, @"suffix": @"°C"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_batt_temp_critical", nil), @"key": @"general.widget_batt_temp_critical", @"min": @21, @"max": @85, @"suffix": @"°C"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_batt_warn", nil), @"key": @"general.widget_batt_warn", @"min": @1, @"max": @99, @"suffix": @"%"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_batt_critical", nil), @"key": @"general.widget_batt_critical", @"min": @0, @"max": @98, @"suffix": @"%"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_ping_good", nil), @"key": @"general.widget_ping_good", @"min": @1, @"max": @1000, @"suffix": @"ms"},
        @{@"type": @"slider", @"label": localize(@"preference.title.widget_ping_warn", nil), @"key": @"general.widget_ping_warn", @"min": @2, @"max": @2000, @"suffix": @"ms"},

        header(@"settings.group.widget_metrics"),
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_fps", nil), @"key": @"general.widget_show_fps"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_low1", nil), @"key": @"general.widget_show_low1"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_low01", nil), @"key": @"general.widget_show_low01"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_frametime", nil), @"key": @"general.widget_show_frametime"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_fps_graph", nil), @"key": @"general.widget_show_fps_graph"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_fgfps", nil), @"key": @"general.widget_show_fgfps"},
        @{@"type": @"picker", @"label": localize(@"preference.title.widget_ram_style", nil), @"key": @"general.widget_ram_style", @"default": @"none", @"options": @[
            @{@"key": @"none", @"name": localize(@"preference.title.widget_ram_style.none", nil)},
            @{@"key": @"text", @"name": localize(@"preference.title.widget_ram_style.text", nil)},
            @{@"key": @"bar", @"name": localize(@"preference.title.widget_ram_style.bar", nil)},
        ]},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_cpu", nil), @"key": @"general.widget_show_cpu"},
        @{@"type": @"picker", @"label": localize(@"preference.title.widget_cpu_style", nil), @"key": @"general.widget_cpu_style", @"default": @"percent", @"options": @[
            @{@"key": @"bars", @"name": localize(@"preference.title.widget_cpu_style.bars", nil)},
            @{@"key": @"percent", @"name": localize(@"preference.title.widget_cpu_style.percent", nil)},
            @{@"key": @"ring", @"name": localize(@"preference.title.widget_cpu_style.ring", nil)},
        ]},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_cores", nil), @"key": @"general.widget_show_cores"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_gpu", nil), @"key": @"general.widget_show_gpu"},
    ]];
    if (tempAvailable) {
        [widgetItems addObject:@{@"type": @"switch", @"label": localize(@"preference.title.widget_show_temp", nil), @"key": @"general.widget_show_temp"}];
        [widgetItems addObject:@{@"type": @"picker", @"label": localize(@"preference.title.widget_temp_unit", nil), @"key": @"general.widget_temp_unit", @"default": @"c", @"options": @[
            @{@"key": @"c", @"name": localize(@"preference.title.widget_temp_unit.c", nil)},
            @{@"key": @"f", @"name": localize(@"preference.title.widget_temp_unit.f", nil)},
        ]}];
        [widgetItems addObject:header(@"settings.group.widget_temp_hint")];
    }
    [widgetItems addObjectsFromArray:@[
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_batt", nil), @"key": @"general.widget_show_batt"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_thermal", nil), @"key": @"general.widget_show_thermal"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_clock", nil), @"key": @"general.widget_show_clock"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_lowpower", nil), @"key": @"general.widget_show_lowpower"},
        header(@"settings.group.widget_network"),
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_ping", nil), @"key": @"general.widget_show_ping"},
        @{@"type": @"text", @"label": localize(@"preference.title.widget_ping_target", nil), @"key": @"general.widget_ping_target", @"placeholder": @"1.1.1.1:443"},
        @{@"type": @"switch", @"label": localize(@"preference.title.widget_show_network", nil), @"key": @"general.widget_show_network"},
    ]];

    _sections = @[
        @{@"title": localize(@"General", nil), @"items": @[
            @{@"type": @"picker", @"label": localize(@"preference.title.language", nil), @"key": @"launcher.language", @"options": [self languageOptions], @"default": @"auto"},
            @{@"type": @"picker", @"label": localize(@"preference.title.theme", nil), @"key": @"launcher.theme", @"options": @[
                @{@"key": @"System", @"name": localize(@"theme.system", nil)},
                @{@"key": @"Dark", @"name": localize(@"theme.dark", nil)},
                @{@"key": @"Light", @"name": localize(@"theme.light", nil)},
            ], @"default": @"System"},
            @{@"type": @"picker", @"label": localize(@"preference.title.launcher_logo", nil), @"key": @"launcher.logo_style", @"options": @[
                @{@"key": LauncherLogoStyleMinimal, @"name": localize(@"logo.minimal", nil)},
                @{@"key": LauncherLogoStyleClassic, @"name": localize(@"logo.classic", nil)},
            ], @"default": LauncherLogoStyleMinimal, @"preview": @YES},
            @{@"type": @"switch", @"label": localize(@"preference.title.auto_hide_launching", nil), @"key": @"general.auto_hide_launching"},
            @{@"type": @"picker", @"label": localize(@"preference.title.screen_orientation", nil), @"key": @"general.orientation_lock", @"options": @[
                @{@"key": @"off", @"name": localize(@"orientation.off", nil)},
                @{@"key": @"portrait", @"name": localize(@"orientation.portrait", nil)},
                @{@"key": @"landscape", @"name": localize(@"orientation.landscape", nil)},
            ], @"default": @"off"},
            @{@"type": @"navigate", @"label": localize(@"preference.title.game_directory", nil), @"vc": @"LauncherPrefGameDirViewController"},
            @{@"type": @"navigate", @"label": localize(@"preference.title.manage_runtime", nil) , @"vc": @"LauncherPrefManageJREViewController"},
            @{@"type": @"navigate", @"label": localize(@"settings.launcher_update", nil), @"vc": @"LauncherUpdateViewController"},
            @{@"type": @"navigate", @"label": localize(@"settings.runtime_download", nil), @"vc": @"RuntimeDownloadViewController"},
            @{@"type": @"navigate", @"label": localize(@"settings.storage", nil), @"vc": @"StorageManagerViewController"},
            @{@"type": @"navigate", @"label": localize(@"guide.title", nil), @"vc": @"WitchGuideViewController"},
            @{@"type": @"navigate", @"label": localize(@"legal.title", nil), @"vc": @"WitchLegalViewController"},
            @{@"type": @"navigate", @"label": localize(@"Backup & Restore", nil), @"vc": @"BackupSettingsViewController"},
            @{@"type": @"navigate", @"label": localize(@"Plugins", nil), @"vc": @"PluginsViewController"},
            @{@"type": @"navigate", @"label": localize(@"perf.title", nil), @"vc": @"PerfSettingsViewController"},
            @{@"type": @"navigate", @"label": localize(@"f3.title", nil), @"vc": @"F3SettingsViewController"},
            @{@"type": @"picker", @"label": localize(@"launcher_update.channel.title", nil), @"key": @"launcher.update_channel", @"options": @[
                @{@"key": @"0", @"name": localize(@"launcher_update.channel.auto", nil)},
                @{@"key": @"1", @"name": @"Beta (pre-release)"},
                @{@"key": @"2", @"name": localize(@"launcher_update.channel.stable", nil)},
            ], @"default": @"0"},
            @{@"type": @"switch", @"label": localize(@"launcher_update.auto_check", nil), @"key": @"witch.update_auto_check"},
        ]},
        @{@"title": localize(@"Game", nil), @"items": @[
            header(@"settings.group.display"),
            @{@"type": @"picker", @"label": localize(@"preference.title.renderer", nil), @"key": @"video.renderer", @"options": rendererOptions, @"default": @"auto"},
            @{@"type": @"picker", @"label": localize(@"preference.title.angle_backend", nil), @"key": @"video.angle_backend", @"options": @[
                @{@"key": @"metal", @"name": localize(@"preference.title.angle_backend.metal", nil)},
                @{@"key": @"vulkan", @"name": localize(@"preference.title.angle_backend.vulkan", nil)},
            ], @"default": @"metal"},
            @{@"type": @"picker", @"label": localize(@"preference.title.graphics_backend_forcing", nil), @"key": @"video.graphics_backend_forcing", @"options": @[
                @{@"key": @"auto", @"name": localize(@"preference.gbf.auto", nil)},
                @{@"key": @"vulkan", @"name": localize(@"preference.gbf.vulkan", nil)},
                @{@"key": @"opengl", @"name": localize(@"preference.gbf.opengl", nil)},
                @{@"key": @"none", @"name": localize(@"preference.gbf.none", nil)},
            ], @"default": @"auto"},
            @{@"type": @"slider", @"label": localize(@"preference.title.resolution", nil), @"key": @"video.resolution", @"min": @25, @"max": @150, @"suffix": @"%"},
            @{@"type": @"switch", @"label": localize(@"preference.title.vsync", nil), @"key": @"video.vsync"},
            @{@"type": @"picker", @"label": localize(@"preference.title.max_framerate", nil), @"key": @"video.max_framerate", @"default": @"0", @"options": @[
                @{@"key": @"0", @"name": localize(@"orientation.off", nil)},
                @{@"key": @"30", @"name": @"30"},
                @{@"key": @"60", @"name": @"60"},
                @{@"key": @"90", @"name": @"90"},
                @{@"key": @"120", @"name": @"120"},
                @{@"key": @"144", @"name": @"144"},
                @{@"key": @"240", @"name": @"240"},
                @{@"key": @"260", @"name": @"260"},
            ]},
            @{@"type": @"switch", @"label": localize(@"preference.title.uncapped", nil), @"key": @"video.uncapped"},
            @{@"type": @"switch", @"label": localize(@"preference.title.performance_hud", nil), @"key": @"video.performance_hud"},
            @{@"type": @"switch", @"label": localize(@"preference.title.fullscreen_airplay", nil), @"key": @"video.fullscreen_airplay"},
            @{@"type": @"navigate", @"label": localize(@"jit.title", nil), @"vc": @"WitchJITSettingsViewController"},
            header(@"settings.group.java"),
            @{@"type": @"picker", @"label": localize(@"preference.title.lwjgl_version", nil), @"key": @"java.lwjgl_version", @"options": lwjglItems, @"default": @"(auto)"},
            @{@"type": @"slider", @"label": localize(@"preference.title.heap_memory", nil), @"key": @"java.heap_memory", @"min": @384, @"max": @(WitchMaxHeapMBForNative(WitchDefaultNativeMemoryMB())), @"suffix": @"MB"},
            @{@"type": @"slider", @"label": localize(@"preference.title.native_memory", nil), @"key": @"java.native_memory", @"min": @704, @"max": @(MAX((NSInteger)704, (NSInteger)((NSProcessInfo.processInfo.physicalMemory / 1048576) * 0.35))), @"suffix": @"MB"},
            @{@"type": @"slider", @"label": localize(@"preference.title.total_memory", nil), @"key": @"java.allocated_memory", @"min": @1088, @"max": @((NSInteger)((NSProcessInfo.processInfo.physicalMemory / 1048576) * 0.90)), @"suffix": @"MB", @"readonly": @YES},
            @{@"type": @"switch", @"label": localize(@"preference.title.auto_ram", nil), @"key": @"java.auto_ram"},
            @{@"type": @"switch", @"label": localize(@"preference.title.ram_never_warn", nil), @"key": @"warnings.ram_never_warn"},
            @{@"type": @"switch", @"label": localize(@"preference.title.code_cache_auto", nil), @"key": @"java.code_cache_auto"},
            @{@"type": @"slider", @"label": localize(@"preference.title.code_cache", nil), @"key": @"java.code_cache_size", @"min": @32, @"max": @512, @"suffix": @"MB"},
            @{@"type": @"text", @"label": localize(@"preference.title.java_args", nil), @"key": @"java.java_args", @"placeholder": @"-Xmx2G -Xms512M"},
            @{@"type": @"text", @"label": localize(@"preference.title.env_variables", nil), @"key": @"java.env_variables", @"placeholder": @"VAR=value"},
            header(@"settings.group.game_opts"),
            @{@"type": @"switch", @"label": localize(@"preference.title.check_sha", nil), @"key": @"general.check_sha"},
            @{@"type": @"switch", @"label": localize(@"preference.title.cosmetica", nil), @"key": @"general.cosmetica"},
        ]},
        @{@"title": localize(@"Controls", nil), @"items": @[
            header(@"settings.group.mouse"),
            @{@"type": @"switch", @"label": localize(@"preference.title.virtmouse_enable", nil), @"key": @"control.virtmouse_enable"},
            @{@"type": @"slider", @"label": localize(@"preference.title.mouse_scale", nil), @"key": @"control.mouse_scale", @"min": @30, @"max": @500, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"preference.title.mouse_speed", nil), @"key": @"control.mouse_speed", @"min": @10, @"max": @300, @"suffix": @"%"},
            header(@"settings.group.touch"),
            @{@"type": @"slider", @"label": localize(@"preference.title.camera_sensitivity", nil), @"key": @"control.camera_sensitivity", @"min": @10, @"max": @300, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"preference.title.button_scale", nil), @"key": @"control.button_scale", @"min": @30, @"max": @200, @"suffix": @"%"},
            @{@"type": @"switch", @"label": localize(@"preference.title.slideable_hotbar", nil), @"key": @"control.slideable_hotbar"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gesture_mouse", nil), @"key": @"control.gesture_mouse"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gesture_hotbar", nil), @"key": @"control.gesture_hotbar"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gesture_hold", nil), @"key": @"control.gesture_hold"},
            @{@"type": @"switch", @"label": localize(@"preference.title.doubletap_offhand", nil), @"key": @"control.doubletap_offhand"},
            @{@"type": @"slider", @"label": localize(@"preference.title.press_duration", nil), @"key": @"control.press_duration", @"min": @100, @"max": @1000, @"suffix": @"ms"},
            @{@"type": @"switch", @"label": localize(@"preference.title.show_taps", nil), @"key": @"control.show_taps"},
            @{@"type": @"picker", @"label": localize(@"preference.title.show_taps_style", nil), @"key": @"control.show_taps_style", @"default": @"dot", @"options": @[
                @{@"key": @"dot", @"name": localize(@"preference.show_taps_style.dot", nil)},
                @{@"key": @"ring", @"name": localize(@"preference.show_taps_style.ring", nil)},
                @{@"key": @"crosshair", @"name": localize(@"preference.show_taps_style.crosshair", nil)},
                @{@"key": @"ripple", @"name": localize(@"preference.show_taps_style.ripple", nil)},
                @{@"key": @"glow", @"name": localize(@"preference.show_taps_style.glow", nil)},
            ]},
            @{@"type": @"switch", @"label": localize(@"preference.title.recording_hide", nil), @"key": @"control.recording_hide"},
            @{@"type": @"switch", @"label": localize(@"preference.title.disable_haptics", nil), @"key": @"control.disable_haptics"},
            header(@"settings.group.keyboard"),
            @{@"type": @"switch", @"label": localize(@"preference.title.keyboard_editing_toolbar", nil), @"key": @"control.keyboard_editing_toolbar"},
            @{@"type": @"picker", @"label": localize(@"preference.title.keyboard_input_mode", nil), @"key": @"control.keyboard_input_mode", @"options": @[
                @{@"key": @"auto", @"name": localize(@"preference.keyboard_input_mode.auto", nil)},
                @{@"key": @"vi", @"name": localize(@"preference.keyboard_input_mode.vi", nil)},
                @{@"key": @"en", @"name": localize(@"preference.keyboard_input_mode.en", nil)},
            ], @"default": @"auto"},
            @{@"type": @"switch", @"label": localize(@"preference.title.two_finger_keyboard", nil), @"key": @"control.two_finger_keyboard"},
            @{@"type": @"switch", @"label": localize(@"preference.title.floating_keyboard", nil), @"key": @"control.floating_keyboard"},
            header(@"settings.group.gyro"),
            @{@"type": @"switch", @"label": localize(@"preference.title.gyroscope_enable", nil), @"key": @"control.gyroscope_enable"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gyroscope_invert_x_axis", nil), @"key": @"control.gyroscope_invert_x_axis"},
            @{@"type": @"slider", @"label": localize(@"preference.title.gyroscope_sensitivity", nil), @"key": @"control.gyroscope_sensitivity", @"min": @10, @"max": @300, @"suffix": @"%"},
            header(@"settings.group.gamepad"),
            @{@"type": @"picker", @"label": localize(@"preference.title.default_gamepad_ctrl", nil), @"key": @"control.controller_type", @"options": @[@"none", @"mfi", @"ps4", @"ps5", @"xbox"], @"default": @"none"},
            @{@"type": @"slider", @"label": localize(@"preference.title.gamepad_sensitivity", nil), @"key": @"control.gamepad_sensitivity", @"min": @10, @"max": @300, @"suffix": @"%"},
            @{@"type": @"switch", @"label": localize(@"preference.title.hardware_hide", nil), @"key": @"control.hardware_hide"},
            @{@"type": @"navigate", @"label": localize(@"Gamepad Layout", nil), @"vc": @"LauncherPrefContCfgViewController"},
            header(@"settings.group.cursor"),
            @{@"type": @"navigate", @"label": localize(@"Cursor Settings", nil), @"vc": @"CursorSettingsViewController"},
            @{@"type": @"navigate", @"label": localize(@"Edit Controls Layout", nil), @"vc": @"CustomControlsViewController"},
        ]},
        @{@"title": localize(@"Widget", nil), @"items": widgetItems},
        @{@"title": localize(@"Graphics", nil), @"items": @[
            header(@"settings.group.graphics_hint"),
            header(@"settings.group.moltenvk"),
            @{@"type": @"picker", @"label": localize(@"preference.title.moltenvk_version", nil), @"key": @"video.moltenvk_version", @"options": @[@"1.2", @"1.4"], @"default": @"1.4"},
            header(@"settings.group.mobileglues"),
            @{@"type": @"picker", @"label": localize(@"preference.title.mobileglues_backend", nil), @"key": @"mobileglues.angle_backend", @"options": @[
                @{@"key": @"tgles", @"name": @"TGLES"},
                @{@"key": @"metal", @"name": @"ANGLE Metal"},
                @{@"key": @"vulkan", @"name": @"ANGLE Vulkan"},
            ], @"default": @"vulkan"},
            @{@"type": @"picker", @"label": localize(@"preference.title.enable_no_error", nil), @"key": @"mobileglues.enable_no_error", @"options": @[@"0", @"1", @"2"], @"default": @"2"},
            @{@"type": @"switch", @"label": localize(@"preference.title.enable_ext_timer_query", nil), @"key": @"mobileglues.enable_ext_timer_query"},
            @{@"type": @"switch", @"label": localize(@"preference.title.enable_ext_compute_shader", nil), @"key": @"mobileglues.enable_ext_compute_shader"},
            @{@"type": @"switch", @"label": localize(@"preference.title.enable_ext_direct_state_access", nil), @"key": @"mobileglues.enable_ext_direct_state_access"},
            @{@"type": @"switch", @"label": localize(@"preference.title.enable_ext_gl43", nil), @"key": @"mobileglues.enable_ext_gl43"},
            @{@"type": @"slider", @"label": localize(@"preference.title.max_glsl_cache_size", nil), @"key": @"mobileglues.max_glsl_cache_size", @"min": @8, @"max": @512, @"suffix": @"MB"},
            @{@"type": @"picker", @"label": localize(@"preference.title.multidraw_mode", nil), @"key": @"mobileglues.multidraw_mode", @"options": @[@"0", @"1", @"2", @"3"], @"default": @"0"},
            @{@"type": @"switch", @"label": localize(@"preference.title.angle_depth_clear_fix_mode", nil), @"key": @"mobileglues.angle_depth_clear_fix_mode"},
            @{@"type": @"picker", @"label": localize(@"preference.title.custom_gl_version", nil), @"key": @"mobileglues.custom_gl_version", @"options": glVersions, @"default": @"0"},
            @{@"type": @"picker", @"label": localize(@"preference.title.fsr1_setting", nil), @"key": @"mobileglues.fsr1_setting", @"options": @[@"0", @"1", @"2", @"3", @"4", @"5"], @"default": @"0"},
            header(@"settings.group.fsr"),
            @{@"type": @"picker", @"label": localize(@"preference.title.fsr3_upscaler", nil), @"key": @"fsr3.upscaler", @"default": @"0", @"options": @[
                @{@"key": @"0", @"name": localize(@"preference.title.fsr3_upscaler.off", nil)},
                @{@"key": @"1", @"name": localize(@"preference.title.fsr3_upscaler.fsr1", nil)},
                @{@"key": @"2", @"name": localize(@"preference.title.fsr3_upscaler.fsr2", nil)},
                @{@"key": @"3", @"name": localize(@"preference.title.fsr3_upscaler.fsr3", nil)},
            ]},
            @{@"type": @"slider", @"label": localize(@"preference.title.fsr3_resolution_scale", nil), @"key": @"fsr3.resolution_scale", @"min": @25, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"preference.title.fsr3_sharpness", nil), @"key": @"fsr3.sharpness", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"switch", @"label": localize(@"preference.title.fsr3_jitter", nil), @"key": @"fsr3.jitter"},
            header(@"settings.group.fsr_hint"),
            header(@"settings.group.fg"),
            @{@"type": @"switch", @"label": localize(@"preference.title.fsr3_framegen", nil), @"key": @"fsr3.framegen"},
            @{@"type": @"picker", @"label": localize(@"preference.title.fsr3_framegen_multiplier", nil), @"key": @"fsr3.framegen_multiplier", @"default": @"2", @"options": @[
                @{@"key": @"2", @"name": @"x2"},
                @{@"key": @"3", @"name": @"x3"},
                @{@"key": @"4", @"name": @"x4"},
                @{@"key": @"6", @"name": @"x6"},
            ]},
            @{@"type": @"picker", @"label": localize(@"preference.title.fsr3_probe", nil), @"key": @"fsr3.probe", @"default": @"0", @"options": @[
                @{@"key": @"0", @"name": localize(@"preference.title.fsr3_probe.ref", nil)},
                @{@"key": @"2", @"name": localize(@"preference.title.fsr3_probe.of_every_frame", nil)},
                @{@"key": @"1", @"name": localize(@"preference.title.fsr3_probe.of_off", nil)},
                @{@"key": @"4", @"name": localize(@"preference.title.fsr3_probe.no_fi", nil)},
                @{@"key": @"8", @"name": localize(@"preference.title.fsr3_probe.no_present", nil)},
                @{@"key": @"12", @"name": localize(@"preference.title.fsr3_probe.bypass", nil)},
                @{@"key": @"16", @"name": localize(@"preference.title.fsr3_probe.of_only", nil)},
            ]},
            header(@"settings.group.fg_hint"),
            header(@"settings.group.ltw"),
            @{@"type": @"picker", @"label": localize(@"preference.title.ltw_angle_backend", nil), @"key": @"video.ltw_angle_backend", @"options": @[@"metal", @"vulkan"], @"default": @"vulkan"},
            header(@"settings.group.zink"),
            @{@"type": @"picker", @"label": localize(@"preference.title.zink_mesa_version", nil), @"key": @"zink.mesa_version", @"options": @[@"25.0.7", @"26.2.2"], @"default": @"25.0.7"},
            @{@"type": @"picker", @"label": localize(@"preference.title.optimization_level", nil), @"key": @"zink.optimization_level", @"options": zinkOptLevels, @"default": @"-1"},
            @{@"type": @"picker", @"label": localize(@"preference.title.zink_gl_override", nil), @"key": @"zink.gl_override", @"options": @[@"0", @"3.3", @"4.0", @"4.1", @"4.3", @"4.6"], @"default": @"0"},
            @{@"type": @"switch", @"label": localize(@"preference.title.zink_enable_gl_thread", nil), @"key": @"zink.enable_gl_thread"},
            @{@"type": @"slider", @"label": localize(@"preference.title.zink_glsl_cache_size", nil), @"key": @"zink.glsl_cache_size", @"min": @8, @"max": @512, @"suffix": @"MB"},
            @{@"type": @"picker", @"label": localize(@"preference.title.zink_api_features", nil), @"key": @"zink.api_features", @"options": @[@"0", @"1", @"2", @"3"], @"default": @"3"},
            header(@"settings.group.mobilegl"),
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_backend_type", nil), @"key": @"mobilegl.backend_type", @"options": @[@"DirectVulkan", @"DirectGLES"], @"default": @"DirectVulkan"},
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_angle_backend", nil), @"key": @"mobilegl.angle_backend", @"options": @[@"tgles", @"vulkan"], @"default": @"tgles"},
            @{@"type": @"switch", @"label": localize(@"preference.title.mobilegl_disable_timer_query", nil), @"key": @"mobilegl.disable_timer_query"},
            @{@"type": @"switch", @"label": localize(@"preference.title.mobilegl_disable_subgroup", nil), @"key": @"mobilegl.disable_subgroup"},
            @{@"type": @"switch", @"label": localize(@"preference.title.mobilegl_advertise_fp64", nil), @"key": @"mobilegl.advertise_fp64"},
            @{@"type": @"slider", @"label": localize(@"preference.title.mobilegl_frames_in_flight", nil), @"key": @"mobilegl.frames_in_flight", @"min": @1, @"max": @8, @"suffix": @""},
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_vma_block_size", nil), @"key": @"mobilegl.vma_block_size", @"options": @[
                @{@"key": @"8", @"name": @"8 MB"},
                @{@"key": @"16", @"name": @"16 MB"},
                @{@"key": @"32", @"name": @"32 MB"},
                @{@"key": @"64", @"name": @"64 MB"},
                @{@"key": @"128", @"name": @"128 MB"},
                @{@"key": @"256", @"name": @"256 MB"}
            ], @"default": @"32"},
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_large_buffer_adopt_size", nil), @"key": @"mobilegl.large_buffer_adopt_size", @"options": @[
                @{@"key": @"1", @"name": @"1 MB"},
                @{@"key": @"2", @"name": @"2 MB"},
                @{@"key": @"4", @"name": @"4 MB"},
                @{@"key": @"8", @"name": @"8 MB"},
                @{@"key": @"16", @"name": @"16 MB"},
                @{@"key": @"32", @"name": @"32 MB"}
            ], @"default": @"4"},
            @{@"type": @"switch", @"label": localize(@"preference.title.mobilegl_coherent_as_flush", nil), @"key": @"mobilegl.coherent_as_flush"},
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_async_shader_compile", nil), @"key": @"mobilegl.async_shader_compile", @"options": @[@"0", @"1", @"2"], @"default": @"0"},
            @{@"type": @"picker", @"label": localize(@"preference.title.mobilegl_shader_cache", nil), @"key": @"mobilegl.shader_cache", @"options": @[@"0", @"1", @"2"], @"default": @"0"},
            @{@"type": @"switch", @"label": localize(@"preference.title.mobilegl_r11g11b10f_fallback", nil), @"key": @"mobilegl.r11g11b10f_fallback"},
            header(@"settings.group.tglmt"),
            @{@"type": @"switch", @"label": localize(@"preference.title.tglmt_diag", nil), @"key": @"tglmt.diag"},
            @{@"type": @"slider", @"label": localize(@"preference.title.tglmt_frames_in_flight", nil), @"key": @"tglmt.frames_in_flight", @"min": @1, @"max": @8, @"suffix": @""},
            @{@"type": @"slider", @"label": localize(@"preference.title.tglmt_buf_pool_slots", nil), @"key": @"tglmt.buf_pool_slots", @"min": @1, @"max": @8, @"suffix": @""},
            @{@"type": @"slider", @"label": localize(@"preference.title.tglmt_pool_mb", nil), @"key": @"tglmt.pool_mb", @"min": @32, @"max": @512, @"suffix": @"MB"},
            header(@"settings.group.gl4metal"),
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_classic_metal", nil), @"key": @"gl4metal.disable_metal4"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_diagnostics", nil), @"key": @"gl4metal.diagnostics"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_dump_shaders", nil), @"key": @"gl4metal.dump_shaders"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_metal4", nil), @"key": @"gl4metal.trace_metal4"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_memory", nil), @"key": @"gl4metal.trace_memory"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_buffer_uploads", nil), @"key": @"gl4metal.trace_buffer_uploads"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_render_passes", nil), @"key": @"gl4metal.trace_render_passes"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_render_pass_details", nil), @"key": @"gl4metal.trace_render_pass_details"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_render_pass_transitions", nil), @"key": @"gl4metal.trace_render_pass_transitions"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_draw_buffers", nil), @"key": @"gl4metal.trace_draw_buffers"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_draw_labels", nil), @"key": @"gl4metal.trace_draw_labels"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_texture_copies", nil), @"key": @"gl4metal.trace_texture_copies"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_texture_swizzle", nil), @"key": @"gl4metal.trace_texture_swizzle"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_fbo_map", nil), @"key": @"gl4metal.trace_fbo_map"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_validate_vertex_fetch", nil), @"key": @"gl4metal.validate_vertex_fetch"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_vertex_bindings", nil), @"key": @"gl4metal.trace_vertex_bindings"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_vertex_fetch", nil), @"key": @"gl4metal.trace_vertex_fetch"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_vertex_samplers", nil), @"key": @"gl4metal.trace_vertex_samplers"},
            @{@"type": @"switch", @"label": localize(@"preference.title.gl4metal_trace_fragment_samplers", nil), @"key": @"gl4metal.trace_fragment_samplers"},
        ]},
        @{@"title": @"SimpleFPE", @"items": @[
            @{@"type": @"switch", @"label": @"SimpleFPEWrapper (fixed-function GL)", @"key": @"simplefpe.enabled"},
            header(@"Global default; each profile can override it. Works with MobileGL, MobileGlues, ANGLE/TinyANGLE, LTW, and Mesa EGL. Requires iOS 16.3 or newer."),
        ]},
        @{@"title": localize(@"Network", nil), @"items": @[
            header(@"settings.group.witch"),
            @{@"type": @"switch", @"label": localize(@"preference.title.witch_enabled", nil), @"key": @"witch.server_enabled", @"default": @YES},
            @{@"type": @"text", @"label": localize(@"preference.title.witch_base_url", nil), @"key": @"witch.proxy_base_url", @"placeholder": localize(@"preference.detail.witch_base_url", nil)},
            @{@"type": @"text", @"label": localize(@"preference.title.witch_plugin_repo", nil), @"key": @"witch.plugins.repo", @"placeholder": @"owner/repo"},
            @{@"type": @"text", @"label": localize(@"preference.title.witch_token", nil), @"key": @"witch.proxy_token", @"placeholder": @"Bearer token"},
            @{@"type": @"text", @"label": localize(@"preference.title.witch_hmac", nil), @"key": @"witch.proxy_hmac", @"placeholder": @"HMAC secret"},
            header(@"settings.group.curseforge"),
            @{@"type": @"picker", @"label": localize(@"preference.title.witch_cf_source", nil), @"key": @"witch.curseforge_source", @"options": @[
                @{@"key": @"server", @"name": localize(@"preference.option.server", nil)},
                @{@"key": @"own", @"name": localize(@"preference.option.own", nil)},
            ], @"default": @"server"},
            @{@"type": @"text", @"label": localize(@"preference.title.witch_cf_own_key", nil), @"key": @"witch.curseforge_own_key", @"placeholder": @"x-api-key (if own)"},
            header(@"settings.group.ai"),
            @{@"type": @"switch", @"label": localize(@"preference.title.ai_enabled", nil), @"key": @"witch.ai_enabled", @"default": @YES},
            @{@"type": @"picker", @"label": localize(@"preference.title.ai_source", nil), @"key": @"witch.ai_source", @"options": @[
                @{@"key": @"server", @"name": localize(@"preference.option.server", nil)},
                @{@"key": @"own", @"name": localize(@"preference.option.own", nil)},
            ], @"default": @"server"},
            @{@"type": @"text", @"label": localize(@"preference.title.ai_own_key", nil), @"key": @"witch.ai_own_key", @"placeholder": @"sk-..."},
            @{@"type": @"text", @"label": localize(@"preference.title.ai_own_base", nil), @"key": @"witch.ai_own_base", @"placeholder": @"https://api.openai.com/v1"},
            @{@"type": @"text", @"label": localize(@"preference.title.ai_own_model", nil), @"key": @"witch.ai_own_model", @"placeholder": @"gpt-4o-mini"},
            @{@"type": @"picker", @"label": localize(@"preference.title.ai_language", nil), @"key": @"witch.ai_language", @"options": @[
                @{@"key": @"auto", @"name": localize(@"preference.option.auto", nil)},
                @{@"key": @"vi", @"name": @"Tiếng Việt"},
                @{@"key": @"en", @"name": @"English"},
            ], @"default": @"auto"},
            header(@"settings.group.mic"),
            @{@"type": @"switch", @"label": localize(@"preference.title.allow_microphone", nil), @"key": @"video.allow_microphone"},
            @{@"type": @"picker", @"label": localize(@"preference.title.microphone_source", nil), @"key": @"video.microphone_source", @"options": @[@"auto", @"front", @"bottom", @"back"], @"default": @"auto"},
            @{@"type": @"switch", @"label": localize(@"preference.title.silence_other_audio", nil), @"key": @"video.silence_other_audio"},
        ]},
        @{@"title": localize(@"Appearance", nil), @"items": @[
            @{@"type": @"color", @"label": localize(@"appearance.accent_color", nil), @"key": @"amethyst_accent_color"},
            @{@"type": @"color", @"label": localize(@"appearance.text_color", nil), @"key": @"amethyst_text_color"},
            @{@"type": @"color", @"label": localize(@"appearance.secondary_text_color", nil), @"key": @"amethyst_secondary_text_color"},
            @{@"type": @"color", @"label": localize(@"appearance.background_color", nil), @"key": @"amethyst_bg_color"},
            @{@"type": @"color", @"label": localize(@"appearance.sidebar_color", nil), @"key": @"amethyst_sidebar_bg_color"},
            @{@"type": @"color", @"label": localize(@"appearance.top_bar_color", nil), @"key": @"amethyst_topbar_bg_color"},
            @{@"type": @"color", @"label": localize(@"appearance.right_panel_color", nil), @"key": @"amethyst_rightpanel_bg_color"},
            @{@"type": @"color", @"label": localize(@"appearance.content_card_color", nil), @"key": @"amethyst_card_bg_color"},
            @{@"type": @"image", @"label": localize(@"appearance.background", nil)},
            @{@"type": @"switch", @"label": localize(@"appearance.launch_splash", nil), @"key": @"appearance.launch_splash"},
            @{@"type": @"splash", @"label": localize(@"appearance.splash_background", nil)},
            @{@"type": @"slider", @"label": localize(@"appearance.splash_blur", nil), @"key": @"appearance.splash_blur", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"switch", @"label": localize(@"appearance.auto_scroll_text", nil), @"key": @"general.marquee_enabled"},
            @{@"type": @"switch", @"label": localize(@"preference.title.log_auto_scroll", nil), @"key": @"general.log_auto_scroll"},
            @{@"type": @"slider", @"label": localize(@"preference.title.log_scroll_speed", nil), @"key": @"general.log_scroll_speed", @"min": @25, @"max": @300, @"suffix": @"%"},
            @{@"type": @"font", @"label": localize(@"appearance.launcher_font", nil)},
            @{@"type": @"slider", @"label": localize(@"appearance.ui_scale", nil), @"key": @"amethyst_ui_scale", @"min": @50, @"max": @150, @"suffix": @"%"},
            @{@"type": @"label", @"label": localize(@"appearance.ui_scale_hint", nil)},
            @{@"type": @"slider", @"label": localize(@"appearance.ui_opacity", nil), @"key": @"amethyst_ui_opacity", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.card_opacity", nil), @"key": @"amethyst_card_opacity", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.background_blur", nil), @"key": @"amethyst_bg_blur", @"min": @0, @"max": @20, @"suffix": @""},
            @{@"type": @"slider", @"label": localize(@"appearance.ui_panels_blur", nil), @"key": @"amethyst_settings_blur", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.top_bar_blur", nil), @"key": @"amethyst_topbar_blur", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.left_bar_blur", nil), @"key": @"amethyst_sidebar_blur", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.right_panel_blur", nil), @"key": @"amethyst_rightpanel_blur", @"min": @0, @"max": @100, @"suffix": @"%"},
            @{@"type": @"slider", @"label": localize(@"appearance.bar_border_thickness", nil), @"key": @"amethyst_ui_border_width", @"min": @0, @"max": @4, @"suffix": @" pt"},
            @{@"type": @"switch", @"label": localize(@"appearance.ui_border", nil), @"key": @"amethyst_ui_border_enabled"},
            @{@"type": @"color", @"label": localize(@"appearance.border_color", nil), @"key": @"amethyst_ui_border_color"},
            @{@"type": @"slider", @"label": localize(@"appearance.border_radius", nil), @"key": @"amethyst_ui_border_radius", @"min": @0, @"max": @24, @"suffix": @" pt"},
            @{@"type": @"slider", @"label": localize(@"appearance.shell_gap", nil), @"key": @"amethyst_shell_gap", @"min": @0, @"max": @12, @"suffix": @" pt"},
            @{@"type": @"slider", @"label": localize(@"appearance.shell_inner_gap", nil), @"key": @"amethyst_shell_inner_gap", @"min": @0, @"max": @12, @"suffix": @" pt"},
            @{@"type": @"picker", @"label": localize(@"appearance.mainbar_portrait", nil), @"key": @"general.mainsidebar_portrait", @"default": @"bottom", @"options": @[@"left", @"right", @"bottom"]},
            @{@"type": @"picker", @"label": localize(@"appearance.mainbar_landscape", nil), @"key": @"general.mainsidebar_landscape", @"default": @"left", @"options": @[@"left", @"right", @"bottom"]},
            @{@"type": @"export", @"label": localize(@"appearance.export_theme", nil)},
            @{@"type": @"import", @"label": localize(@"appearance.import_theme", nil)},
            @{@"type": @"color", @"label": localize(@"appearance.reset", nil), @"key": @"amethyst_reset_appearance"},
        ]},
        @{@"title": localize(@"Developer", nil), @"items": @[
            header(@"settings.group.debug_opts"),
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_logging", nil), @"key": @"general.debug_logging"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_ipad_ui", nil), @"key": @"debug.debug_ipad_ui"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_skip_wait_jit", nil), @"key": @"debug.debug_skip_wait_jit"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_always_attached_jit", nil), @"key": @"debug.debug_always_attached_jit"},
            @{@"type": @"text", @"label": localize(@"preference.title.debug_mirror_mapped_code_cache", nil), @"key": @"debug.debug_mirror_mapped_code_cache", @"placeholder": @"-1"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_hide_home_indicator", nil), @"key": @"debug.debug_hide_home_indicator"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_auto_correction", nil), @"key": @"debug.debug_auto_correction"},
            @{@"type": @"switch", @"label": localize(@"preference.title.overlay_log_in_game", nil), @"key": @"general.overlay_log_in_game"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_render_log", nil), @"key": @"debug.debug_render_log"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_mem_sample_log", nil), @"key": @"debug.mem_sample_log"},
            header(@"settings.group.dev_server"),
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_server_enabled", nil), @"key": @"debug.debug_server_enabled"},
            @{@"type": @"text", @"label": localize(@"preference.title.debug_server_port", nil), @"key": @"debug.debug_server_port", @"placeholder": @"9090"},
            @{@"type": @"debug_token", @"label": localize(@"preference.title.debug_server_token", nil), @"key": @"debug.debug_server_token"},
            @{@"type": @"switch", @"label": localize(@"preference.title.debug_server_localhost_only", nil), @"key": @"debug.debug_server_localhost_only"},
        ]},
        @{@"title": localize(@"credits.title", nil), @"items": [self creditsItems]},
    ];


    NSUInteger appearanceIndex = NSNotFound;
    for (NSUInteger i = 0; i < _sections.count; i++) {
        if ([_sections[i][@"title"] isEqualToString:localize(@"Appearance", nil)]) {
            appearanceIndex = i;
            break;
        }
    }
    NSMutableArray *appearanceItems = [_sections[appearanceIndex][@"items"] mutableCopy];
    if ([UIView lg_isAvailable]) {
        [appearanceItems insertObject:@{@"type": @"switch", @"label": @"Liquid Glass (UI)", @"key": @"general.liquid_glass"} atIndex:0];
        [appearanceItems insertObject:@{@"type": @"switch", @"label": @"Liquid Glass (Buttons)", @"key": @"general.liquid_glass_buttons"} atIndex:1];
        [appearanceItems insertObject:@{@"type": @"switch", @"label": localize(@"appearance.liquid_glass_use_cpu", nil), @"key": @"general.liquid_glass_use_cpu"} atIndex:2];
        [appearanceItems insertObject:@{@"type": @"label", @"label": localize(@"appearance.liquid_glass_use_cpu_note", nil)} atIndex:3];
    }
    NSMutableDictionary *appearanceSection = [_sections[appearanceIndex] mutableCopy];
    appearanceSection[@"items"] = appearanceItems;
    NSMutableArray *mutableSections = [_sections mutableCopy];
    mutableSections[appearanceIndex] = appearanceSection;
    _sections = mutableSections;
}

- (NSArray *)creditsItems {
    CreditsService *service = CreditsService.shared;
    NSMutableArray *items = [NSMutableArray array];

    if (service.authorName.length > 0) {
        [items addObject:@{@"type": @"author", @"label": localize(@"credits.author", nil), @"detail": service.authorName}];
    }
    for (CreditsSocial *social in service.socials) {
        [items addObject:@{@"type": @"link", @"label": social.label, @"detail": @"", @"url": social.url}];
    }
    if (service.components.count == 0) {
        [items addObject:@{@"type": @"label", @"label": localize(@"credits.unavailable", nil), @"detail": @""}];
    } else {
        for (CreditsComponent *component in service.components) {
            [items addObject:@{@"type": @"credit", @"label": component.name, @"detail": component.license ?: @"", @"license": component.license ?: @"", @"url": component.url ?: @"", @"licenseUrl": component.licenseUrl ?: @""}];
        }
    }
    return items;
}

- (void)creditsDidUpdate {
    NSUInteger creditsIndex = NSNotFound;
    for (NSUInteger i = 0; i < _sections.count; i++) {
        if ([_sections[i][@"title"] isEqualToString:localize(@"credits.title", nil)]) {
            creditsIndex = i;
            break;
        }
    }
    if (creditsIndex == NSNotFound) return;
    NSMutableDictionary *creditsSection = [_sections[creditsIndex] mutableCopy];
    creditsSection[@"items"] = [self creditsItems];
    NSMutableArray *mutableSections = [_sections mutableCopy];
    mutableSections[creditsIndex] = creditsSection;
    _sections = mutableSections;
    [self reloadTables];
}

- (NSArray *)getRendererOptions {
    NSArray *renderers = getRendererKeys(YES);
    NSArray *names = getRendererNames(YES);
    NSMutableArray *options = [NSMutableArray array];
    for (NSUInteger i = 0; i < renderers.count && i < names.count; i++) {
        [options addObject:@{
            @"key": renderers[i],
            @"name": names[i]
        }];
    }
    if (options.count == 0) {
        options = [@[@{@"key": @"auto", @"name": @"Auto"}] mutableCopy];
    }
    return options;
}

/// A directory counts as a language pack when its name looks like a language
/// tag (e.g. vi, pt-BR, zh-Hans) and it ships a Localizable.strings table.
+ (BOOL)isLanguagePackCode:(NSString *)code bundlePath:(NSString *)packPath {
    if (code.length == 0 || [code isEqualToString:@"Base"]) return NO;
    static NSRegularExpression *tagExpr = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tagExpr = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z]{2,3}(-[A-Za-z0-9]+)*$"
                                                            options:0 error:nil];
    });
    if ([tagExpr numberOfMatchesInString:code options:0 range:NSMakeRange(0, code.length)] == 0) {
        return NO;
    }
    return [[NSBundle bundleWithPath:packPath] pathForResource:@"Localizable" ofType:@"strings"] != nil;
}

/// All language packs shipped in the bundle (*.lproj with Localizable.strings),
/// shown with the display name each pack declares in its own
/// `"language.name"` entry (rename it in the .strings file — no code changes).
/// Falls back to the system locale name when a pack isn't annotated yet.
- (NSArray *)languageOptions {
    static NSArray *cachedLocales = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSBundle *main = NSBundle.mainBundle;
        NSMutableArray *items = [NSMutableArray array];
        for (NSString *p in [main pathsForResourcesOfType:@"lproj" inDirectory:nil]) {
            NSString *code = [[p lastPathComponent] stringByDeletingPathExtension];
            if (![[self class] isLanguagePackCode:code bundlePath:p]) continue;
            NSBundle *pack = [NSBundle bundleWithPath:p];
            NSString *name = [pack localizedStringForKey:@"language.name" value:nil table:nil];
            if (name.length == 0 || [name isEqualToString:@"language.name"]) {
                name = [[NSLocale localeWithLocaleIdentifier:code] displayNameForKey:NSLocaleIdentifier value:code];
            }
            if (name.length == 0) {
                name = [[NSLocale localeWithLocaleIdentifier:@"en"] displayNameForKey:NSLocaleIdentifier value:code];
            }
            if (name.length == 0) name = code;
            else name = [name stringByReplacingCharactersInRange:NSMakeRange(0, 1)
                                                     withString:[[name substringToIndex:1] uppercaseString]];
            [items addObject:@{@"key": code, @"name": name}];
        }
        [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
        }];
        cachedLocales = [items copy];
    });
    NSMutableArray *options = [NSMutableArray arrayWithObject:@{
        @"key": @"auto", @"name": localize(@"settings.language.auto", nil)}];
    [options addObjectsFromArray:cachedLocales];
    return options;
}

/// Rebuild the whole settings UI in the newly selected language, instantly.
- (void)applyLanguageChange {
    [self buildSections];
    for (UIButton *b in _tabButtons) [b removeFromSuperview];
    [_tabButtons removeAllObjects];
    [self setupTabBar];
    self.navigationItem.title = localize(@"Settings", nil);
    _settingsSearchBar.placeholder = localize(@"Search settings...", nil);
    if (_currentPage >= (NSInteger)_pageTables.count) _currentPage = 0;
    [self reloadTables];
    [self setPage:_currentPage animated:NO];
}

- (void)setup {
    self.view.clipsToBounds = YES;
    self.navigationItem.title = localize(@"Settings", nil);
    UIBarButtonItem *doneItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSettings)];
    // Search lives in the navigation bar so the page gets the full height
    // below it; tapping the magnifier floats the field in on demand.
    UIBarButtonItem *searchItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"] style:UIBarButtonItemStylePlain target:self action:@selector(toggleSearch)];
    searchItem.accessibilityLabel = localize(@"Search settings...", nil);
    self.navigationItem.rightBarButtonItems = @[doneItem, searchItem];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:localize(@"preference.title.reset_settings", nil) style:UIBarButtonItemStylePlain target:self action:@selector(resetSettings)];

    // Settings search (flat list, grouped by tab). Hidden until the nav-bar
    // magnifier is tapped; the pages below use the reclaimed height.
    _settingsSearchBar = [[UISearchBar alloc] init];
    _settingsSearchBar.translatesAutoresizingMaskIntoConstraints = NO;
    _settingsSearchBar.placeholder = localize(@"Search settings...", nil);
    _settingsSearchBar.searchBarStyle = UISearchBarStyleMinimal;
    _settingsSearchBar.delegate = self;
    _settingsSearchBar.showsCancelButton = NO;
    _settingsSearchBar.hidden = YES;
    [ThemeManager.shared styleSearchBar:_settingsSearchBar];

    _searchResultsTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    _searchResultsTable.translatesAutoresizingMaskIntoConstraints = NO;
    _searchResultsTable.delegate = self;
    _searchResultsTable.dataSource = self;
    _searchResultsTable.backgroundColor = [UIColor clearColor];
    _searchResultsTable.hidden = YES;
    [_searchResultsTable registerClass:[UITableViewCell class] forCellReuseIdentifier:@"SearchCell"];

    _searchBackdrop = [[UIView alloc] initWithFrame:CGRectZero];
    _searchBackdrop.translatesAutoresizingMaskIntoConstraints = NO;
    _searchBackdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.22];
    _searchBackdrop.hidden = YES;
    [_searchBackdrop addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideSearch)]];

    [self setupTabBar];
    [self setupPages];
    [self setupBackgroundBlur];
    // Added last so the search chrome sits above the tab rail and pages.
    [self.view addSubview:_searchBackdrop];
    [self.view addSubview:_searchResultsTable];
    [self.view addSubview:_settingsSearchBar];

    _tabWidthConstraint = [_tabBarScroll.widthAnchor constraintEqualToConstant:132];
    _chromeIsPortrait = NO;
    [self rebuildChromeConstraints];
}

// Portrait puts the section rail at the bottom (horizontal strip);
// landscape keeps the left rail. Same floating-card language either way.
- (void)rebuildChromeConstraints {
    if (_chromeConstraints) [NSLayoutConstraint deactivateConstraints:_chromeConstraints];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSMutableArray *c = [NSMutableArray arrayWithObjects:
        [_settingsSearchBar.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
        [_settingsSearchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [_settingsSearchBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [_settingsSearchBar.heightAnchor constraintEqualToConstant:36],

        [_searchBackdrop.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_searchBackdrop.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_searchBackdrop.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_searchBackdrop.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_searchResultsTable.topAnchor constraintEqualToAnchor:_settingsSearchBar.bottomAnchor constant:4],
        [_searchResultsTable.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_searchResultsTable.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_searchResultsTable.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        nil];
    if (_chromeIsPortrait) {
        [c addObjectsFromArray:@[
            [_pageScroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
            [_pageScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [_pageScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [_pageScroll.bottomAnchor constraintEqualToAnchor:_tabBarScroll.topAnchor constant:-8],
            [_tabBarScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
            [_tabBarScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
            [_tabBarScroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
            [_tabBarScroll.heightAnchor constraintEqualToConstant:56],
        ]];
    } else {
        [c addObjectsFromArray:@[
            [_tabBarScroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
            [_tabBarScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
            [_tabBarScroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
            _tabWidthConstraint,
            [_pageScroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
            [_pageScroll.leadingAnchor constraintEqualToAnchor:_tabBarScroll.trailingAnchor constant:8],
            [_pageScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [_pageScroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        ]];
    }
    _chromeConstraints = c;
    [NSLayoutConstraint activateConstraints:c];
    // Pages/contentSize/offset must be measured AFTER the new chrome has
    // taken effect. Measuring from the old bounds left both pages stacked
    // in portrait (transparent overlap until another rotation fixed it).
    [self.view layoutIfNeeded];
    [self layoutTabButtons];
    [self layoutPagesForCurrentBounds];
}

- (void)setupTabBar {
    // The glass lives on a sibling host, not inside the scroll view: Liquid
    // Glass is a fixed navigation layer, not scrolling content.
    _tabBarGlassHost = [[UIView alloc] initWithFrame:CGRectZero];
    _tabBarGlassHost.translatesAutoresizingMaskIntoConstraints = NO;
    _tabBarGlassHost.userInteractionEnabled = NO;
    _tabBarGlassHost.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    _tabBarGlassHost.layer.cornerRadius = 16;
    _tabBarGlassHost.clipsToBounds = YES;
    [_tabBarGlassHost lg_enableLiquidGlassWithTint:nil cornerRadius:16.0 maskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner];
    [self.view addSubview:_tabBarGlassHost];

    _tabBarScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _tabBarScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _tabBarScroll.showsHorizontalScrollIndicator = NO;
    _tabBarScroll.showsVerticalScrollIndicator = NO;
    // Horizontal drag is only meaningful for the portrait bottom rail; the
    // landscape side rail is vertical and locks its X axis below.
    _tabBarScroll.alwaysBounceHorizontal = NO;
    // The host supplies the material; the scroll view only carries buttons.
    _tabBarScroll.backgroundColor = [UIColor clearColor];
    _tabBarScroll.layer.cornerRadius = 16;
    _tabBarScroll.clipsToBounds = YES;
    _tabBarScroll.layer.borderWidth = 1;
    _tabBarScroll.layer.borderColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.25].CGColor;
    [self.view addSubview:_tabBarScroll];
    [NSLayoutConstraint activateConstraints:@[
        [_tabBarGlassHost.topAnchor constraintEqualToAnchor:_tabBarScroll.topAnchor],
        [_tabBarGlassHost.bottomAnchor constraintEqualToAnchor:_tabBarScroll.bottomAnchor],
        [_tabBarGlassHost.leadingAnchor constraintEqualToAnchor:_tabBarScroll.leadingAnchor],
        [_tabBarGlassHost.trailingAnchor constraintEqualToAnchor:_tabBarScroll.trailingAnchor],
    ]];

    _tabButtons = [NSMutableArray array];
    for (NSUInteger i = 0; i < _sections.count; i++) {
        NSDictionary *section = _sections[i];

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = (NSInteger)i;
        [btn setTitle:section[@"title"] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        btn.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 4);
        [btn addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIView *indicator = [[UIView alloc] initWithFrame:CGRectMake(0, 13, 3, 16)];
        indicator.tag = 99;
        indicator.layer.cornerRadius = 1.5;
        indicator.hidden = YES;
        [btn addSubview:indicator];

        [_tabBarScroll addSubview:btn];
        [_tabButtons addObject:btn];
    }
    [self layoutTabButtons];
}

- (void)layoutTabButtons {
    if (_chromeIsPortrait) {
        // Bottom rail: fixed 120pt pills in a smooth horizontal strip.
        _tabBarScroll.alwaysBounceHorizontal = YES;
        _tabBarScroll.directionalLockEnabled = NO;
        CGFloat x = 8;
        for (NSUInteger i = 0; i < _tabButtons.count; i++) {
            UIButton *btn = _tabButtons[i];
            btn.frame = CGRectMake(x, 8, 120, 40);
            x += 128;
        }
        _tabBarScroll.contentSize = CGSizeMake(x + 8, 56);
        return;
    }
    // Landscape side rail: vertical list only — lock the X axis so the rail
    // can't be dragged/rubber-banded sideways.
    _tabBarScroll.alwaysBounceHorizontal = NO;
    _tabBarScroll.directionalLockEnabled = YES;
    CGFloat sideWidth = _tabBarScroll.bounds.size.width;
    if (sideWidth < 1) sideWidth = _tabWidthConstraint.constant;
    CGFloat y = 8;
    for (NSUInteger i = 0; i < _tabButtons.count; i++) {
        UIButton *btn = _tabButtons[i];
        btn.frame = CGRectMake(6, y, MAX(sideWidth - 12, 0), 40);
        y += 46;
    }
    _tabBarScroll.contentSize = CGSizeMake(sideWidth, y + 8);
}

- (void)setupPages {
    _pageScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _pageScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _pageScroll.pagingEnabled = YES;
    _pageScroll.showsHorizontalScrollIndicator = NO;
    _pageScroll.showsVerticalScrollIndicator = NO;
    _pageScroll.bounces = NO;
    _pageScroll.delegate = self;
    [self.view addSubview:_pageScroll];

    _pageTables = [NSMutableArray array];
    for (NSUInteger i = 0; i < _sections.count; i++) {
        UITableView *tv = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
        tv.translatesAutoresizingMaskIntoConstraints = NO;
        tv.delegate = self;
        tv.dataSource = self;
        tv.backgroundColor = [UIColor clearColor];
        tv.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
        tv.tag = (NSInteger)i;
        [_pageScroll addSubview:tv];
        [_pageTables addObject:tv];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    BOOL portrait = self.view.bounds.size.width < self.view.bounds.size.height;
    if (portrait != _chromeIsPortrait) {
        _chromeIsPortrait = portrait;
        // rebuildChromeConstraints lays out immediately and re-pages, so
        // the new bounds are used — never the stale pre-rotation ones.
        [self rebuildChromeConstraints];
        return;
    }
    CGFloat sideWidth = MAX(110, MIN(190, self.view.bounds.size.width * 0.24));
    if (!portrait && fabs(_tabWidthConstraint.constant - sideWidth) > 0.5) {
        _tabWidthConstraint.constant = sideWidth;
        [self.view layoutIfNeeded];
        [self layoutTabButtons];
    } else {
        [self layoutTabButtons];
    }
    [self layoutPagesForCurrentBounds];
}

// Single place that sizes pages from live bounds and restores the current
// page offset. Setting scroll-subview frames/contentSize here does not
// re-trigger our own layout, so no layout loop.
- (void)layoutPagesForCurrentBounds {
    if (!_pageScroll || _pageTables.count == 0) return;
    CGFloat pageW = MAX(_pageScroll.bounds.size.width, 1);
    CGFloat pageH = _pageScroll.bounds.size.height;
    _pageScroll.contentSize = CGSizeMake(pageW * _pageTables.count, pageH);
    for (NSUInteger i = 0; i < _pageTables.count; i++) {
        UITableView *tv = _pageTables[i];
        tv.frame = CGRectMake(pageW * i, 0, pageW, pageH);
    }
    if (!_skipOffsetSync && fabs(_pageScroll.contentOffset.x - pageW * _currentPage) > 1.0) {
        [_pageScroll setContentOffset:CGPointMake(pageW * _currentPage, 0) animated:NO];
    }
}

- (void)dismissSettings {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)setupBackgroundBlur {
    // One realtime frost layer behind everything in Settings.
    _panelBlur = [[AmethystBlurView alloc] initWithFrame:CGRectZero];
    [self.view insertSubview:_panelBlur atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [_panelBlur.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_panelBlur.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_panelBlur.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_panelBlur.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];
}

- (void)refreshTableBackdrops {
    BOOL blurOn = AmethystBlurView.blurEnabled;
    UIColor *bg = blurOn ? [UIColor clearColor] : ThemeManager.shared.contentBackgroundColor;
    for (UITableView *tv in _pageTables) {
        tv.backgroundColor = bg;
    }
}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.contentBackgroundColor;
    [_tabBarGlassHost lg_setLiquidGlassBaseColor:theme.cardBackgroundColor];
    [_tabBarGlassHost lg_refreshLiquidGlass];
    [ThemeManager.shared styleSearchBar:_settingsSearchBar];
    [_panelBlur applyCurrentIntensity];
    [self refreshTableBackdrops];
    for (UIButton *btn in _tabButtons) {
        [self updateTabStyle:btn];
    }
}

#pragma mark - Tab Bar

- (void)tabTapped:(UIButton *)sender {
    [HapticManager.shared play:HapticTypeLight];
    [self setPage:sender.tag animated:YES];
}

- (void)setPage:(NSInteger)page animated:(BOOL)animated {
    _currentPage = page;
    for (UIButton *btn in _tabButtons) {
        [self updateTabStyle:btn];
    }
    UIButton *btn = _tabButtons[page];
    [_tabBarScroll scrollRectToVisible:CGRectInset(btn.frame, 0, -40) animated:animated];
    if (animated) {
        _skipOffsetSync = YES;
        [_pageScroll setContentOffset:CGPointMake(_pageScroll.bounds.size.width * page, 0) animated:YES];
    } else {
        _skipOffsetSync = NO;
        [_pageScroll setContentOffset:CGPointMake(_pageScroll.bounds.size.width * page, 0) animated:NO];
    }
}

- (void)updateTabStyle:(UIButton *)btn {
    BOOL selected = btn.tag == _currentPage;
    ThemeManager *theme = ThemeManager.shared;
    [btn setTitleColor:selected ? theme.accentColor : theme.secondaryTextColor forState:UIControlStateNormal];
    btn.backgroundColor = selected ? [theme.accentColor colorWithAlphaComponent:0.12] : [UIColor clearColor];
    btn.layer.cornerRadius = 10;
    btn.clipsToBounds = YES;
    UIView *indicator = [btn viewWithTag:99];
    indicator.backgroundColor = theme.accentColor;
    indicator.hidden = !selected;
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (scrollView == _pageScroll) {
        _skipOffsetSync = NO;
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView == _pageScroll) {
        [self syncPageFromScroll];
    }
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    if (scrollView == _pageScroll) {
        _skipOffsetSync = NO;
        [self syncPageFromScroll];
    }
}

- (void)syncPageFromScroll {
    NSInteger page = roundf(_pageScroll.contentOffset.x / MAX(_pageScroll.bounds.size.width, 1));
    page = MAX(0, MIN((NSInteger)_pageTables.count - 1, page));
    if (page != _currentPage) {
        _currentPage = page;
    }
    for (UIButton *btn in _tabButtons) {
        [self updateTabStyle:btn];
    }
    UIButton *btn = _tabButtons[page];
    [_tabBarScroll scrollRectToVisible:CGRectInset(btn.frame, 0, -40) animated:YES];
}

#pragma mark - Search mode

- (void)toggleSearch {
    if (self.searchActive) [self hideSearch];
    else [self showSearch];
}

- (void)showSearch {
    if (self.searchActive) return;
    self.searchActive = YES;
    self.searchResults = nil;
    [_searchResultsTable reloadData];
    _searchBackdrop.hidden = NO;
    _searchResultsTable.hidden = YES;
    _tabBarScroll.hidden = YES;
    _tabBarGlassHost.hidden = YES;
    _pageScroll.hidden = YES;
    _settingsSearchBar.hidden = NO;
    _settingsSearchBar.alpha = 0;
    _settingsSearchBar.transform = CGAffineTransformMakeTranslation(0, -6);
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self->_settingsSearchBar.alpha = 1;
        self->_settingsSearchBar.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        if (self.searchActive) [self->_settingsSearchBar becomeFirstResponder];
    }];
}

- (void)hideSearch {
    if (!self.searchActive) return;
    self.searchActive = NO;
    [_settingsSearchBar resignFirstResponder];
    _settingsSearchBar.text = @"";
    [self searchBar:_settingsSearchBar textDidChange:@""];
    _searchBackdrop.hidden = YES;
    _searchResultsTable.hidden = YES;
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self->_settingsSearchBar.alpha = 0;
        self->_settingsSearchBar.transform = CGAffineTransformMakeTranslation(0, -6);
    } completion:^(BOOL finished) {
        if (self.searchActive) return;
        self->_settingsSearchBar.hidden = YES;
        self->_settingsSearchBar.transform = CGAffineTransformIdentity;
    }];
}

#pragma mark - Settings Search (flat list grouped by tab)

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    if (searchBar != _settingsSearchBar) {
        if ([searchBar isKindOfClass:[UISearchBar class]] && searchText.length == 0) {
            // Let other delegates handle
        }
        return;
    }
    NSString *query = [searchText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
    if (query.length == 0) {
        self.searchResults = nil;
        self.searchResultsTable.hidden = YES;
        // While search mode is open the pages stay covered by the backdrop;
        // they only come back when search is dismissed.
        if (!self.searchActive) {
            _tabBarScroll.hidden = NO;
            _tabBarGlassHost.hidden = NO;
            _pageScroll.hidden = NO;
        }
        return;
    }
    NSMutableArray *results = [NSMutableArray array];
    for (NSUInteger tabIdx = 0; tabIdx < _sections.count; tabIdx++) {
        NSDictionary *section = _sections[tabIdx];
        NSString *tabTitle = section[@"title"] ?: @"";
        NSArray *items = section[@"items"] ?: @[];
        for (NSUInteger row = 0; row < items.count; row++) {
            NSDictionary *item = items[row];
            NSString *label = item[@"label"] ?: @"";
            NSString *key = item[@"key"] ?: @"";
            if ([label.lowercaseString containsString:query] || [key.lowercaseString containsString:query] || [tabTitle.lowercaseString containsString:query]) {
                [results addObject:@{@"tab": tabTitle, @"tabIndex": @(tabIdx), @"item": item, @"row": @(row)}];
            }
        }
    }
    self.searchResults = results;
    self.searchResultsTable.hidden = NO;
    _tabBarScroll.hidden = YES;
    _tabBarGlassHost.hidden = YES;
    _pageScroll.hidden = YES;
    [self.searchResultsTable reloadData];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    if (searchBar == _settingsSearchBar) [searchBar resignFirstResponder];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    if (searchBar == _settingsSearchBar) [self hideSearch];
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    if (searchBar == _settingsSearchBar) searchBar.showsCancelButton = YES;
}

- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
    if (searchBar == _settingsSearchBar && searchBar.text.length == 0) searchBar.showsCancelButton = NO;
}

#pragma mark - TableView

- (NSDictionary *)itemsForTable:(UITableView *)tableView {
    return _sections[tableView.tag][@"items"];
}

- (NSDictionary *)itemAtIndexPath:(NSIndexPath *)indexPath inTable:(UITableView *)tableView {
    return [_sections[tableView.tag][@"items"] objectAtIndex:indexPath.row];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (tableView == _searchResultsTable) return 1;
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (tableView == _searchResultsTable) return self.searchResults.count;
    return [self itemsForTable:tableView].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (tableView == _searchResultsTable) return nil;
    return _sections[tableView.tag][@"title"];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (tableView == _searchResultsTable) return nil;
    NSArray *items = _sections[tableView.tag][@"items"];
    BOOL hasRAMSettings = NO;
    for (NSDictionary *item in items) {
        if ([item[@"key"] isEqualToString:@"java.heap_memory"]) {
            hasRAMSettings = YES;
            break;
        }
    }
    if (hasRAMSettings) {
        WitchRamPlan plan = WitchResolveRamPlan();
        NSString *donation = localize(plan.needsDonation ? @"preference.ram.on" : @"preference.ram.off", nil);
        NSMutableString *footer = [NSMutableString stringWithFormat:
            localize(@"preference.ram.status", nil),
            (long)plan.heapMB, (long)plan.nativeMB, (long)plan.totalMB,
            donation, (long)plan.safeHeapMB];
        if (plan.totalWarns) {
            [footer appendFormat:@"\n%@", localize(@"preference.ram.warning", nil)];
        }
        if (WitchRamDonorIsRunningInLiveContainer()) {
            if (!WitchRamDonorIsAvailable()) {
                [footer appendFormat:@"\n%@", localize(@"preference.ram.helper_missing", nil)];
            } else if (!WitchRamDonorLiveContainerHelperSupportKnown()) {
                [footer appendFormat:@"\n%@", localize(@"preference.ram.livecontainer", nil)];
            } else if (WitchRamDonorLiveContainerHelperSupportEnabled()) {
                [footer appendFormat:@"\n%@", localize(@"preference.ram.livecontainer_ready", nil)];
            } else {
                [footer appendFormat:@"\n%@", localize(@"preference.ram.livecontainer_disabled", nil)];
            }
        } else if (!WitchRamDonorIsAvailable()) {
            [footer appendFormat:@"\n%@", localize(@"preference.ram.helper_missing", nil)];
        }
        return footer;
    }
    if (tableView.tag == (NSInteger)(_sections.count - 1)) {
        return localize(@"Colors apply to the current theme (Light/Dark). Switch theme to customize each separately.", nil);
    }
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    if (tableView == _searchResultsTable) return 0;
    return 36;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == _searchResultsTable) return 48;
    NSDictionary *item = [self itemAtIndexPath:indexPath inTable:tableView];
    if ([item[@"type"] isEqualToString:@"label"]) {
        return 64;
    }
    return 48;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == _searchResultsTable) {
        // Always subtitle style (the registered default-style cell has no
        // detail label, which is why the path row never showed).
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"SearchCell"];
        NSDictionary *entry = self.searchResults[indexPath.row];
        NSDictionary *item = entry[@"item"];
        NSString *tab = entry[@"tab"];
        cell.textLabel.text = item[@"label"] ?: @"";
        // Path below: tab plus live value for switches.
        NSString *detail = tab ?: @"";
        if ([item[@"type"] isEqualToString:@"switch"] && [item[@"key"] isKindOfClass:[NSString class]]) {
            BOOL on = [item[@"key"] isEqualToString:@"amethyst_ui_border_enabled"]
                ? [[NSUserDefaults standardUserDefaults] boolForKey:item[@"key"]]
                : getPrefBool(item[@"key"]);
            detail = [detail stringByAppendingFormat:@" • %@", on ? @"On" : @"Off"];
        }
        cell.detailTextLabel.text = detail;
        cell.textLabel.font = [UIFont systemFontOfSize:15];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
        cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
        cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    NSDictionary *item = [self itemAtIndexPath:indexPath inTable:tableView];
    NSString *type = item[@"type"];
    NSString *cellId = type;

    NSInteger const kLabelTag = 100;
    NSInteger const kValLabelTag = 101;
    NSInteger const kSliderTag = 102;
    NSInteger const kTextFieldTag = 103;
    NSInteger const kColorWellTag = 104;

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        if ([type isEqualToString:@"switch"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            UISwitch *sw = [[AmethystSwitch alloc] init];
            sw.onTintColor = ThemeManager.shared.accentColor;
            [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else if ([type isEqualToString:@"slider"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;

            UILabel *label = [[UILabel alloc] init];
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.tag = kLabelTag;
            label.font = [UIFont systemFontOfSize:15];
            label.textColor = ThemeManager.shared.primaryTextColor;
            label.numberOfLines = 1;
            [cell.contentView addSubview:label];

            UILabel *valLabel = [[UILabel alloc] init];
            valLabel.translatesAutoresizingMaskIntoConstraints = NO;
            valLabel.tag = kValLabelTag;
            valLabel.font = [UIFont systemFontOfSize:13];
            valLabel.textColor = ThemeManager.shared.secondaryTextColor;
            valLabel.textAlignment = NSTextAlignmentRight;
            [cell.contentView addSubview:valLabel];

            UISlider *slider = [[AmethystSlider alloc] init];
            slider.translatesAutoresizingMaskIntoConstraints = NO;
            slider.tag = kSliderTag;
            slider.minimumValue = [item[@"min"] floatValue];
            slider.maximumValue = [item[@"max"] floatValue];
            slider.minimumTrackTintColor = ThemeManager.shared.accentColor;
            slider.maximumTrackTintColor = ThemeManager.shared.separatorColor;
            slider.thumbTintColor = ThemeManager.shared.accentColor;
            [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
            [slider addTarget:self action:@selector(sliderTouchEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
            [cell.contentView addSubview:slider];

            [NSLayoutConstraint activateConstraints:@[
                [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:6],

                [valLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [valLabel.centerYAnchor constraintEqualToAnchor:label.centerYAnchor],
                [valLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:label.trailingAnchor constant:8],

                [slider.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [slider.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [slider.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:0],
                [slider.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-4],
            ]];
        } else if ([type isEqualToString:@"picker"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:14];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"font"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:14];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"text"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;

            UILabel *label = [[UILabel alloc] init];
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.tag = kLabelTag;
            label.font = [UIFont systemFontOfSize:15];
            label.textColor = ThemeManager.shared.primaryTextColor;
            [cell.contentView addSubview:label];

            UITextField *tf = [[UITextField alloc] init];
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            tf.tag = kTextFieldTag;
            tf.font = [UIFont systemFontOfSize:13];
            tf.textColor = ThemeManager.shared.secondaryTextColor;
            tf.textAlignment = NSTextAlignmentRight;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
            [tf addTarget:self action:@selector(textFieldChanged:) forControlEvents:UIControlEventEditingChanged];
            [cell.contentView addSubview:tf];

            [NSLayoutConstraint activateConstraints:@[
                [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
                [label.trailingAnchor constraintLessThanOrEqualToAnchor:tf.leadingAnchor constant:-8],

                [tf.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [tf.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
                [tf.widthAnchor constraintEqualToConstant:200],
            ]];
        } else if ([type isEqualToString:@"navigate"] || [type isEqualToString:@"export"] || [type isEqualToString:@"import"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"color"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;

            UIView *colorPreview = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
            colorPreview.tag = kColorWellTag;
            colorPreview.layer.cornerRadius = 6;
            colorPreview.layer.borderWidth = 1;
            colorPreview.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
            colorPreview.userInteractionEnabled = NO;
            cell.accessoryView = colorPreview;
        } else if ([type isEqualToString:@"image"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"splash"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:14];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"credit"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:13];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"debug_token"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"author"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else if ([type isEqualToString:@"link"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"label"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:13];
            cell.textLabel.numberOfLines = 0;
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
    }

    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    if ([type isEqualToString:@"switch"] || [type isEqualToString:@"picker"] || [type isEqualToString:@"navigate"] || [type isEqualToString:@"color"] || [type isEqualToString:@"image"] || [type isEqualToString:@"splash"] || [type isEqualToString:@"export"] || [type isEqualToString:@"import"] || [type isEqualToString:@"credit"] || [type isEqualToString:@"author"] || [type isEqualToString:@"link"] || [type isEqualToString:@"label"] || [type isEqualToString:@"font"] || [type isEqualToString:@"debug_token"]) {
        cell.textLabel.text = item[@"label"];
    }

    if ([type isEqualToString:@"credit"] || [type isEqualToString:@"author"]) {
        cell.detailTextLabel.text = item[@"detail"];
    } else if ([type isEqualToString:@"debug_token"]) {
        cell.detailTextLabel.text = [self maskedDebugServerToken];
        cell.accessoryView = nil;
    } else if ([type isEqualToString:@"picker"]) {
        id value = getPrefObject(item[@"key"]) ?: item[@"default"];
        if ([item[@"key"] isEqualToString:@"launcher.logo_style"]) {
            value = [LauncherLogoManager normalizedStyle:value];
        }
        NSString *display = [value isKindOfClass:[NSString class]] ? value : [value description];
        NSArray *options = item[@"options"];
        if ([options.firstObject isKindOfClass:[NSDictionary class]]) {
            for (NSDictionary *opt in options) {
                if ([opt[@"key"] isEqualToString:display]) {
                    display = opt[@"name"];
                    break;
                }
            }
        }
        cell.detailTextLabel.text = display;
        cell.accessoryView = nil;
        if ([item[@"preview"] boolValue]) {
            UIImageView *preview = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
            preview.image = [LauncherLogoManager imageForStyle:value];
            preview.contentMode = UIViewContentModeScaleAspectFit;
            preview.layer.cornerRadius = 10;
            preview.layer.masksToBounds = YES;
            preview.layer.borderWidth = 1;
            preview.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
            cell.accessoryView = preview;
        }
        // Dependent pickers stay visible but disabled until their parent
        // switch is on (e.g. the temperature unit without a temperature).
        cell.userInteractionEnabled = YES;
        cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
        cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
        NSString *requires = item[@"requires"];
        if ([requires isKindOfClass:[NSString class]] && !getPrefBool(requires)) {
            cell.userInteractionEnabled = NO;
            cell.textLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
        }
    } else if ([type isEqualToString:@"splash"]) {
        cell.detailTextLabel.text = [self splashMediaStatus];
        cell.accessoryView = nil;
    } else if ([type isEqualToString:@"font"]) {
        cell.detailTextLabel.text = [FontManager shared].displayName;
        cell.accessoryView = nil;
    } else if ([type isEqualToString:@"switch"]) {
        UISwitch *sw = (UISwitch *)cell.accessoryView;
        if ([item[@"key"] isEqualToString:@"amethyst_ui_border_enabled"]) {
            sw.on = [[NSUserDefaults standardUserDefaults] boolForKey:@"amethyst_ui_border_enabled"];
        } else {
            sw.on = getPrefBool(item[@"key"]);
        }
    } else if ([type isEqualToString:@"slider"]) {
        UILabel *label = (UILabel *)[cell.contentView viewWithTag:kLabelTag];
        UILabel *valLabel = (UILabel *)[cell.contentView viewWithTag:kValLabelTag];
        UISlider *sl = (UISlider *)[cell.contentView viewWithTag:kSliderTag];
        label.text = item[@"label"];
        float val;
        BOOL disabled = [item[@"readonly"] boolValue];
        NSString *sliderKey = item[@"key"];
        if ([sliderKey isEqualToString:@"java.heap_memory"] ||
            [sliderKey isEqualToString:@"java.native_memory"] ||
            [sliderKey isEqualToString:@"java.allocated_memory"]) {
            WitchRamPlan ramPlan = WitchResolveRamPlan();
            if ([sliderKey isEqualToString:@"java.heap_memory"]) {
                val = ramPlan.heapMB;
                disabled = ramPlan.autoHeap;
            } else if ([sliderKey isEqualToString:@"java.native_memory"]) {
                val = ramPlan.nativeMB;
            } else {
                val = ramPlan.totalMB;
                disabled = YES;
            }
        } else if ([sliderKey isEqualToString:@"java.code_cache_size"] && getPrefBool(@"java.code_cache_auto")) {
            val = 128;
            disabled = YES;
        } else if ([sliderKey isEqualToString:@"amethyst_bg_blur"]) {
            val = ThemeManager.shared.backgroundBlurIntensity;
        } else if ([item[@"key"] isEqualToString:@"amethyst_ui_opacity"]) {
            val = ThemeManager.shared.uiOpacity * 100.0;
        } else if ([item[@"key"] isEqualToString:@"amethyst_card_opacity"]) {
            val = ThemeManager.shared.cardOpacity * 100.0;
        } else if ([item[@"key"] isEqualToString:@"amethyst_ui_scale"]) {
            val = ThemeManager.shared.uiScale * 100.0;
        } else if ([item[@"key"] hasPrefix:@"amethyst_"] && [item[@"key"] hasSuffix:@"_blur"]) {
            // UI panel blur keys live in NSUserDefaults (AmethystBlurView reads
            // them from there), NOT in the launcher preference plist that
            // getPrefFloat targets. bg_blur is handled above, so this covers
            // settings/topbar/sidebar/rightpanel blur.
            val = [[NSUserDefaults standardUserDefaults] floatForKey:item[@"key"]];
        } else if ([item[@"key"] isEqualToString:@"amethyst_ui_border_radius"] ||
                   [item[@"key"] isEqualToString:@"amethyst_ui_border_width"] ||
                   [item[@"key"] isEqualToString:@"amethyst_shell_gap"] ||
                   [item[@"key"] isEqualToString:@"amethyst_shell_inner_gap"] ||
                   [item[@"key"] isEqualToString:@"appearance.splash_blur"]) {
            val = [[NSUserDefaults standardUserDefaults] floatForKey:item[@"key"]];
        } else {
            val = getPrefFloat(item[@"key"]);
            // The FidelityFX sliders are shown in percent but the preference
            // holds a factor (0.25..1.0 etc.). Without the conversion the
            // slider wrote e.g. 70 into the preference, the launcher clamped
            // it back to 1.0 and the render scale never changed.
            if (isPercentPrefKey(item[@"key"])) {
                val = val * 100.0f;
            }
        }
        if (val == 0 && [item[@"key"] isEqualToString:@"control.camera_sensitivity"]) val = 100;
        if (val == 0 && ![item[@"key"] isEqualToString:@"amethyst_bg_blur"] && ![item[@"key"] isEqualToString:@"amethyst_ui_opacity"] && ![item[@"key"] isEqualToString:@"amethyst_card_opacity"] && !([item[@"key"] hasPrefix:@"amethyst_"] && [item[@"key"] hasSuffix:@"_blur"]) && ![item[@"key"] isEqualToString:@"general.widget_bg_opacity"] && ![item[@"key"] isEqualToString:@"amethyst_ui_border_radius"] && ![item[@"key"] isEqualToString:@"amethyst_shell_gap"] && ![item[@"key"] isEqualToString:@"amethyst_shell_inner_gap"] && ![item[@"key"] isEqualToString:@"amethyst_ui_border_width"] && ![item[@"key"] isEqualToString:@"amethyst_ui_border_enabled"] && ![item[@"key"] isEqualToString:@"appearance.splash_blur"] && !isPercentPrefKey(item[@"key"]) && !disabled) val = [item[@"min"] floatValue] + ([item[@"max"] floatValue] - [item[@"min"] floatValue]) / 2;
        sl.minimumValue = [item[@"min"] floatValue];
        sl.maximumValue = [item[@"max"] floatValue];
        if ([sliderKey isEqualToString:@"java.heap_memory"]) {
            WitchRamPlan ramPlan = WitchResolveRamPlan();
            sl.maximumValue = MAX(sl.minimumValue, (float)WitchMaxHeapMBForNative(ramPlan.nativeMB));
        }
        sl.value = val;
        sl.enabled = !disabled;
        sl.thumbTintColor = disabled ? ThemeManager.shared.separatorColor : ThemeManager.shared.accentColor;
        valLabel.text = [NSString stringWithFormat:@"%.0f%@", sl.value, item[@"suffix"] ?: @""];
    } else if ([type isEqualToString:@"text"]) {
        UILabel *label = (UILabel *)[cell.contentView viewWithTag:kLabelTag];
        UITextField *tf = (UITextField *)[cell.contentView viewWithTag:kTextFieldTag];
        label.text = item[@"label"];
        tf.placeholder = item[@"placeholder"] ?: @"";
        tf.text = [getPrefObject(item[@"key"]) description];
    } else if ([type isEqualToString:@"color"]) {
        UIView *preview = [cell.contentView viewWithTag:kColorWellTag] ?: cell.accessoryView;
        if ([preview isKindOfClass:[UIView class]]) {
            UIColor *color = [self colorForKey:item[@"key"]];
            preview.backgroundColor = color;
            preview.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
        }
    }

    return cell;
}

- (UIColor *)colorForKey:(NSString *)key {
    ThemeManager *theme = ThemeManager.shared;
    UIColor *override = [theme colorOverrideForKey:key];
    if (override) return override;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *hex = [defaults stringForKey:key];
    if (hex) {
        hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
        if (hex.length == 6) {
            unsigned int rgb = 0;
            [[NSScanner scannerWithString:hex] scanHexInt:&rgb];
            return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                                   green:((rgb >> 8) & 0xFF) / 255.0
                                    blue:(rgb & 0xFF) / 255.0
                                   alpha:1.0];
        }
    }
    if ([key isEqualToString:@"amethyst_accent_color"]) {
        return theme.accentColor;
    }
    if ([key isEqualToString:@"amethyst_text_color"]) {
        return theme.primaryTextColor;
    }
    if ([key isEqualToString:@"amethyst_secondary_text_color"]) {
        return theme.secondaryTextColor;
    }
    if ([key isEqualToString:@"amethyst_ui_border_color"]) {
        return theme.uiBorderColor;
    }
    return [UIColor clearColor];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == _searchResultsTable) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        NSDictionary *entry = self.searchResults[indexPath.row];
        NSDictionary *item = entry[@"item"];
        NSString *type = item[@"type"];
        // Direct inline edit: dialog-based types open right here, no page jump.
        if ([type isEqualToString:@"picker"]) {
            [self showPickerForItem:item fromTable:_searchResultsTable];
        } else if ([type isEqualToString:@"font"]) {
            [self showFontMenu];
        } else if ([type isEqualToString:@"color"]) {
            if ([item[@"key"] isEqualToString:@"amethyst_reset_appearance"]) [self resetAppearance];
            else [self showColorPickerForKey:item[@"key"] label:item[@"label"]];
        } else if ([type isEqualToString:@"image"]) {
            [self showImagePicker];
        } else if ([type isEqualToString:@"splash"]) {
            [self showSplashPicker];
        } else if ([type isEqualToString:@"export"]) {
            [self exportAppearance];
        } else if ([type isEqualToString:@"import"]) {
            [self importAppearance];
        } else if ([type isEqualToString:@"link"]) {
            NSString *urlString = item[@"url"];
            if (urlString.length > 0) {
                NSURL *url = [NSURL URLWithString:urlString];
                if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            }
        } else if ([type isEqualToString:@"credit"]) {
            [self showCreditForItem:item];
        } else if ([type isEqualToString:@"debug_token"]) {
            [self showDebugServerToken];
        } else if ([type isEqualToString:@"navigate"]) {
            [self navigateToVC:item[@"vc"] title:item[@"label"]];
        } else if ([type isEqualToString:@"switch"]) {
            [self toggleSearchResultSwitch:item atIndexPath:indexPath];
        } else {
            // Inline controls (text/slider) still need their page: jump + flash.
            [self jumpToSearchResult:entry];
        }
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = [self itemAtIndexPath:indexPath inTable:tableView];
    NSString *type = item[@"type"];

    if ([type isEqualToString:@"picker"]) {
        [self showPickerForItem:item fromTable:tableView];
    } else if ([type isEqualToString:@"link"]) {
        NSString *urlString = item[@"url"];
        if (urlString.length > 0) {
            NSURL *url = [NSURL URLWithString:urlString];
            if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
    } else if ([type isEqualToString:@"credit"]) {
        [self showCreditForItem:item];
    } else if ([type isEqualToString:@"debug_token"]) {
        [self showDebugServerToken];
    } else if ([type isEqualToString:@"navigate"]) {
        [self navigateToVC:item[@"vc"] title:item[@"label"]];
    } else if ([type isEqualToString:@"color"]) {
        if ([item[@"key"] isEqualToString:@"amethyst_reset_appearance"]) {
            [self resetAppearance];
        } else {
            [self showColorPickerForKey:item[@"key"] label:item[@"label"]];
        }
    } else if ([type isEqualToString:@"image"]) {
        [self showImagePicker];
    } else if ([type isEqualToString:@"splash"]) {
        [self showSplashPicker];
    } else if ([type isEqualToString:@"font"]) {
        [self showFontMenu];
    } else if ([type isEqualToString:@"export"]) {
        [self exportAppearance];
    } else if ([type isEqualToString:@"import"]) {
        [self importAppearance];
    }
}

#pragma mark - Actions

- (NSString *)maskedDebugServerToken {
    NSString *token = getPrefObject(@"debug.debug_server_token");
    if (![token isKindOfClass:[NSString class]] || token.length < 8) {
        return localize(@"debug_server.token_unset", nil);
    }
    return [NSString stringWithFormat:@"%@…%@", [token substringToIndex:4], [token substringFromIndex:token.length - 4]];
}

- (void)showDebugServerToken {
    NSString *existing = getPrefObject(@"debug.debug_server_token");
    NSString *token = [DebugServer ensureToken];
    if (![existing isKindOfClass:[NSString class]] || existing.length < 8) [self reloadTables];
    NSString *message = [NSString stringWithFormat:@"%@\n\n%@", token, localize(@"debug_server.token_warning", nil)];
    __weak typeof(self) weakSelf = self;
    [AppSheet showOptionsWithTitle:localize(@"preference.title.debug_server_token", nil)
                           message:message
                           options:@[
        @{@"title": localize(@"debug_server.action_copy", nil), @"icon": @"doc.on.doc"},
        @{@"title": localize(@"debug_server.action_regenerate", nil), @"icon": @"arrow.clockwise", @"destructive": @YES},
        @{@"title": localize(@"Done", nil), @"icon": @"checkmark"},
    ]
                     selectedIndex:NSNotFound
                         selection:^(NSInteger idx) {
        if (idx == 0) {
            [UIPasteboard generalPasteboard].string = token;
            [HapticManager.shared play:HapticTypeLight];
            showDialog(localize(@"Copied", nil), token);
        } else if (idx == 1) {
            [weakSelf confirmRegenerateDebugServerToken];
        }
    }];
}

- (void)confirmRegenerateDebugServerToken {
    __weak typeof(self) weakSelf = self;
    [AppSheet showConfirmWithTitle:localize(@"debug_server.regenerate_confirm_title", nil)
                           message:localize(@"debug_server.regenerate_confirm_message", nil)
                      confirmTitle:localize(@"debug_server.action_regenerate", nil)
                       destructive:YES
                         onConfirm:^{
        [weakSelf regenerateDebugServerToken];
    }];
}

- (void)regenerateDebugServerToken {
    NSString *token = [DebugServer generateToken];
    setPrefObject(@"debug.debug_server_token", token);
    [DebugServer.shared updateToken:token];
    [HapticManager.shared play:HapticTypeLight];
    [self reloadTables];
    showDialog(localize(@"preference.title.debug_server_token", nil), token);
}

- (void)showFontMenu {
    FontManager *fm = [FontManager shared];
    NSMutableArray *opts = [NSMutableArray array];
    [opts addObject:@{@"title": localize(@"appearance.font_pick", nil), @"icon": @"textformat.size"}];
    if (fm.isEnabled) {
        [opts addObject:@{@"title": localize(@"appearance.font_default", nil), @"icon": @"arrow.counterclockwise"}];
    }
    [opts addObject:@{@"title": localize(@"Done", nil), @"icon": @"checkmark"}];
    __weak typeof(self) weakSelf = self;
    [AppSheet showOptionsWithTitle:localize(@"appearance.launcher_font", nil)
                           message:fm.isEnabled ? fm.displayName : nil
                           options:opts
                     selectedIndex:(fm.isEnabled ? 1 : 0)
                         selection:^(NSInteger idx) {
        if (idx == 0) {
            [weakSelf presentFontPicker];
        } else if (idx == 1 && fm.isEnabled) {
            [fm useSystemFont];
            [HapticManager.shared play:HapticTypeLight];
            [weakSelf reloadTables];
        }
    }];
}

- (void)presentFontPicker {
    self.importingFont = YES;
    if (@available(iOS 14.0, *)) {
        NSMutableArray<UTType *> *types = [NSMutableArray array];
        UTType *ttf = [UTType typeWithIdentifier:@"public.truetype-font"];
        UTType *otf = [UTType typeWithIdentifier:@"public.opentype-font"];
        if (ttf) [types addObject:ttf];
        if (otf) [types addObject:otf];
        if (types.count == 0) [types addObject:UTTypeData];
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [self presentViewController:picker animated:YES completion:nil];
    } else {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"] inMode:UIDocumentPickerModeImport];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)showCreditForItem:(NSDictionary *)item {
    NSMutableArray *opts = [NSMutableArray array];
    if ([item[@"licenseUrl"] length] > 0) {
        [opts addObject:@{@"title": localize(@"credits.open_license", nil), @"icon": @"doc.text"}];
    } else if ([item[@"url"] length] > 0) {
        [opts addObject:@{@"title": localize(@"credits.open_project", nil), @"icon": @"safari"}];
    }
    [opts addObject:@{@"title": localize(@"Done", nil), @"icon": @"checkmark"}];
    [AppSheet showOptionsWithTitle:item[@"label"] message:item[@"license"] options:opts selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0 && opts.count > 1) {
            NSString *urlString = [item[@"licenseUrl"] length] > 0 ? item[@"licenseUrl"] : item[@"url"];
            NSURL *url = [NSURL URLWithString:urlString];
            if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
    }];
}

// Inline switch toggle for search results (no page jump).
- (void)toggleSearchResultSwitch:(NSDictionary *)item atIndexPath:(NSIndexPath *)indexPath {
    NSString *key = item[@"key"];
    if (![key isKindOfClass:[NSString class]] || key.length == 0) return;
    // Settings that need side effects stay on their page.
    if ([key isEqualToString:@"java.auto_ram"] || [key isEqualToString:@"java.code_cache_auto"]) {
        [self jumpToSearchResult:self.searchResults[indexPath.row]];
        return;
    }
    BOOL nowOn;
    if ([key isEqualToString:@"amethyst_ui_border_enabled"]) {
        nowOn = ![[NSUserDefaults standardUserDefaults] boolForKey:key];
        ThemeManager.shared.uiBorderEnabled = nowOn;
        [[NSUserDefaults standardUserDefaults] synchronize];
        [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
    } else {
        nowOn = !getPrefBool(key);
        setPrefBool(key, nowOn);
        if ([key isEqualToString:@"general.liquid_glass"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
            [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
        } else if ([key isEqualToString:@"general.liquid_glass_buttons"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
        } else if ([key isEqualToString:@"general.liquid_glass_use_cpu"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
            [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
        } else if ([key isEqualToString:@"general.marquee_enabled"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:AmethystMarqueeSettingDidChangeNotification object:nil];
        } else if ([key isEqualToString:@"control.floating_keyboard"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:AmethystFloatingKeyboardSettingDidChangeNotification object:nil];
        }
    }
    [HapticManager.shared play:HapticTypeLight];
    [_searchResultsTable reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    [self reloadTables];
    (void)nowOn;
}

// Fallback for inline-control rows (text/slider): jump to page + flash.
- (void)jumpToSearchResult:(NSDictionary *)entry {
    NSInteger tabIdx = [entry[@"tabIndex"] integerValue];
    NSInteger row = [entry[@"row"] integerValue];
    // Close search mode and jump to the tab.
    [self hideSearch];
    [self setPage:tabIdx animated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UITableView *targetTable = self.pageTables[tabIdx];
        NSIndexPath *targetPath = [NSIndexPath indexPathForRow:row inSection:0];
        [targetTable scrollToRowAtIndexPath:targetPath atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
        // Flash cell
        UITableViewCell *cell = [targetTable cellForRowAtIndexPath:targetPath];
        UIColor *orig = cell.backgroundColor;
        cell.backgroundColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.3];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            cell.backgroundColor = orig;
        });
    });
}

- (UITableView *)tableForCell:(UITableViewCell *)cell {
    UIView *view = cell.superview;
    while (view && ![view isKindOfClass:[UITableView class]]) {
        view = view.superview;
    }
    return (UITableView *)view;
}

- (void)switchChanged:(UISwitch *)sender {
    UITableViewCell *cell = (UITableViewCell *)sender.superview;
    if (![cell isKindOfClass:[UITableViewCell class]]) {
        cell = (UITableViewCell *)sender.superview.superview;
    }
    UITableView *table = [self tableForCell:cell];
    NSIndexPath *ip = [table indexPathForCell:cell];
    if (!ip) return;
    NSDictionary *item = [self itemAtIndexPath:ip inTable:table];
    const BOOL isAutoRAM = [item[@"key"] isEqualToString:@"java.auto_ram"];
    WitchRamPlan planBefore = isAutoRAM ? WitchResolveRamPlan() : (WitchRamPlan){0};
    setPrefBool(item[@"key"], sender.on);
    if ([item[@"key"] isEqualToString:@"amethyst_ui_border_enabled"]) {
        // UI border lives in NSUserDefaults (ThemeManager reads it from there).
        // The setter posts a targeted shell notification plus one coalesced
        // full broadcast; an extra direct post here caused a double relayout.
        ThemeManager.shared.uiBorderEnabled = sender.on;
    } else if (isAutoRAM) {
        if (!sender.on) {
            // Turning Auto off keeps the heap Auto picked, so the manual
            // sliders start from the value the user was already running.
            setPrefInt(@"java.heap_memory", planBefore.heapMB);
            setPrefInt(@"java.allocated_memory", planBefore.totalMB);
        } else {
            WitchRamPlan autoPlan = WitchResolveRamPlan();
            WitchStoreRamPlan(autoPlan);
        }
        [self reloadTables];
    } else if ([item[@"key"] isEqualToString:@"java.code_cache_auto"]) {
        // The code cache slider is locked while Auto keeps the old 128 MB
        // pre-commit behavior.
        [self reloadTables];
    } else if ([item[@"key"] isEqualToString:@"general.liquid_glass"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
    } else if ([item[@"key"] isEqualToString:@"general.liquid_glass_buttons"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
    } else if ([item[@"key"] isEqualToString:@"general.liquid_glass_use_cpu"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
    } else if ([item[@"key"] isEqualToString:@"general.marquee_enabled"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystMarqueeSettingDidChangeNotification object:nil];
    } else if ([item[@"key"] isEqualToString:@"control.floating_keyboard"]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystFloatingKeyboardSettingDidChangeNotification object:nil];
    } else if ([item[@"key"] isEqualToString:@"general.widget_show_temp"]) {
        // The temperature unit row is locked while temperature is off.
        [self reloadTables];
    }
}

- (void)applyOrientationLock {
    [UIViewController attemptRotationToDeviceOrientation];
    UIInterfaceOrientationMask mask = amethyst_orientation_mask();
    if (@available(iOS 16.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class]) {
                UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
                [(UIWindowScene *)scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *error) {
                    NSLog(@"[OrientationLock] requestGeometryUpdate error: %@", error);
                }];
            }
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"OrientationLockDidChange" object:nil];
}

- (void)sliderChanged:(UISlider *)sender {
    UITableViewCell *cell = (UITableViewCell *)sender.superview.superview;
    UITableView *table = [self tableForCell:cell];
    NSIndexPath *ip = [table indexPathForCell:cell];
    if (!ip) return;
    NSDictionary *item = [self itemAtIndexPath:ip inTable:table];
    NSString *key = item[@"key"];
    float val = roundf(sender.value);
    if ([key isEqualToString:@"java.heap_memory"]) {
        WitchRamPlan plan = WitchResolveRamPlan();
        val = MIN(MAX(val, 384.0f), (float)WitchMaxHeapMBForNative(plan.nativeMB));
        setPrefInt(key, (NSInteger)val);
        sender.value = val;
    } else if ([key isEqualToString:@"java.native_memory"]) {
        const NSInteger maxNative = MAX((NSInteger)704, (NSInteger)((NSProcessInfo.processInfo.physicalMemory / 1048576) * 0.35));
        val = MIN(MAX(val, 704.0f), (float)maxNative);
        setPrefInt(key, (NSInteger)val);
        sender.value = val;
    } else if ([key isEqualToString:@"amethyst_bg_blur"]) {
        ThemeManager.shared.backgroundBlurIntensity = val;
    } else if ([item[@"key"] isEqualToString:@"amethyst_ui_opacity"]) {
        ThemeManager.shared.uiOpacity = val / 100.0;
    } else if ([item[@"key"] isEqualToString:@"amethyst_card_opacity"]) {
        ThemeManager.shared.cardOpacity = val / 100.0;
    } else if ([item[@"key"] isEqualToString:@"amethyst_ui_scale"]) {
        ThemeManager.shared.uiScale = val / 100.0;
    } else if ([item[@"key"] isEqualToString:@"amethyst_ui_border_radius"]) {
        // Setter persists, posts the targeted shell notification and
        // schedules one coalesced full broadcast — no extra debounce needed.
        ThemeManager.shared.uiBorderCornerRadius = val;
    } else if ([item[@"key"] isEqualToString:@"amethyst_ui_border_width"]) {
        // Shell outline thickness: ThemeManager stores it and broadcasts, and
        // updateShellBorderPath reads it back — dragging updates live.
        ThemeManager.shared.uiBorderWidth = val;
        [[NSUserDefaults standardUserDefaults] synchronize];
    } else if ([item[@"key"] isEqualToString:@"amethyst_shell_gap"] ||
               [item[@"key"] isEqualToString:@"amethyst_shell_inner_gap"]) {
        [[NSUserDefaults standardUserDefaults] setFloat:val forKey:item[@"key"]];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self broadcastThemeDebounced];
    } else if ([item[@"key"] isEqualToString:@"appearance.splash_blur"]) {
        [[NSUserDefaults standardUserDefaults] setFloat:val forKey:item[@"key"]];
        [[NSUserDefaults standardUserDefaults] synchronize];
    } else if ([item[@"key"] hasPrefix:@"amethyst_"] && [item[@"key"] hasSuffix:@"_blur"]) {
        // Save UI panel blur to NSUserDefaults — the store AmethystBlurView
        // actually reads. setPrefFloat would write the launcher plist and the
        // slider would appear dead.
        [[NSUserDefaults standardUserDefaults] setFloat:val forKey:item[@"key"]];
        [_panelBlur applyCurrentIntensity];
        [self refreshTableBackdrops];
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystBlurIntensityDidChangeNotification object:nil];
    } else {
        if (isPercentPrefKey(item[@"key"])) {
            // Percent slider, factor preference (see isPercentPrefKey).
            setPrefFloat(item[@"key"], val / 100.0f);
        } else {
            setPrefFloat(item[@"key"], val);
        }
        if ([item[@"key"] isEqualToString:@"video.resolution"]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:@"ResolutionDidChangeNotification" object:nil];
        } else if ([item[@"key"] isEqualToString:@"control.mouse_scale"] || [item[@"key"] isEqualToString:@"control.button_scale"] || [item[@"key"] isEqualToString:@"control.mouse_speed"] || [item[@"key"] isEqualToString:@"control.camera_sensitivity"]) {
            // Live update virtual mouse / button scale without relaunch
            [[NSNotificationCenter defaultCenter] postNotificationName:@"ControlScaleDidChangeNotification" object:nil];
            [[NSNotificationCenter defaultCenter] postNotificationName:@"MouseScaleDidChangeNotification" object:nil];
        }
        // Any *_blur slider drives realtime frosted surfaces; let them refresh.
        BOOL isBlurSlider = [item[@"key"] hasPrefix:@"amethyst_"] && [item[@"key"] hasSuffix:@"_blur"];
        BOOL isBorderWidth = [item[@"key"] isEqualToString:@"amethyst_ui_border_width"];
        if (isBorderWidth) {
            [self broadcastThemeDebounced];
        } else if (isBlurSlider) {
            [[NSNotificationCenter defaultCenter] postNotificationName:AmethystBlurIntensityDidChangeNotification object:nil];
        }
    }
    UILabel *valLabel = (UILabel *)[cell.contentView viewWithTag:101];
    valLabel.text = [NSString stringWithFormat:@"%.0f%@", val, item[@"suffix"] ?: @""];
}

- (void)sliderTouchEnded:(UISlider *)sender {
    UITableViewCell *cell = (UITableViewCell *)sender.superview.superview;
    UITableView *table = [self tableForCell:cell];
    NSIndexPath *ip = [table indexPathForCell:cell];
    if (!ip) return;
    NSDictionary *item = [self itemAtIndexPath:ip inTable:table];
    if ([item[@"key"] isEqualToString:@"java.heap_memory"] ||
        [item[@"key"] isEqualToString:@"java.native_memory"]) {
        WitchRamPlan plan = WitchResolveRamPlan();
        WitchStoreRamPlan(plan);
        [self reloadTables];
        return;
    }
    if ([item[@"key"] isEqualToString:@"amethyst_ui_scale"]) {
        // Scaling the window while the finger is still on this slider makes
        // the track move under the touch. Apply once the drag settles.
        [ThemeManager.shared applyUIScaleToAllWindows];
    } else if ([item[@"key"] isEqualToString:@"amethyst_card_opacity"]) {
        // Rebuild the visible cells so the settings table itself reflects the
        // new card background opacity immediately.
        [self reloadTables];
    }
}

// Coalesce rapid slider drags into one theme broadcast (a full shell
// relayout per tick saturates main and feels stuck).
- (void)broadcastThemeDebounced {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fireThemeBroadcast) object:nil];
    [self performSelector:@selector(fireThemeBroadcast) withObject:nil afterDelay:0.15];
}

- (void)fireThemeBroadcast {
    [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
}

- (void)textFieldChanged:(UITextField *)sender {
    UITableViewCell *cell = (UITableViewCell *)sender.superview.superview;
    UITableView *table = [self tableForCell:cell];
    NSIndexPath *ip = [table indexPathForCell:cell];
    if (!ip) return;
    NSDictionary *item = [self itemAtIndexPath:ip inTable:table];
    NSString *key = item[@"key"];
    NSString *value = sender.text ?: @"";
    setPrefObject(key, value);
    if ([key isEqualToString:kCurseForgeAPIKeyPrefKey]) {
        [CurseForgeService.shared setAPIKey:value];
    }
}

- (void)reloadTables {
    for (UITableView *tv in _pageTables) {
        [tv reloadData];
    }
}

- (void)showPickerForItem:(NSDictionary *)item fromTable:(UITableView *)table {
    NSString *requires = item[@"requires"];
    if ([requires isKindOfClass:[NSString class]] && !getPrefBool(requires)) return;
    NSArray *options = item[@"options"];
    if (![options isKindOfClass:[NSArray class]] || options.count == 0) {
        showDialog(@"No Options", @"No options available for this setting.");
        return;
    }
    id currentValueObj = getPrefObject(item[@"key"]) ?: item[@"default"];
    if ([item[@"key"] isEqualToString:@"launcher.logo_style"]) {
        currentValueObj = [LauncherLogoManager normalizedStyle:currentValueObj];
    }
    NSString *currentValue = [currentValueObj isKindOfClass:[NSString class]] ? currentValueObj : [currentValueObj description];

    NSMutableArray *opts = [NSMutableArray array];
    NSMutableArray *keys = [NSMutableArray array];
    NSInteger sel = NSNotFound;
    if ([options.firstObject isKindOfClass:[NSDictionary class]]) {
        for (NSDictionary *opt in options) {
            NSString *key = opt[@"key"];
            NSString *name = opt[@"name"];
            if (![key isKindOfClass:[NSString class]]) continue;
            [opts addObject:@{@"title": ([name isKindOfClass:[NSString class]] ? name : key)}];
            [keys addObject:key];
            if ([currentValue isEqualToString:key]) sel = keys.count - 1;
        }
    } else {
        for (NSString *opt in options) {
            if (![opt isKindOfClass:[NSString class]]) continue;
            NSString *display = [opt stringByReplacingCharactersInRange:NSMakeRange(0,1) withString:[[opt substringToIndex:1] capitalizedString]];
            [opts addObject:@{@"title": display}];
            [keys addObject:opt];
            if ([currentValue isEqualToString:opt]) sel = keys.count - 1;
        }
    }
    [AppSheet showOptionsWithTitle:item[@"label"] message:nil options:opts selectedIndex:sel selection:^(NSInteger idx) {
        NSString *key = keys[idx];
        setPrefObject(item[@"key"], key);
        if ([item[@"key"] isEqualToString:@"general.orientation_lock"]) {
            [self applyOrientationLock];
        } else if ([item[@"key"] isEqualToString:@"launcher.theme"]) {
            [self handleThemeChange:key];
        } else if ([item[@"key"] isEqualToString:@"launcher.language"]) {
            [self applyLanguageChange];
            return;
        } else if ([item[@"key"] isEqualToString:@"launcher.logo_style"]) {
            [LauncherLogoManager handleSelectedStyle:key];
        } else if ([item[@"key"] isEqualToString:@"general.mainsidebar_portrait"] ||
                   [item[@"key"] isEqualToString:@"general.mainsidebar_landscape"]) {
            // Main sidebar dock change: re-layout the root shell.
            [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
        }
        [self reloadTables];
    }];
    (void)table;
}

- (void)handleThemeChange:(NSString *)themeValue {
    UIUserInterfaceStyle style = UIUserInterfaceStyleUnspecified;
    if ([themeValue isEqualToString:@"Dark"]) {
        style = UIUserInterfaceStyleDark;
    } else if ([themeValue isEqualToString:@"Light"]) {
        style = UIUserInterfaceStyleLight;
    }
    [ThemeManager.shared applyInterfaceStyle:style];
    [ThemeManager.shared applyThemeToAllWindows];
    [self reloadTables];
}

- (UIColor *)colorFromHexString:(NSString *)hex {
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 6) {
        unsigned int rgb = 0;
        [[NSScanner scannerWithString:hex] scanHexInt:&rgb];
        return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0
                               alpha:1.0];
    }
    return ThemeManager.shared.accentColor;
}

#pragma mark - Export / Import Appearance

- (NSDictionary *)collectAppearanceData {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *colorKeys = @[@"amethyst_accent_color", @"amethyst_bg_color", @"amethyst_card_bg_color",
                           @"amethyst_sidebar_bg_color", @"amethyst_topbar_bg_color", @"amethyst_rightpanel_bg_color",
                           @"amethyst_text_color", @"amethyst_secondary_text_color"];

    NSMutableDictionary *dark = [NSMutableDictionary dictionary];
    NSMutableDictionary *light = [NSMutableDictionary dictionary];
    NSArray *modes = @[@YES, @NO];
    for (NSNumber *num in modes) {
        BOOL isDark = num.boolValue;
        NSString *suffix = isDark ? @"dark" : @"light";
        NSMutableDictionary *target = isDark ? dark : light;
        for (NSString *key in colorKeys) {
            NSString *modeKey = [key stringByAppendingFormat:@".%@", suffix];
            NSString *hex = [defaults stringForKey:modeKey];
            if (hex.length > 0) target[key] = hex;
        }
    }

    NSMutableDictionary *data = [NSMutableDictionary dictionary];
    data[@"format"] = @"amethyst-appearance";
    data[@"version"] = @3;
    data[@"dark"] = dark;
    data[@"light"] = light;

    if ([defaults objectForKey:@"amethyst_bg_blur"]) data[@"amethyst_bg_blur"] = @([defaults floatForKey:@"amethyst_bg_blur"]);
    if ([defaults objectForKey:@"amethyst_ui_opacity"]) data[@"amethyst_ui_opacity"] = @([defaults floatForKey:@"amethyst_ui_opacity"]);
    if ([defaults objectForKey:@"amethyst_card_opacity"]) data[@"amethyst_card_opacity"] = @([defaults floatForKey:@"amethyst_card_opacity"]);

    data[@"launcher.theme"] = getPrefObject(@"launcher.theme") ?: @"System";
    data[@"general.liquid_glass"] = @(getPrefBool(@"general.liquid_glass"));
    data[@"general.liquid_glass_buttons"] = @(getPrefBool(@"general.liquid_glass_buttons"));
    data[@"general.liquid_glass_use_cpu"] = @(getPrefBool(@"general.liquid_glass_use_cpu"));

    UIImage *bg = ThemeManager.shared.backgroundImage;
    if (bg) {
        NSData *png = UIImagePNGRepresentation(bg);
        if (png) {
            data[@"amethyst_bg_image_png"] = [png base64EncodedStringWithOptions:0];
        }
    }
    return data;
}

- (void)exportAppearance {
    NSDictionary *data = [self collectAppearanceData];
    NSData *json = [NSJSONSerialization dataWithJSONObject:data options:NSJSONWritingPrettyPrinted error:nil];
    if (!json) {
        showDialog(localize(@"Error", nil), localize(@"Could not create appearance file.", nil));
        return;
    }
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"amethyst-appearance.json"];
    [json writeToFile:path atomically:YES];

    UIActivityViewController *avc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        avc.popoverPresentationController.sourceView = self.view;
        avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    }
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)importAppearance {
    if (@available(iOS 14, *)) {
        UTType *jsonType = [UTType typeWithFilenameExtension:@"json"];
        UTType *themeType = [UTType typeWithFilenameExtension:@"amethystappearance"];
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[jsonType, themeType]];
        doc.delegate = self;
        doc.allowsMultipleSelection = NO;
        [self presentViewController:doc animated:YES completion:nil];
    } else {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc]
            initWithDocumentTypes:@[@"public.json"] inMode:UIDocumentPickerModeImport];
        doc.delegate = self;
        [self presentViewController:doc animated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [controller dismissViewControllerAnimated:YES completion:nil];
    NSURL *url = urls.firstObject;
    if (!url) return;

    if (self.importingFont) {
        self.importingFont = NO;
        NSError *ferr = nil;
        if ([[FontManager shared] importFontAtURL:url error:&ferr]) {
            [HapticManager.shared play:HapticTypeSuccess];
            showDialog(localize(@"appearance.launcher_font", nil), localize(@"appearance.font_imported", nil));
            [self reloadTables];
        } else {
            NSLog(@"[FontManager] import failed for %@: %@", url, ferr);
            showDialog(localize(@"Error", nil), ferr.localizedDescription ?: localize(@"appearance.font_failed", nil));
        }
        return;
    }

    BOOL accessing = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:nil];
    if (accessing) [url stopAccessingSecurityScopedResource];

    NSError *err = nil;
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&err] : nil;
    if (!data || !parsed) {
        NSLog(@"[ImportAppearance] read/parse failed for %@ (data=%lu bytes, err=%@, securityScoped=%d)", url, (unsigned long)data.length, err, accessing);
        showDialog(localize(@"Error", nil), localize(@"Could not read the appearance file.", nil));
        return;
    }
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        NSLog(@"[ImportAppearance] JSON root is not a dictionary: %@", [parsed class]);
        showDialog(localize(@"Error", nil), localize(@"Invalid appearance file.", nil));
        return;
    }
    [self applyAppearanceData:parsed];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [controller dismissViewControllerAnimated:YES completion:nil];
}

- (void)applyModeColors:(NSDictionary *)modeDict keys:(NSArray *)keys darkMode:(BOOL)dark theme:(ThemeManager *)theme {
    for (NSString *key in keys) {
        NSString *hex = modeDict[key];
        if (![hex isKindOfClass:[NSString class]] || hex.length == 0) continue;
        UIColor *color = [self colorFromHexString:hex];
        if ([key isEqualToString:@"amethyst_accent_color"]) {
            [theme applyAccentColor:color darkMode:dark];
        } else {
            [theme applyColor:color forKey:key darkMode:dark];
        }
    }
}

- (void)applyAppearanceData:(NSDictionary *)dict {
    ThemeManager *theme = ThemeManager.shared;

    NSArray *colorKeys = @[@"amethyst_accent_color", @"amethyst_bg_color", @"amethyst_card_bg_color",
                           @"amethyst_sidebar_bg_color", @"amethyst_topbar_bg_color", @"amethyst_rightpanel_bg_color",
                           @"amethyst_text_color", @"amethyst_secondary_text_color"];

    NSDictionary *dark = dict[@"dark"];
    NSDictionary *light = dict[@"light"];
    BOOL modeSplit = [dark isKindOfClass:[NSDictionary class]] && [light isKindOfClass:[NSDictionary class]];
    if (modeSplit) {
        [self applyModeColors:dark keys:colorKeys darkMode:YES theme:theme];
        [self applyModeColors:light keys:colorKeys darkMode:NO theme:theme];
    } else {
        for (NSString *key in colorKeys) {
            NSString *hex = dict[key];
            if (![hex isKindOfClass:[NSString class]] || hex.length == 0) continue;
            UIColor *color = [self colorFromHexString:hex];
            if ([key isEqualToString:@"amethyst_accent_color"]) {
                [theme applyAccentColor:color darkMode:YES];
                [theme applyAccentColor:color darkMode:NO];
            } else {
                [theme applyColor:color forKey:key darkMode:YES];
                [theme applyColor:color forKey:key darkMode:NO];
            }
        }
    }

    if ([dict objectForKey:@"amethyst_bg_blur"]) {
        theme.backgroundBlurIntensity = [dict[@"amethyst_bg_blur"] floatValue];
    }
    if ([dict objectForKey:@"amethyst_ui_opacity"]) {
        theme.uiOpacity = [dict[@"amethyst_ui_opacity"] floatValue];
    }
    if ([dict objectForKey:@"amethyst_card_opacity"]) {
        theme.cardOpacity = [dict[@"amethyst_card_opacity"] floatValue];
    }

    NSString *imgB64 = dict[@"amethyst_bg_image_png"];
    if ([imgB64 isKindOfClass:[NSString class]] && imgB64.length > 0) {
        NSData *png = [[NSData alloc] initWithBase64EncodedString:imgB64 options:0];
        UIImage *image = [UIImage imageWithData:png];
        if (image) {
            NSString *imgPath = amethyst_hidden_path(@"amethyst_bg.png");
            [UIImagePNGRepresentation(image) writeToFile:imgPath atomically:YES];
            [[NSUserDefaults standardUserDefaults] setObject:imgPath forKey:@"amethyst_bg_image"];
            theme.backgroundImage = image;
        }
    }

    id themeVal = dict[@"launcher.theme"];
    if ([themeVal isKindOfClass:[NSString class]] && [themeVal length] > 0) {
        setPrefObject(@"launcher.theme", themeVal);
        [self handleThemeChange:themeVal];
    }

    id liquidGlass = dict[@"general.liquid_glass"];
    if ([liquidGlass isKindOfClass:[NSNumber class]]) {
        setPrefBool(@"general.liquid_glass", [liquidGlass boolValue]);
        [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
    }
    id liquidGlassButtons = dict[@"general.liquid_glass_buttons"];
    if ([liquidGlassButtons isKindOfClass:[NSNumber class]]) {
        setPrefBool(@"general.liquid_glass_buttons", [liquidGlassButtons boolValue]);
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
    }
    id liquidGlassUseCPU = dict[@"general.liquid_glass_use_cpu"];
    if ([liquidGlassUseCPU isKindOfClass:[NSNumber class]]) {
        setPrefBool(@"general.liquid_glass_use_cpu", [liquidGlassUseCPU boolValue]);
        [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
    }

    [theme applyThemeToAllWindows];
    [self reloadTables];
    showDialog(localize(@"Imported", nil), localize(@"Appearance settings imported.", nil));
}

- (void)showColorPickerForKey:(NSString *)key label:(NSString *)label {
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.title = label;
    picker.supportsAlpha = NO;

    UIColor *current = [self colorForKey:key];
    if (CGColorGetAlpha(current.CGColor) > 0) {
        picker.selectedColor = current;
    }

    self.pendingColorPickCallback = ^(UIColor *color) {
        if ([key isEqualToString:@"amethyst_accent_color"]) {
            [ThemeManager.shared applyAccentColor:color];
        } else {
            [ThemeManager.shared applyColor:color forKey:key];
        }
        [self reloadTables];
    };

    [self presentViewController:picker animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)picker {
    if (self.pendingColorPickCallback) {
        self.pendingColorPickCallback(picker.selectedColor);
        self.pendingColorPickCallback = nil;
    }
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)picker {
    if (self.pendingColorPickCallback) {
        self.pendingColorPickCallback(picker.selectedColor);
        self.pendingColorPickCallback = nil;
    }
}

- (void)showImagePicker {
    [AppSheet showOptionsWithTitle:localize(@"Background", nil) message:nil options:@[
        @{@"title": localize(@"Choose Image from Library", nil), @"icon": @"photo"},
        @{@"title": localize(@"Choose Video from Library", nil), @"icon": @"video"},
        @{@"title": localize(@"Remove Background", nil), @"icon": @"trash", @"destructive": @YES},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0) [self openPhotoLibraryWithFilter:[PHPickerFilter imagesFilter]];
        else if (idx == 1) [self openPhotoLibraryWithFilter:[PHPickerFilter videosFilter]];
        else [self removeBackgroundImage];
    }];
}

- (void)showSplashPicker {
    [AppSheet showOptionsWithTitle:localize(@"appearance.splash_background", nil)
                           message:[self splashMediaStatus]
                           options:@[
        @{@"title": localize(@"Choose Image from Library", nil), @"icon": @"photo"},
        @{@"title": localize(@"Choose Video from Library", nil), @"icon": @"video"},
        @{@"title": localize(@"Remove Background", nil), @"icon": @"trash", @"destructive": @YES},
        @{@"title": localize(@"Done", nil), @"icon": @"checkmark"},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0) {
            self.splashPicking = YES;
            [self openPhotoLibraryWithFilter:[PHPickerFilter imagesFilter]];
        } else if (idx == 1) {
            self.splashPicking = YES;
            [self openPhotoLibraryWithFilter:[PHPickerFilter videosFilter]];
        } else if (idx == 2) {
            [self clearSplashMedia];
        }
    }];
}

- (NSString *)splashMediaStatus {
    NSString *directory = WitchSplashDirectoryPath();
    NSString *kind = WitchSplashMediaKindInDirectory(directory);
    if (!kind) kind = WitchSplashBundleMediaKind();
    if ([kind isEqualToString:@"video"]) return localize(@"splash.status_video", nil);
    if ([kind isEqualToString:@"image"]) return localize(@"splash.status_image", nil);
    return localize(@"splash.status_none", nil);
}

- (void)clearSplashMedia {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *directory = WitchSplashDirectoryPath();
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."]) continue;
        [fm removeItemAtPath:[directory stringByAppendingPathComponent:name] error:nil];
    }
    [HapticManager.shared play:HapticTypeLight];
    [self reloadTables];
}

- (void)saveSplashMediaFromURL:(NSURL *)url preferredExtension:(NSString *)preferredExtension {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *directory = WitchSplashDirectoryPath();
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray<NSString *> *contents = [fm contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *name in contents) {
        if ([name hasPrefix:@"."]) continue;
        [fm removeItemAtPath:[directory stringByAppendingPathComponent:name] error:nil];
    }
    NSString *ext = url.pathExtension.lowercaseString;
    if (![WitchSplashAllowedExtensions() containsObject:ext]) {
        ext = preferredExtension;
    }
    NSString *dest = [directory stringByAppendingPathComponent:[@"splash" stringByAppendingPathExtension:ext]];
    BOOL access = [url startAccessingSecurityScopedResource];
    NSError *copyError = nil;
    BOOL ok = [fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&copyError];
    if (!ok) {
        NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&copyError];
        if (data) {
            ok = [data writeToFile:dest atomically:YES];
        }
    }
    if (access) [url stopAccessingSecurityScopedResource];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok) {
            NSLog(@"[saveSplashMedia] copy failed: %@ (source: %@)", copyError, url);
            showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
            return;
        }
        [HapticManager.shared play:HapticTypeSuccess];
        [self reloadTables];
    });
}

- (void)saveSplashImage:(UIImage *)image {
    NSString *directory = WitchSplashDirectoryPath();
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray<NSString *> *contents = [fm contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *name in contents) {
        if ([name hasPrefix:@"."]) continue;
        [fm removeItemAtPath:[directory stringByAppendingPathComponent:name] error:nil];
    }
    NSString *dest = [directory stringByAppendingPathComponent:@"splash.png"];
    [UIImagePNGRepresentation(image) writeToFile:dest atomically:YES];
    [HapticManager.shared play:HapticTypeSuccess];
    [self reloadTables];
}

- (void)handleSplashResults:(NSArray<PHPickerResult *> *)results {
    PHPickerResult *result = results.firstObject;
    NSItemProvider *provider = result.itemProvider;
    if (!provider) return;
    if ([provider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier
                                        completionHandler:^(NSURL *url, NSError *error) {
            if (url) {
                [self saveSplashMediaFromURL:url preferredExtension:@"mp4"];
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
            });
        }];
        return;
    }
    if ([provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier
                                        completionHandler:^(NSURL *url, NSError *error) {
            if (url) {
                [self saveSplashMediaFromURL:url preferredExtension:@"png"];
                return;
            }
            [provider loadObjectOfClass:[UIImage class]
                    completionHandler:^(id<NSItemProviderReading> object, NSError *loadError) {
                UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
                if (image) {
                    dispatch_async(dispatch_get_main_queue(), ^{ [self saveSplashImage:image]; });
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
                    });
                }
            }];
        }];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
    });
}

- (void)openPhotoLibraryWithFilter:(PHPickerFilter *)filter {
    if (@available(iOS 14, *)) {
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        config.filter = filter;
        config.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    } else {
        UIImagePickerController *picker = [[UIImagePickerController alloc] init];
        picker.delegate = self;
        picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
        picker.allowsEditing = NO;
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) return;
    if (self.splashPicking) {
        self.splashPicking = NO;
        [self handleSplashResults:results];
        return;
    }

    PHPickerResult *result = results.firstObject;
    NSItemProvider *provider = result.itemProvider;
    if ([provider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *error) {
            if (error || !url) return;
            NSString *destPath = amethyst_hidden_path(@"amethyst_bg.mp4");
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:destPath error:nil];
            BOOL access = [url startAccessingSecurityScopedResource];
            NSError *copyError = nil;
            BOOL ok = [fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:destPath] error:&copyError];
            if (!ok) {
                NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&copyError];
                if (data) {
                    ok = [data writeToFile:destPath atomically:YES];
                }
            }
            if (access) [url stopAccessingSecurityScopedResource];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!ok) {
                    NSLog(@"[saveBackgroundVideo] copy failed in provider handler: %@ (source: %@)", copyError, url);
                    showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
                    return;
                }
                ThemeManager.shared.backgroundVideoURL = [NSURL fileURLWithPath:destPath];
                [ThemeManager.shared broadcastThemeChange];
            });
        }];
    } else {
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
            if (error || !object) return;
            UIImage *image = (UIImage *)object;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self saveBackgroundImage:image];
            });
        }];
    }
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (self.splashPicking) {
        self.splashPicking = NO;
        NSURL *videoURL = info[UIImagePickerControllerMediaURL];
        if (videoURL) {
            [self saveSplashMediaFromURL:videoURL preferredExtension:@"mp4"];
            return;
        }
        UIImage *image = info[UIImagePickerControllerOriginalImage];
        if (image) [self saveSplashImage:image];
        return;
    }
    if (picker.mediaTypes.count > 1 || [picker.mediaTypes.firstObject isEqualToString:UTTypeMovie.identifier]) {
        NSURL *videoURL = info[UIImagePickerControllerMediaURL];
        if (videoURL) {
            [self saveBackgroundVideo:videoURL];
            return;
        }
    }
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    if (image) {
        [self saveBackgroundImage:image];
    }
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)saveBackgroundImage:(UIImage *)image {
    NSString *imgPath = amethyst_hidden_path(@"amethyst_bg.png");
    [UIImagePNGRepresentation(image) writeToFile:imgPath atomically:YES];

    ThemeManager.shared.backgroundImage = image;
    [[NSUserDefaults standardUserDefaults] setObject:imgPath forKey:@"amethyst_bg_image"];
    [ThemeManager.shared broadcastThemeChange];
}

- (void)saveBackgroundVideo:(NSURL *)videoURL {
    NSString *destPath = amethyst_hidden_path(@"amethyst_bg.mp4");

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:destPath error:nil];

    BOOL access = [videoURL startAccessingSecurityScopedResource];
    NSError *error = nil;
    BOOL ok = [fm copyItemAtURL:videoURL toURL:[NSURL fileURLWithPath:destPath] error:&error];
    if (!ok) {
        NSLog(@"[saveBackgroundVideo] copyItemAtURL failed: %@ (source: %@)", error, videoURL);
        NSData *data = [NSData dataWithContentsOfURL:videoURL options:0 error:&error];
        if (data) {
            ok = [data writeToFile:destPath atomically:YES];
        }
        if (!ok) NSLog(@"[saveBackgroundVideo] data fallback failed: %@", error);
    }
    if (access) [videoURL stopAccessingSecurityScopedResource];

    if (!ok) {
        showDialog(localize(@"Error", nil), localize(@"Could not copy the video. Please try another file.", nil));
        return;
    }
    ThemeManager.shared.backgroundVideoURL = [NSURL fileURLWithPath:destPath];
    [ThemeManager.shared broadcastThemeChange];
}

- (void)removeBackgroundImage {
    ThemeManager.shared.backgroundImage = nil;
    ThemeManager.shared.backgroundVideoURL = nil;

    NSString *imgPath = amethyst_hidden_path(@"amethyst_bg.png");
    [[NSFileManager defaultManager] removeItemAtPath:imgPath error:nil];
    NSString *videoPath = amethyst_hidden_path(@"amethyst_bg.mp4");
    [[NSFileManager defaultManager] removeItemAtPath:videoPath error:nil];

    [ThemeManager.shared broadcastThemeChange];
}

- (void)resetAppearance {
    // Appearance rows backed by the launcher preference plist or other
    // stores were skipped before, so a reset only reverted part of the tab.
    setPrefObject(@"general.liquid_glass", @NO);
    setPrefObject(@"general.liquid_glass_buttons", @NO);
    setPrefObject(@"general.liquid_glass_use_cpu", @NO);
    setPrefObject(@"general.mainsidebar_portrait", @"bottom");
    setPrefObject(@"general.mainsidebar_landscape", @"left");
    setPrefObject(@"appearance.launch_splash", @NO);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"appearance.splash_blur"];
    [[FontManager shared] useSystemFont];

    [ThemeManager.shared resetAppearance];

    [[NSNotificationCenter defaultCenter] postNotificationName:LiquidGlassDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:AmethystButtonGlassDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:ThemeDidChangeNotification object:nil];
    [self reloadTables];
}

- (void)navigateToVC:(NSString *)vcName title:(NSString *)title {
    if ([vcName isEqualToString:@"WitchGuideViewController"]) {
        MainCoordinator *coordinator = self.coordinator;
        UIViewController *presenter = self.navigationController ?: self;
        [presenter dismissViewControllerAnimated:YES completion:^{
            [coordinator replayGuideTour];
        }];
        return;
    }
    Class vcClass = NSClassFromString(vcName);
    if (!vcClass) {
        showDialog(localize(@"Not Available", nil), [NSString stringWithFormat:localize(@"%@ is not available in this build.", nil), title]);
        return;
    }
    UIViewController *vc = [[vcClass alloc] init];
    if (vc) {
        vc.title = title;

        if ([vc isKindOfClass:[CustomControlsViewController class]]) {
            CustomControlsViewController *ccvc = (CustomControlsViewController *)vc;
            ccvc.modalPresentationStyle = UIModalPresentationOverFullScreen;
            ccvc.setDefaultCtrl = ^(NSString *name){
                setPrefObject(@"control.default_ctrl", name);
            };
            ccvc.getDefaultCtrl = ^{
                return getPrefObject(@"control.default_ctrl");
            };
            [self presentViewController:ccvc animated:YES completion:nil];
            return;
        }

        if (self.navigationController) {
            [self.navigationController pushViewController:vc animated:YES];
        } else {
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            nav.modalPresentationStyle = UIModalPresentationFormSheet;
            [self presentViewController:nav animated:YES completion:nil];
        }
    } else {
        showDialog(localize(@"Error", nil), [NSString stringWithFormat:localize(@"Failed to create %@.", nil), title]);
    }
}

- (void)resetSettings {
    [AppSheet showConfirmWithTitle:localize(@"Reset Settings", nil) message:localize(@"Are you sure you want to reset all settings to default?", nil) confirmTitle:localize(@"Reset", nil) destructive:YES onConfirm:^{
        loadPreferences(YES);
        loadPreferences(NO);
        [ThemeManager.shared applyInterfaceStyle:UIUserInterfaceStyleUnspecified];
        [ThemeManager.shared applyThemeToAllWindows];
        [self resetAppearance];
        [self buildSections];
        [self reloadTables];
    }];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end

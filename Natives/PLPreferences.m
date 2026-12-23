#import "LauncherPreferences.h"
#import "PLPreferences.h"
#import "UIKit+hook.h"
#import "WitchBranchDefaults.h"
#import "config.h"
#import "utils.h"
#import "ZinkConfig.h"

@interface PLPreferences()
@end

@implementation PLPreferences

+ (id)defaultPrefForGlobal:(BOOL)global {
    // Match the region's usual unit instead of forcing Celsius on users who
    // read Fahrenheit. NSLocaleCountryCode works back to the deployment target.
    NSString *country = [[NSLocale.currentLocale objectForKey:NSLocaleCountryCode] uppercaseString];
    NSString *defaultWidgetTempUnit = [country isEqualToString:@"US"] ? @"f" : @"c";
    // Preferences that can be isolated
    NSMutableDictionary<NSString *, NSMutableDictionary *> *defaults = @{
        @"general": @{
            @"check_sha": @YES,
            @"cosmetica": @YES,
            @"debug_logging": @(WitchFeatureDefaultEnabled(@"logs")),
            @"liquid_glass": @NO,
            @"liquid_glass_buttons": @NO,
            @"liquid_glass_use_cpu": @NO,
            @"auto_hide_launching": @YES,
            @"widget_menu": @NO,
            @"widget_design": @"sleek-compact",
            @"widget_show_fps": @YES,
            @"widget_show_low1": @YES,
            @"widget_show_low01": @NO,
            @"widget_show_frametime": @YES,
            @"widget_show_fps_graph": @YES,
            @"widget_graph_style": @"line",
            @"widget_window": @(30),
            @"widget_low_window": @(30),
            @"widget_low_mode": @"average",
            @"widget_include_fg": @NO,
            @"widget_target_fps": @(60),
            @"widget_show_target": @YES,
            @"widget_usage_warn": @(75),
            @"widget_usage_critical": @(90),
            @"widget_fps_warn": @(55),
            @"widget_fps_critical": @(30),
            @"widget_soc_temp_warn": @(75),
            @"widget_soc_temp_critical": @(90),
            @"widget_batt_temp_warn": @(38),
            @"widget_batt_temp_critical": @(42),
            @"widget_batt_warn": @(20),
            @"widget_batt_critical": @(10),
            @"widget_ping_good": @(50),
            @"widget_ping_warn": @(100),
            @"widget_show_cores": @NO,
            @"widget_show_thermal": @NO,
            @"widget_show_ping": @NO,
            @"widget_show_network": @NO,
            @"widget_ping_target": @"1.1.1.1:443",
            @"widget_show_cpu": @NO,
            @"widget_show_gpu": @NO,
            @"widget_show_temp": @NO,
            @"widget_temp_unit": defaultWidgetTempUnit,
            @"widget_show_batt": @NO,
            @"widget_show_fgfps": @NO,
            @"widget_show_clock": @NO,
            @"widget_show_lowpower": @NO,
            @"widget_bg_opacity": @(40),
            @"widget_ram_style": @"none",
            @"widget_cpu_style": @"percent",
            @"widget_scale": @(100),
            @"widget_position": @"",
            @"mainsidebar_portrait": @"bottom",
            @"mainsidebar_landscape": @"left",
            @"profile_tabbar_portrait": @"bottom",
            @"profile_tabbar_landscape": @"left",
            @"profile_tabbar": @"",
            @"orientation_lock": @"off",
            @"lock_landscape": @NO,
            @"overlay_log_in_game": @NO,
            // Slow auto-roll of the log text (splash panel + in-game overlay).
            @"log_auto_scroll": @YES,
            @"log_scroll_speed": @(1.0),
            // Marquee for any single-line label whose text is wider than the
            // label (Settings > Appearance). Off by default; opt-in.
            @"marquee_enabled": @NO,
        }.mutableCopy,
        @"profile": @{
            // Legacy tab-bar position. The live setting is the per-orientation
            // general.profile_tabbar_portrait / _landscape pair; this key is
            // kept so old configs migrate without missing-preference warnings.
            @"tabbar_position": @""
        }.mutableCopy,
        @"video": @{ // Video & Audio
            @"renderer": @"auto",
            @"resolution": @(100),
            @"graphics_backend_forcing": @"auto",
            @"performance_hud": @NO,
            @"fullscreen_airplay": @YES,
            @"silence_other_audio": @NO,
            @"silence_with_switch": @NO,
            @"allow_microphone": @NO,
            @"microphone_source": @"auto",
            @"moltenvk_version": @"1.4",
            @"ltw_angle_backend": @"vulkan",
            // Frame pacing. Both default OFF = no launcher-side lock, so the
            // game is free to run up to the hardware/display ceiling.
            @"vsync": @NO,
            @"max_framerate": @"0",
            // Uncapped present: lets the render loop run faster than the panel
            // refresh; frames that find no drawable are dropped at present
            // time. Default ON so no renderer is pinned to the panel refresh
            // by -[CAMetalLayer nextDrawable].
            @"uncapped": @YES
        }.mutableCopy,
        @"control": @{
            @"default_ctrl": @"default.json",
            @"control_safe_area": UIApplication.sharedApplication ? NSStringFromUIEdgeInsets(getDefaultSafeArea()) : @"",
            @"default_gamepad_ctrl": @"default.json",
            @"controller_type": @"xbox",
            @"hardware_hide": @YES,
            @"recording_hide": @YES,
            @"gesture_mouse": @YES,
            @"gesture_hotbar": @YES,
            @"gesture_hold": @YES,
            @"doubletap_offhand": @YES,
            @"keyboard_editing_toolbar": @NO,
            // Language of the hardware keyboard: "auto" follows the layout the
            // system reports, "vi" always applies the Vietnamese (Telex) rules
            // and "en" never does.
            @"keyboard_input_mode": @"auto",
            @"two_finger_keyboard": @NO,
            @"floating_keyboard": @NO,
            @"floating_keyboard_frame": @"",
            @"disable_haptics": @NO,
            @"slideable_hotbar": @YES,
            @"press_duration": @(400),
            @"show_taps": @NO,
            @"show_taps_style": @"dot",
            @"button_scale": @(100),
            @"mouse_scale": @(100),
            @"mouse_speed": @(100),
            @"camera_sensitivity": @(100),
            @"virtmouse_enable": @NO,
            @"virtmouse_cursor": @"default",
            @"gyroscope_enable": @NO,
            @"gyroscope_invert_x_axis": @NO,
            @"gyroscope_sensitivity": @(100),
            @"gamepad_sensitivity": @(100),
            @"cursor_types_enabled": @YES,
            @"cursortype_normal_enabled": @YES,
            @"cursortype_normal_cursor": @"default",
            @"cursortype_link_enabled": @YES,
            @"cursortype_link_cursor": @"default",
            @"cursortype_text_enabled": @YES,
            @"cursortype_text_cursor": @"default",
            @"cursortype_busy_enabled": @YES,
            @"cursortype_busy_cursor": @"default",
            @"cursortype_working_enabled": @YES,
            @"cursortype_working_cursor": @"default",
            @"cursortype_precision_enabled": @YES,
            @"cursortype_precision_cursor": @"default",
            @"cursortype_unavailable_enabled": @YES,
            @"cursortype_unavailable_cursor": @"default",
            @"cursortype_vresize_enabled": @YES,
            @"cursortype_vresize_cursor": @"default",
            @"cursortype_hresize_enabled": @YES,
            @"cursortype_hresize_cursor": @"default",
            @"cursortype_diagonal_enabled": @YES,
            @"cursortype_diagonal_cursor": @"default",
            @"cursortype_move_enabled": @YES,
            @"cursortype_move_cursor": @"default",
            @"cursortype_help_enabled": @YES,
            @"cursortype_help_cursor": @"default",
            @"cursortype_hidden_enabled": @YES,
            @"cursortype_hidden_cursor": @"default"
        }.mutableCopy,
        @"appearance": @{
            @"launch_splash": @NO,
        }.mutableCopy,
        @"java": @{
            @"java_homes": @{
                @"0": @{
                    @"1_16_5_older": @"8",
                    @"1_17_newer": @"17",
                    @"execute_jar": @"8"
                }.mutableCopy,
                @"8": @"internal",
                @"17": @"internal",
                @"21": @"internal",
                @"25": @"internal"
            }.mutableCopy,
            @"java_args": @"",
            @"env_variables": @"",
            @"lwjgl_version": @"(auto)",
            @"auto_ram": @(!getEntitlementValue(@"com.apple.private.memorystatus")),
            @"heap_memory": [NSNumber numberWithFloat:roundf((NSProcessInfo.processInfo.physicalMemory / 1048576) * 0.25)],
            @"native_memory": @832,
            @"allocated_memory": [NSNumber numberWithFloat:roundf((NSProcessInfo.processInfo.physicalMemory / 1048576) * 0.25) + 832],
            // JDK 8 code cache (MB): pre-committed at VM init so the classic
            // JIT path never needs a mid-load expansion (which failed on iOS).
            // Auto keeps the previous fixed 128 MB pre-commit; turning it off
            // uses code_cache_size (32..512 MB).
            @"code_cache_auto": @YES,
            @"code_cache_size": @(128)
        }.mutableCopy,
        @"mobileglues": @{
            // Backend picker is the single source of truth:
            // tgles = TGLES (off), metal = ANGLE Metal, vulkan = ANGLE Vulkan.
            // enable_angle is kept as a mirrored legacy key for old configs.
            // Default = ANGLE Vulkan (the only working backend right now).
            @"enable_angle": @YES,
            @"angle_backend": @"vulkan",
            @"enable_no_error": @(2),
            @"enable_ext_timer_query": @YES,
            @"enable_ext_compute_shader": @NO,
            @"enable_ext_direct_state_access": @YES,
            @"enable_ext_gl43": @NO,
            @"max_glsl_cache_size": @(30),
            @"multidraw_mode": @(0),
            @"angle_depth_clear_fix_mode": @(0),
            @"custom_gl_version": @(0),
            @"fsr1_setting": @(0)
        }.mutableCopy,
        // FidelityFX bridge (Natives/upscaler/ + fsr3-agent). Section and every
        // key MUST exist here or setObject silently drops writes (see the tglmt
        // note above) — the picker then always reverts to Off.
        @"fsr3": @{
            // 0 = off, 1 = FSR1, 2 = FSR2, 3 = FSR3 Upscaler.
            @"upscaler": @(0),
            // Frame generation is independent and can run together with the
            // upscaler (upscale first, then interpolate the upscaled frame).
            @"framegen": @NO,
            // Frame generation multiplier: frames displayed per real frame
            // (2 = classic x2, one generated frame; supports 2/3/4/6).
            @"framegen_multiplier": @(2),
            // Render resolution scale 0.25..1.0 (only used by the upscaler).
            @"resolution_scale": @(1.0),
            // RCAS sharpening 0..1 for the FSR1/FSR2/FSR3 dispatches.
            @"sharpness": @(0.6),
            // Perf measurement probe bitmask for the FidelityFX bridge
            // (1=skip OF, 2=OF every frame, 4=skip interpolation,
            // 8=skip gen present, 12=FG GPU bypass). 0 = production.
            @"probe": @(0),
            // Sub-pixel TAA jitter for the FidelityFX temporal accumulation:
            // the scene is rendered at a different sub-pixel position every
            // frame so the accumulation can resolve the aliasing instead of
            // blurring it. Only used by FSR2 / FSR3 Upscaler.
            @"jitter": @YES
        }.mutableCopy,
        @"zink": @{
            @"optimization_level": @(-1),
            @"gl_override": @(0),
            @"enable_gl_thread": @YES,
            @"glsl_cache_size": @(32),
            @"api_features": @(0xFFFFFFFF),
            @"mesa_version": @"25.0.7"
        }.mutableCopy,
        @"mobilegl": @{
            @"backend_type": @"DirectVulkan",
            @"angle_backend": @"tgles",
            @"disable_timer_query": @NO,
            @"disable_subgroup": @NO,
            @"advertise_fp64": @NO,
            @"frames_in_flight": @(3),
            @"vma_block_size": @(32),
            @"large_buffer_adopt_size": @(4),
            @"coherent_as_flush": @NO,
            @"async_shader_compile": @(0),
            @"shader_cache": @(0),
            @"r11g11b10f_fallback": @NO
        }.mutableCopy,
        // SimpleFPEWrapper (fixed-function OpenGL -> GLES) over any EGL
        // renderer (MobileGL, MobileGlues, ANGLE, LTW, Mesa EGL).
        // Global default; each profile can override with its "simplefpe" key.
        // Key MUST exist here or setObject silently drops writes.
        @"simplefpe": @{
            @"enabled": @NO
        }.mutableCopy,
        // Renderer TGLMT (libtglmt.dylib). Key PHẢI có sẵn ở đây, nếu không
        // PLPreferences setObject sẽ không tạo được mục mới và setting ghi im lặng.
        // Env do TGLMTConfig apply khi khởi động game (không phải lúc bấm UI).
        @"tglmt": @{
            @"diag": @NO,
            @"frames_in_flight": @(4),
            @"buf_pool_slots": @(4),
            @"pool_mb": @(192)
        }.mutableCopy,
        @"gl4metal": @{
            @"disable_metal4": @NO,
            @"diagnostics": @NO,
            @"dump_shaders": @NO,
            @"trace_metal4": @NO,
            @"trace_memory": @NO,
            @"trace_buffer_uploads": @NO,
            @"trace_render_passes": @NO,
            @"trace_render_pass_details": @NO,
            @"trace_render_pass_transitions": @NO,
            @"trace_draw_buffers": @NO,
            @"trace_draw_labels": @NO,
            @"trace_texture_copies": @NO,
            @"trace_texture_swizzle": @NO,
            @"trace_fbo_map": @NO,
            @"validate_vertex_fetch": @NO,
            @"trace_vertex_bindings": @NO,
            @"trace_vertex_fetch": @NO,
            @"trace_vertex_samplers": @NO,
            @"trace_fragment_samplers": @NO
        }.mutableCopy,
        @"witch": @{
            @"server_enabled": @YES,
            @"proxy_base_url": @"",
            @"proxy_token": @"",
            @"proxy_hmac": @"",
            @"curseforge_source": @"server",
            @"curseforge_own_key": @"",
            @"ai_enabled": @YES,
            @"ai_source": @"server",
            @"ai_own_key": @"",
            @"ai_own_base": @"",
            @"ai_own_model": @"",
            @"ai_language": @"auto"
        }.mutableCopy,
        @"backup": @{
            @"enabled": @NO,
            @"auto_interval_hours": @(24),
            @"auto_launch": @YES,
            @"auto_exit": @YES,
            @"auto_open": @NO,
            @"auto_schedule": @YES,
            @"retention": @(10),
            @"scope_paths": @[],
            @"folder_bookmark": @"",
            @"webdav_url": @"",
            @"webdav_username": @"",
            @"gdrive_folderID": @"",
            @"dest_folder_enabled": @NO,
            @"dest_webdav_enabled": @NO,
            @"dest_gdrive_enabled": @NO,
            @"dest_onedrive_enabled": @NO,
            @"dest_dropbox_enabled": @NO
        }.mutableCopy,
        @"internal": @{
            @"isolated": @NO,
            @"latest_version": [NSDictionary new]
        }.mutableCopy
    }.mutableCopy;

    if (global) {
        // Preferences that cannot be isolated
        NSDictionary *general = @{
            @"game_directory": @"default",
            @"orientation_lock": @"off"
        };
        [defaults[@"general"] addEntriesFromDictionary:general];
        defaults[@"debug"] = @{
            @"debug_always_attached_jit": @NO,
            @"debug_mirror_mapped_code_cache": @(-1),
            @"debug_force_txm": @NO,
            @"debug_skip_wait_jit": @NO,
            @"debug_hide_home_indicator": @NO,
            @"debug_ipad_ui": @(realUIIdiom == UIUserInterfaceIdiomPad),
            @"debug_auto_correction": @YES,
            @"debug_render_log": @(WitchFeatureDefaultEnabled(@"logs")),
            @"mem_sample_log": @(WitchFeatureDefaultEnabled(@"logs")),
            @"debug_server_enabled": @NO,
            @"debug_server_port": @(9090),
            @"debug_server_token": @"",
            @"debug_server_localhost_only": @NO
        }.mutableCopy;
        defaults[@"perf"] = @{
            // Auto-recording defaults OFF; manual recording from the in-game
            // menu is always available.
            @"record": @NO,
            @"metric_fps": @YES,
            @"metric_cpu": @YES,
            @"metric_gpu": @YES,
            @"metric_ram": @YES,
            @"metric_devram": @YES,
            @"metric_battery": @YES,
            @"metric_battemp": @YES,
            @"metric_thermal": @YES
        }.mutableCopy;
        // F3 debug overlay metadata (javaagent patches the game's debug screen
        // so the launcher cannot set these at runtime; all feed JVM -D flags).
        defaults[@"f3"] = @{
            @"enabled": @YES,
            @"show_chip": @YES,
            @"show_ios": @YES,
            @"show_launcher_name": @YES,
            @"show_launcher_version": @YES,
            @"show_build": @YES,
            @"show_build_type": @YES
        }.mutableCopy;
        defaults[@"launcher"] = @{
            @"language": @"auto",
            @"theme": @"System",
            @"logo_style": (CONFIG_RELEASE ? @"purple" : @"dev"),
            @"update_channel": @(0)
        }.mutableCopy;
        defaults[@"witch"][@"update_last_prompt"] = @(0);
        defaults[@"witch"][@"update_repo"] = @"";
        defaults[@"witch"][@"update_auto_check"] = @YES;
        defaults[@"curseforge"] = @{
            @"api_key": @""
        }.mutableCopy;
        defaults[@"warnings"] = @{
            @"local_warn": @YES,
            // YES = never show the in-game RAM-full warning dialog. Settable
            // from Settings > Game and from the dialog's own checkbox;
            // turning it back OFF in Settings re-enables the dialog.
            @"ram_never_warn": @NO
        }.mutableCopy;
        // TODO: isolate this or add account picker into profile editor(?)
        defaults[@"internal"][@"selected_account"] = @"";
        defaults[@"internal"][@"ely_client_token"] = @"";
        defaults[@"internal"][@"mod_loader"] = @"Vanilla";
    }

    return defaults;
}

+ (id)getPreference:(NSString *)key from:(NSDictionary *)pref {
    for (NSDictionary *section in pref.allValues) {
        if ([section isKindOfClass:NSDictionary.class] && section[key]) {
            return section[key];
        }
    }
    return nil;
}

+ (id)getOldLayoutPreference:(NSString *)key from:(NSDictionary *)pref {
    // Find preference in the root dictionary first
    if (pref[key]) {
        return pref[key];
    }
    // Find preference in subdictionaries
    id value = [self getPreference:key from:pref];
    if (!value) {
        NSLog(@"[PLPreferences] Migrator could not find preference %@", key);
    }
    return value;
}

- (id)initWithGlobalPath:(NSString *)path {
    self = [super init];
    self.globalPath = path;
    self.globalPref = [NSMutableDictionary dictionaryWithContentsOfFile:path];
    [self saveGlobalPref];
    return self;
}

- (id)initWithAutomaticMigrator {
    self = [super init];
    self.globalPath = amethyst_hidden_path(@"launcher_preferences_v2.plist");
    NSMutableDictionary *pref = [NSMutableDictionary dictionaryWithContentsOfFile:self.globalPath];

    NSString *oldPath = [@(getenv("POJAV_HOME")) stringByAppendingPathComponent:@"launcher_preferences.plist"];
    NSMutableDictionary *oldPref = [NSMutableDictionary dictionaryWithContentsOfFile:oldPath];

    if (pref || !oldPref[@"env_vars"]) {
        // Initialize or load existing v2 layout
        self.globalPref = pref;
    } else {
        NSDebugLog(@"[PLPreferences] Migrating to %@", self.globalPath.lastPathComponent);
        // Perform migration from v1 layout
        self.globalPref = [NSMutableDictionary new];
        for (NSString *section in self.globalPref.allKeys) {
            for (NSString *key in self.globalPref[section].allKeys) {
                id value = [PLPreferences getOldLayoutPreference:key from:oldPref];
                if (value) {
                    self.globalPref[section][key] = value;
                }
            }
        }
    }

    [self saveGlobalPref];
    return self;
}

- (id)setDefaultsForPref:(NSMutableDictionary *)pref global:(BOOL)global {
    NSMutableDictionary<NSString *, NSMutableDictionary *> *defaults = [PLPreferences defaultPrefForGlobal:global];
    if (!pref) {
        NSLog(@"[PLPreferences] Initializing default values for %@ preferences", global ? @"global" : @"isolated");
        return defaults;
    }

    for (NSString *section in defaults.allKeys) {
        if (!pref[section]) {
            NSDebugLog(@"[PLPreferences] Set default values for section %@", section);
            pref[section] = defaults[section];
            continue;
        }
        for (NSString *key in defaults[section].allKeys) {
            if (pref[section][key]) continue;
            id value = defaults[section][key];
            NSDebugLog(@"[PLPreferences] Set default vaule: %@: %@", key, value);
            pref[section][key] = value;
        }
    }

    // MobileGlues backend used to be a switch (enable_angle) plus a picker
    // that defaulted to "metal". That made "backend=Vulkan + switch off" look
    // like a Vulkan selection but still run TGLES. Normalize the legacy pair
    // once: off+metal meant the TGLES default, while an old ON switch or any
    // Vulkan value was an explicit ANGLE choice.
    NSMutableDictionary *mgPref = pref[@"mobileglues"];
    NSMutableDictionary *internalPref = pref[@"internal"];
    if ([mgPref isKindOfClass:[NSMutableDictionary class]] &&
        [internalPref isKindOfClass:[NSMutableDictionary class]] &&
        ![internalPref[@"mg_backend_picker_v1"] boolValue]) {
        NSString *backend = mgPref[@"angle_backend"];
        if (![backend isKindOfClass:[NSString class]] || [backend isEqualToString:@"metal"]) {
            mgPref[@"angle_backend"] = [mgPref[@"enable_angle"] boolValue] ? @"metal" : @"tgles";
        }
        mgPref[@"enable_angle"] = @([mgPref[@"angle_backend"] isEqualToString:@"tgles"] ? NO : YES);
        internalPref[@"mg_backend_picker_v1"] = @YES;
    }

    // Branch-scoped feature defaults are applied once per branch switch:
    // beta builds enable the log options while main (and any other branch)
    // turns them off. Stored values are only replaced on that transition, so
    // manual toggles made on the same branch survive relaunches.
    if (global) {
        NSString *branch = WitchBuildBranch();
        NSMutableDictionary *internal = pref[@"internal"];
        if ([internal isKindOfClass:NSMutableDictionary.class] &&
            ![branch isEqualToString:internal[@"branch_defaults_branch"]]) {
            BOOL logs = WitchFeatureDefaultEnabled(@"logs");
            pref[@"general"][@"debug_logging"] = @(logs);
            pref[@"debug"][@"debug_render_log"] = @(logs);
            pref[@"debug"][@"mem_sample_log"] = @(logs);
            internal[@"branch_defaults_branch"] = branch;
        }
    }

    if (pref[@"java"] && pref[@"java"][@"allocated_memory"]) {
        float currentMem = [pref[@"java"][@"allocated_memory"] floatValue];
        if (currentMem < 256.0) {
            CGFloat autoRatio = getEntitlementValue(@"com.apple.private.memorystatus") ? 0.4 : 0.25;
            float correctMem = roundf((NSProcessInfo.processInfo.physicalMemory / 1048576) * autoRatio);
            NSLog(@"[PLPreferences] Migrated allocated_memory from %.0f to %.0f", currentMem, correctMem);
            pref[@"java"][@"allocated_memory"] = @(correctMem);
        }
    }

    // Split the old "allocated_memory" (which meant JVM heap) into the new
    // heap + native budgets. Once heap_memory exists this block is a no-op.
    if ([pref[@"java"] isKindOfClass:NSMutableDictionary.class] &&
        !pref[@"java"][@"heap_memory"]) {
        NSMutableDictionary *java = pref[@"java"];
        const float physicalMB = NSProcessInfo.processInfo.physicalMemory / 1048576.0;
        float nativeMB = [java[@"native_memory"] floatValue];
        if (nativeMB < 704.0) {
            nativeMB = 832.0;
        }
        float heapMB = [java[@"allocated_memory"] floatValue];
        if (heapMB <= 0.0) {
            heapMB = roundf(physicalMB * 0.25);
        }
        const float maxHeapMB = MAX(384.0, physicalMB * 0.90 - nativeMB);
        heapMB = MIN(MAX(heapMB, 384.0), maxHeapMB);
        java[@"native_memory"] = @(nativeMB);
        java[@"heap_memory"] = @(heapMB);
        java[@"allocated_memory"] = @(heapMB + nativeMB);
        NSLog(@"[PLPreferences] Migrated RAM split: heap=%.0f native=%.0f total=%.0f",
              heapMB, nativeMB, heapMB + nativeMB);
    }

    // One-time migration: mark as done so this block never runs again.
    // Previously forced-overwrote user values; now respects stored preferences.
    NSMutableDictionary *internal = pref[@"internal"];
    if ([internal isKindOfClass:[NSMutableDictionary class]] &&
        ![internal[@"mg_apple_defaults_v1"] boolValue]) {
        internal[@"mg_apple_defaults_v1"] = @YES;
    }

    // The marquee shipped enabled by default; reset it once so installs that
    // ran the previous build pick up the new opt-in default. Manual toggles
    // made after this migration are preserved.
    if ([internal isKindOfClass:[NSMutableDictionary class]] &&
        ![internal[@"marquee_off_default_v1"] boolValue]) {
        pref[@"general"][@"marquee_enabled"] = @NO;
        internal[@"marquee_off_default_v1"] = @YES;
    }

    return pref;
}

- (void)setGlobalPref:(NSMutableDictionary *)pref {
    _globalPref = [self setDefaultsForPref:pref global:YES];
}

- (void)setInstancePref:(NSMutableDictionary *)pref {
    _instancePref = [self setDefaultsForPref:pref global:NO];
}

- (void)toggleIsolationForced:(BOOL)force {
    NSMutableDictionary *instancePref = [NSMutableDictionary dictionaryWithContentsOfFile:self.instancePath];
    if (force || [instancePref[@"internal"][@"isolated"] boolValue]) {
        NSLog(@"[PLPreferences] Using isolated preferences from %@", self.instancePath.stringByResolvingSymlinksInPath);
        self.instancePref = instancePref;
        if (!instancePref) {
            // Copy preferences from the global one
            for (NSString *section in self.instancePref) {
                for (NSString *key in self.instancePref[section].allKeys) {
                    self.instancePref[section][key] = self.globalPref[section][key];
                }
            }
        }

        // Declare that itself is isolated
        self.instancePref[@"internal"][@"isolated"] = @YES;

        [self saveInstancePref];
    } else if (self.instancePref) {
        NSLog(@"[PLPreferences] Using global preferences");
        _instancePref = nil;
    }
}

- (id)getObject:(NSString *)key {
    id value = [self.instancePref valueForKeyPath:key];
    if (!value) {
        value = [self.globalPref valueForKeyPath:key];
    }
    if (!value) {
        NSLog(@"[PLPreferences] Getter could not find preference %@", key);
    }
    return value;
}

- (BOOL)setObject:(NSString *)key value:(id)value {
    if ([self.instancePref valueForKeyPath:key]) {
        [self.instancePref setValue:value forKeyPath:key];
        [self saveInstancePref];
        return YES;
    } else if ([self.globalPref valueForKeyPath:key]) {
        [self.globalPref setValue:value forKeyPath:key];
        [self saveGlobalPref];
        return YES;
    }
    // Key doesn't exist yet — create it in the correct section
    // Key path format: "section.keyname" (e.g. "video.renderer")
    NSRange dotRange = [key rangeOfString:@"."];
    if (dotRange.location != NSNotFound) {
        NSString *section = [key substringToIndex:dotRange.location];
        NSString *keyName = [key substringFromIndex:dotRange.location + 1];
        NSMutableDictionary *target = self.instancePref ?: self.globalPref;
        if (!target[section]) {
            target[section] = [NSMutableDictionary dictionary];
        }
        target[section][keyName] = value;
        if (target == self.instancePref) {
            [self saveInstancePref];
        } else {
            [self saveGlobalPref];
        }
        NSLog(@"[PLPreferences] Created new preference %@", key);
        return YES;
    }
    NSLog(@"[PLPreferences] Setter could not find preference %@", key);
    return NO;
}

- (void)reset {
    if (self.instancePref) {
        [NSFileManager.defaultManager removeItemAtPath:self.instancePath error:nil];
        [self toggleIsolationForced:YES];
        // Only reset isolated values
        return;
    }

    self.globalPref = nil;
    [self saveGlobalPref];
}

- (void)saveGlobalPref {
    [self.globalPref writeToFile:self.globalPath atomically:YES];
}

- (void)saveInstancePref {
    [self.instancePref writeToFile:self.instancePath atomically:YES];
}

@end

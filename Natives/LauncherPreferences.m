#import "config.h"
#import "utils.h"
#import "LauncherPreferences.h"
#import "PLPreferences.h"
#import "UIKit+hook.h"
#import <CoreFoundation/CoreFoundation.h>
#import "WitchCrypto.h"

static PLPreferences* pref;

static void LGApplyCPURendererPreference(void);

void loadPreferences(BOOL reset) {
    if (!getenv("POJAV_HOME")) {
        NSLog(@"FATAL: POJAV_HOME environment variable is not set. Cannot load preferences.");
        return;
    }
    if (reset) {
        [pref reset];
    } else {
        pref = [[PLPreferences alloc] initWithAutomaticMigrator];
    }
    LGApplyCPURendererPreference();
}

void toggleIsolatedPref(BOOL forceEnable) {
    if (!pref.instancePath) {
        pref.instancePath = [NSString stringWithFormat:@"%s/launcher_preferences.plist", getenv("POJAV_GAME_DIR")];
    }
    [pref toggleIsolationForced:forceEnable];
}

static BOOL WitchShouldEncryptPref(NSString *key) {
    if (!key) return NO;
    // Encrypt all sensitive witch keys + user-owned keys
    if ([key isEqualToString:@"witch.proxy_token"]) return YES;
    if ([key isEqualToString:@"witch.proxy_hmac"]) return YES;
    if ([key isEqualToString:@"witch.proxy_hmac_secret"]) return YES;
    if ([key isEqualToString:@"witch.proxy_base_url"]) return YES;
    if ([key isEqualToString:@"witch.curseforge_own_key"]) return YES;
    if ([key isEqualToString:@"witch.ai_own_key"]) return YES;
    if ([key isEqualToString:@"curseforge.api_key"]) return YES;
    if ([key isEqualToString:@"debug.debug_server_token"]) return YES;
    return NO;
}

id getPrefObject(NSString *key) {
    id val = [pref getObject:key];
    if (WitchShouldEncryptPref(key) && [val isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)val;
        if ([WitchCrypto isEncryptedString:s]) {
            NSString *dec = [WitchCrypto decryptPrefValue:s];
            return dec ?: s;
        } else if (s.length > 0 && [WitchCrypto isEnabled]) {
            // Lazy migration: plain pref -> encrypt at rest in background
            NSString *keyCopy = [key copy];
            NSString *valCopy = [s copy];
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                // Re-encrypt via setPrefObject (will apply WitchShouldEncryptPref check)
                // Delay slightly to avoid reentrancy during launch
                setPrefObject(keyCopy, valCopy);
            });
        }
    }
    return val;
}
BOOL getPrefBool(NSString *key) {
    return [getPrefObject(key) boolValue];
}

// The renderer lives in LiquidGlassKit and reads a process-local override;
// launcher preferences are stored in PLPreferences' plist rather than
// NSUserDefaults. Push the value across the framework boundary without adding
// a hard build-time dependency from Natives to the generated Swift header.
static void LGApplyCPURendererPreference(void) {
    Class glassClass = NSClassFromString(@"LGKLiquidGlassView");
    SEL selector = NSSelectorFromString(@"setUsesCPURenderer:");
    if (!glassClass || ![glassClass respondsToSelector:selector]) {
        return;
    }
    void (*fn)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))[glassClass methodForSelector:selector];
    if (fn) {
        fn(glassClass, selector, getPrefBool(@"general.liquid_glass_use_cpu"));
    }
}
float getPrefFloat(NSString *key) {
    return [getPrefObject(key) floatValue];
}
NSInteger getPrefInt(NSString *key) {
    return [getPrefObject(key) intValue];
}

void setPrefObject(NSString *key, id value) {
    // Auto-encrypt sensitive witch prefs at rest (AES-256-GCM)
    if (WitchShouldEncryptPref(key) && [value isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)value;
        if (s.length > 0 && ![WitchCrypto isEncryptedString:s] && [WitchCrypto isEnabled]) {
            NSString *enc = [WitchCrypto encryptPrefValue:s];
            if (enc.length > 0) value = enc;
        }
        // empty string stays empty (clearing pref)
    }
    [pref setObject:key value:value];
    if ([key isEqualToString:@"general.liquid_glass_use_cpu"]) {
        LGApplyCPURendererPreference();
    }
}
void setPrefBool(NSString *key, BOOL value) {
    setPrefObject(key, @(value));
}
void setPrefFloat(NSString *key, float value) {
    setPrefObject(key, @(value));
}
void setPrefInt(NSString *key, NSInteger value) {
    setPrefObject(key, @(value));
}

void resetWarnings() {
    for (int i = 0; i < pref.globalPref[@"warnings"].count; i++) {
        NSString *key = pref.globalPref[@"warnings"].allKeys[i];
        // ram_never_warn has the opposite polarity (YES = silenced): resetting
        // warnings must re-show dialogs, never silently suppress this one.
        if ([key isEqualToString:@"ram_never_warn"]) {
            pref.globalPref[@"warnings"][key] = @NO;
        } else {
            pref.globalPref[@"warnings"][key] = @YES;
        }
    }
}

#pragma mark Safe area

CGRect getSafeArea(CGRect screenBounds) {
    UIEdgeInsets safeArea = UIEdgeInsetsFromString(getPrefObject(@"control.control_safe_area"));
    if (screenBounds.size.width < screenBounds.size.height) {
        safeArea = UIEdgeInsetsMake(safeArea.right, safeArea.top, safeArea.left, safeArea.bottom);
    }
    return UIEdgeInsetsInsetRect(screenBounds, safeArea);
}

void setSafeArea(CGSize screenSize, CGRect frame) {
    UIEdgeInsets safeArea;
    // TODO: make safe area consistent across opposite orientations?
    if (screenSize.width < screenSize.height) {
        safeArea = UIEdgeInsetsMake(
            frame.origin.x,
            screenSize.height - CGRectGetMaxY(frame),
            screenSize.width - CGRectGetMaxX(frame),
            frame.origin.y);
    } else {
        safeArea = UIEdgeInsetsMake(
            frame.origin.y,
            frame.origin.x,
            screenSize.height - CGRectGetMaxY(frame),
            screenSize.width - CGRectGetMaxX(frame));
    }
    setPrefObject(@"control.control_safe_area", NSStringFromUIEdgeInsets(safeArea));
}

UIEdgeInsets getDefaultSafeArea() {
    UIEdgeInsets safeArea = UIApplication.sharedApplication.windows.firstObject.safeAreaInsets;
    CGSize screenSize = UIScreen.mainScreen.bounds.size;
    if (screenSize.width < screenSize.height) {
        safeArea.left = safeArea.top;
        safeArea.right = safeArea.bottom;
    }
    safeArea.top = safeArea.bottom = 0;
    return safeArea;
}

#pragma mark Java runtime

NSString* getSelectedJavaHome(NSString* defaultJRETag, int minVersion) {
    NSDictionary *pref = getPrefObject(@"java.java_homes");
    NSDictionary<NSString *, NSString *> *selected = pref[@"0"];
    NSString *selectedVer = selected[defaultJRETag];
    if (minVersion > selectedVer.intValue) {
        NSArray *sortedVersions = [pref.allKeys valueForKeyPath:@"self.integerValue"];
        sortedVersions = [sortedVersions sortedArrayUsingSelector:@selector(compare:)];
        for (NSNumber *version in sortedVersions) {
            if (version.intValue >= minVersion) {
                selectedVer = version.stringValue;
                break;
            }
        }
        if (!selectedVer) {
            NSLog(@"Error: requested Java >= %d was not installed!", minVersion);
            return nil;
        }
    }

    id selectedDir = pref[selectedVer];
    if ([selectedDir isEqualToString:@"internal"]) {
        selectedDir = [NSString stringWithFormat:@"%@/java_runtimes/java-%@-openjdk", NSBundle.mainBundle.bundlePath, selectedVer];
    } else {
        selectedDir = [NSString stringWithFormat:@"%s/java_runtimes/%@", getenv("POJAV_HOME"), selectedDir];
    }

    if ([NSFileManager.defaultManager fileExistsAtPath:selectedDir]) {
        return selectedDir;
    } else {
        NSLog(@"Error: selected runtime for %@ does not exist: %@", defaultJRETag, selectedDir);
        return nil;
    }
}

#pragma mark Renderer
BOOL isExperimentalMetalRendererEnabled(void) {
    // Enabled by default now; set WITCH_ENABLE_METAL_RENDERERS=0/false/no to
    // opt out.
    const char *value = getenv("WITCH_ENABLE_METAL_RENDERERS");
    if (!value) return YES;
    NSString *flag = [[NSString stringWithUTF8String:value] lowercaseString];
    return !(flag.length > 0 &&
        ([flag isEqualToString:@"0"] ||
         [flag isEqualToString:@"false"] ||
         [flag isEqualToString:@"no"]));
}

NSArray* getRendererKeys(BOOL containsDefault) {
    NSMutableArray *array = @[
        @"auto",
        @ RENDERER_NAME_GL4ES,
        @ RENDERER_NAME_MTL_ANGLE,
        @ RENDERER_NAME_MOBILEGLUES,
        @ RENDERER_NAME_LTW,
        @ RENDERER_NAME_VK_ZINK,
        @ RENDERER_NAME_MOLTENVK,
        @ RENDERER_NAME_MOBILEGL,
        @ RENDERER_NAME_TGLMT,
        @ RENDERER_NAME_GL4METAL
    ].mutableCopy;

    // Both Metal paths are shown by default now (see
    // isExperimentalMetalRendererEnabled); the env flag only hides them.
    if (isExperimentalMetalRendererEnabled()) {
        [array addObject:@ RENDERER_NAME_METAL];
        [array addObject:@ RENDERER_NAME_METAL_MACOS];
    }

    if (containsDefault) {
        [array insertObject:@"(default)" atIndex:0];
    }

    return array;
}

NSArray* getRendererNames(BOOL containsDefault) {
    NSMutableArray *array = [NSMutableArray array];
    if (containsDefault) {
        [array addObject:@"(default)"];
    }
    // localize() trả về key khi thiếu bản dịch — fallback tiếng Anh để
    // picker không hiện key thô ở ngôn ngữ chưa dịch TGLMT.
    NSString *tglmtName = localize(@"preference.title.renderer.debug.tglmt", nil);
    if ([tglmtName hasPrefix:@"preference.title"]) {
        tglmtName = @"TGLMT (Metal) - exports OpenGL 4.6 Core via Metal, A11+";
    }
    NSString *gl4metalName = localize(@"preference.title.renderer.debug.gl4metal", nil);
    if ([gl4metalName hasPrefix:@"preference.title"]) {
        gl4metalName = @"GL4Metal (Metal) - OpenGL 3.3 Core via Metal (experimental)";
    }
    [array addObjectsFromArray:@[
        localize(@"preference.title.renderer.debug.auto", nil),
        localize(@"preference.title.renderer.debug.gl4es", nil),
        localize(@"preference.title.renderer.debug.angle", nil),
        localize(@"preference.title.renderer.debug.mg", nil),
        localize(@"preference.title.renderer.debug.ltw", nil),
        localize(@"preference.title.renderer.debug.zink", nil),
        localize(@"preference.title.renderer.debug.vulkan", nil),
        localize(@"preference.title.renderer.debug.mobilegl", nil),
        tglmtName,
        gl4metalName
    ]];

    if (isExperimentalMetalRendererEnabled()) {
        NSString *metalName = localize(@"preference.title.renderer.debug.metal", nil);
        if ([metalName hasPrefix:@"preference.title"]) {
            metalName = @"Metal - direct Metal rendering on the single iOS CAMetalLayer (requires a Metal mod)";
        }
        NSString *metalMacOSName = localize(@"preference.title.renderer.debug.metal_macos", nil);
        if ([metalMacOSName hasPrefix:@"preference.title"]) {
            metalMacOSName = @"Metal (macOS port) - Metal mods ported from macOS to iOS";
        }
        [array addObject:metalName];
        [array addObject:metalMacOSName];
    }
    return array;
}

NSArray* getLwjglVersions(BOOL containsDefault) {
    NSMutableArray *array = @[
        @"3.3.3",
        @"3.3.6",
        @"3.4.1"
    ].mutableCopy;
    if (containsDefault) {
        [array insertObject:@"(default)" atIndex:0];
    }

    return array;
}

NSArray* getLwjglVersionsWithAuto(void) {
    NSMutableArray *array = @[
        @"(auto)",
        @"3.3.3",
        @"3.3.6",
        @"3.4.1"
    ].mutableCopy;
    return array;
}

#import "InstalledModsManager.h"
#import "VersionDirectoryManager.h"
#import "PLProfiles.h"

NSString * const InstalledModsDidChangeNotification = @"InstalledModsDidChangeNotification";

NSString * const InstalledItemCategoryMod = @"mod";
NSString * const InstalledItemCategoryShaderPack = @"shaderpack";
NSString * const InstalledItemCategoryResourcePack = @"resourcepack";

static NSString * const kModsManifestName = @"installed_mods.json";
static NSString * const kShaderManifestName = @"installed_shaderpacks.json";
static NSString * const kResourceManifestName = @"installed_resourcepacks.json";

@implementation InstalledModsManager {
    // setEnabledForAll moves many files; postChange would otherwise emit one
    // notification per file and make every observer re-scan the tab N times.
    BOOL _suppressChangeNotifications;
}

+ (InstalledModsManager *)shared {
    static InstalledModsManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[self alloc] init]; });
    return instance;
}

#pragma mark - Directories

- (NSString *)versionKeyForCurrentProfile {
    // Content directories are keyed by the full version folder id
    // ("fabric-loader-<loader>-<mc>", "forge-<mc>-<loader>", a modpack name,
    // or a plain "<mc>" only for actual Vanilla installs). mcVersion is just
    // the Minecraft release number, so using it here would send Fabric/Forge
    // installs into the Vanilla folder. Mirror the launch path resolution:
    // selected version -> selected launcher profile -> bare MC version.
    VersionDirectoryManager *mgr = VersionDirectoryManager.shared;
    NSString *ver = mgr.currentVersion;
    if (ver.length == 0) {
        // Before any version is selected (e.g. cold start), fall back to the
        // selected launcher profile only when it points at an installed
        // version folder; "latest-*" aliases are resolved at launch time.
        id lastVersion = PLProfiles.current.selectedProfile[@"lastVersionId"];
        if ([lastVersion isKindOfClass:[NSString class]] && [(NSString *)lastVersion length] > 0 &&
            [[NSFileManager defaultManager] fileExistsAtPath:[mgr versionPathForVersion:lastVersion]]) {
            ver = lastVersion;
        }
    }
    return ver.length > 0 ? ver : @"";
}

- (NSString *)modsDirForCurrentProfile {
    return [VersionDirectoryManager.shared modsPathForVersion:[self versionKeyForCurrentProfile]];
}

- (NSString *)resourcePacksDirForCurrentProfile {
    return [VersionDirectoryManager.shared resourcePacksPathForVersion:[self versionKeyForCurrentProfile]];
}

- (NSString *)shaderPacksDirForCurrentProfile {
    return [VersionDirectoryManager.shared shaderPacksPathForVersion:[self versionKeyForCurrentProfile]];
}

- (NSString *)versionKeyForProfile:(NSDictionary *)profile {
    id lastVersion = profile[@"lastVersionId"];
    if ([lastVersion isKindOfClass:[NSString class]] && [(NSString *)lastVersion length] > 0) {
        return lastVersion;
    }
    return [self versionKeyForCurrentProfile];
}

- (NSString *)dirForCategory:(NSString *)category versionKey:(NSString *)ver {
    NSString *v = ([ver isKindOfClass:[NSString class]] && ver.length > 0) ? ver : @"";
    if ([category isEqualToString:InstalledItemCategoryResourcePack]) {
        return [VersionDirectoryManager.shared resourcePacksPathForVersion:v];
    } else if ([category isEqualToString:InstalledItemCategoryShaderPack]) {
        return [VersionDirectoryManager.shared shaderPacksPathForVersion:v];
    }
    return [VersionDirectoryManager.shared modsPathForVersion:v];
}

- (NSString *)modsDirForProfile:(NSDictionary *)profile {
    return [VersionDirectoryManager.shared modsPathForVersion:[self versionKeyForProfile:profile]];
}

- (NSString *)resourcePacksDirForProfile:(NSDictionary *)profile {
    return [VersionDirectoryManager.shared resourcePacksPathForVersion:[self versionKeyForProfile:profile]];
}

- (NSString *)shaderPacksDirForProfile:(NSDictionary *)profile {
    return [VersionDirectoryManager.shared shaderPacksPathForVersion:[self versionKeyForProfile:profile]];
}

- (NSString *)savesDirForCurrentProfile {
    return [VersionDirectoryManager.shared savesPathForVersion:[self versionKeyForCurrentProfile]];
}

- (NSString *)savesDirForProfile:(NSDictionary *)profile {
    return [VersionDirectoryManager.shared savesPathForVersion:[self versionKeyForProfile:profile]];
}

- (NSString *)serversDirForProfile:(NSDictionary *)profile {
    return [VersionDirectoryManager.shared serversPathForVersion:[self versionKeyForProfile:profile]];
}

- (NSString *)dirForCategory:(NSString *)category profile:(NSDictionary *)profile {
    return [self dirForCategory:category versionKey:[self versionKeyForProfile:profile]];
}

- (NSString *)dirForCategory:(NSString *)category {
    return [self dirForCategory:category versionKey:[self versionKeyForCurrentProfile]];
}

- (NSString *)manifestNameForCategory:(NSString *)category {
    if ([category isEqualToString:InstalledItemCategoryResourcePack]) return kResourceManifestName;
    if ([category isEqualToString:InstalledItemCategoryShaderPack]) return kShaderManifestName;
    return kModsManifestName;
}

- (NSString *)manifestPathForCategory:(NSString *)category versionKey:(NSString *)ver {
    NSString *dir = [self dirForCategory:category versionKey:ver];
    return [dir stringByAppendingPathComponent:[self manifestNameForCategory:category]];
}

- (NSString *)manifestPathForCategory:(NSString *)category profile:(NSDictionary *)profile {
    return [self manifestPathForCategory:category versionKey:[self versionKeyForProfile:profile]];
}

- (NSString *)manifestPathForCategory:(NSString *)category {
    return [self manifestPathForCategory:category versionKey:[self versionKeyForCurrentProfile]];
}

- (NSString *)normalizedCategory:(NSString *)category {
    if ([category isEqualToString:InstalledItemCategoryResourcePack]) return InstalledItemCategoryResourcePack;
    if ([category isEqualToString:InstalledItemCategoryShaderPack]) return InstalledItemCategoryShaderPack;
    return InstalledItemCategoryMod;
}

#pragma mark - Project-type routing

- (NSString *)categoryForProjectType:(NSString *)projectType {
    if ([projectType isEqualToString:@"shader"]) return InstalledItemCategoryShaderPack;
    if ([projectType isEqualToString:@"resourcepack"]) return InstalledItemCategoryResourcePack;
    return InstalledItemCategoryMod;
}

- (NSString *)extensionForProjectType:(NSString *)projectType {
    if ([projectType isEqualToString:@"shader"] || [projectType isEqualToString:@"resourcepack"]) return @"zip";
    return @"jar";
}

- (NSString *)dirForProjectType:(NSString *)projectType version:(NSString *)version {
    NSString *v = ([version isKindOfClass:[NSString class]] && version.length > 0) ? version : @"";
    if ([projectType isEqualToString:@"shader"]) return [VersionDirectoryManager.shared shaderPacksPathForVersion:v];
    if ([projectType isEqualToString:@"resourcepack"]) return [VersionDirectoryManager.shared resourcePacksPathForVersion:v];
    return [VersionDirectoryManager.shared modsPathForVersion:v];
}

#pragma mark - Manifest IO

- (NSMutableDictionary *)loadManifestAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return [NSMutableDictionary dictionary];
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([parsed isKindOfClass:[NSMutableDictionary class]]) return parsed;
    if ([parsed isKindOfClass:[NSDictionary class]]) return [parsed mutableCopy];
    return [NSMutableDictionary dictionary];
}

- (void)saveManifest:(NSDictionary *)manifest atPath:(NSString *)path {
    [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToFile:path atomically:YES];
}

- (NSMutableDictionary *)loadManifestForCategory:(NSString *)category {
    return [self loadManifestAtPath:[self manifestPathForCategory:category]];
}

- (NSMutableDictionary *)loadManifestForCategory:(NSString *)category profile:(NSDictionary *)profile {
    return [self loadManifestAtPath:[self manifestPathForCategory:category profile:profile]];
}

- (void)saveManifest:(NSDictionary *)manifest forCategory:(NSString *)category {
    [self saveManifest:manifest atPath:[self manifestPathForCategory:category]];
}

- (void)saveManifest:(NSDictionary *)manifest forCategory:(NSString *)category profile:(NSDictionary *)profile {
    [self saveManifest:manifest atPath:[self manifestPathForCategory:category profile:profile]];
}

- (void)postChange {
    [self postChangeWithReason:@"files"];
}

// reason == "enabled" means only an on/off file move happened (manifest and
// parsed metadata are still valid), so observers can take a cheap path
// instead of re-enriching every row.
- (void)postChangeWithReason:(NSString *)reason {
    if (_suppressChangeNotifications) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:InstalledModsDidChangeNotification
                                                        object:nil
                                                      userInfo:@{@"reason": reason ?: @"files"}];
}

#pragma mark - Reads

- (NSArray<NSDictionary *> *)allInstalledForCategory:(NSString *)category {
    return [self allInstalledForCategory:category profile:nil];
}

- (NSArray<NSDictionary *> *)allInstalledForCategory:(NSString *)category profile:(NSDictionary *)profile {
    NSString *cat = [self normalizedCategory:category];
    NSMutableDictionary *m = profile ? [self loadManifestForCategory:cat profile:profile]
                                     : [self loadManifestForCategory:cat];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:m.count];
    for (NSString *pid in m) {
        NSDictionary *entry = m[pid];
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *item = [entry mutableCopy];
        item[@"project_id"] = pid;
        if (!item[@"category"]) item[@"category"] = cat;
        // Older manifests could store the full version folder id as
        // mc_version; show the real Minecraft release.
        if ([item[@"mc_version"] isKindOfClass:[NSString class]]) {
            NSString *cleaned = [VersionProfile cleanMinecraftVersion:item[@"mc_version"]];
            if (cleaned.length > 0) item[@"mc_version"] = cleaned;
        }
        [out addObject:item];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [[(a[@"title"] ?: a[@"filename"] ?: @"") lowercaseString]
                compare:[(b[@"title"] ?: b[@"filename"] ?: @"") lowercaseString]];
    }];
    return out;
}

- (NSDictionary *)infoForProjectId:(NSString *)projectId {
    return [self infoForProjectId:projectId category:InstalledItemCategoryMod];
}

- (NSDictionary *)infoForProjectId:(NSString *)projectId category:(NSString *)category {
    if (projectId.length == 0) return nil;
    NSString *cat = [self normalizedCategory:category];
    NSDictionary *entry = [self loadManifestForCategory:cat][projectId];
    if (![entry isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableDictionary *item = [entry mutableCopy];
    item[@"project_id"] = projectId;
    if (!item[@"category"]) item[@"category"] = cat;
    return item;
}

- (NSDictionary *)infoForFilename:(NSString *)filename category:(NSString *)category {
    if (filename.length == 0) return nil;
    for (NSDictionary *item in [self allInstalledForCategory:category]) {
        if ([item[@"filename"] isEqualToString:filename]) return item;
    }
    return nil;
}

#pragma mark - Writes

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename {
    [self recordProjectId:projectId title:title versionNumber:versionNumber filename:filename
                 iconURL:nil source:nil category:InstalledItemCategoryMod mcVersion:nil loader:nil];
}

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category {
    [self recordProjectId:projectId title:title versionNumber:versionNumber filename:filename
                 iconURL:iconURL source:source category:category mcVersion:nil loader:nil];
}

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category
               mcVersion:(NSString *)mcVersion
                  loader:(NSString *)loader {
    [self recordProjectId:projectId title:title versionNumber:versionNumber filename:filename
                 iconURL:iconURL source:source category:category mcVersion:mcVersion loader:loader profile:nil];
}

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category
               mcVersion:(NSString *)mcVersion
                  loader:(NSString *)loader
                 profile:(NSDictionary *)profile {
    [self recordProjectId:projectId title:title versionNumber:versionNumber filename:filename
                 iconURL:iconURL source:source category:category mcVersion:mcVersion loader:loader
              projectType:nil profile:profile];
}

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category
               mcVersion:(NSString *)mcVersion
                  loader:(NSString *)loader
             projectType:(NSString *)projectType
                 profile:(NSDictionary *)profile {
    if (projectId.length == 0 || filename.length == 0) return;
    @synchronized (self) {
        NSString *cat = [self normalizedCategory:category];
        NSMutableDictionary *m = profile ? [self loadManifestForCategory:cat profile:profile]
                                         : [self loadManifestForCategory:cat];
        NSMutableDictionary *existing = [m[projectId] isKindOfClass:[NSDictionary class]]
            ? [(NSDictionary *)m[projectId] mutableCopy] : [NSMutableDictionary dictionary];
        existing[@"title"] = title ?: existing[@"title"] ?: @"";
        existing[@"version_number"] = versionNumber ?: existing[@"version_number"] ?: @"";
        existing[@"filename"] = filename;
        if (iconURL) existing[@"icon_url"] = iconURL;
        else if (!existing[@"icon_url"]) existing[@"icon_url"] = @"";
        if (source.length > 0) existing[@"source"] = source;
        else if (!existing[@"source"]) existing[@"source"] = @"";
        existing[@"category"] = cat;
        if (mcVersion.length > 0) {
            // Callers may pass the version folder id ("fabric-loader-..."):
            // keep only the real Minecraft release for display/update checks.
            NSString *cleaned = [VersionProfile cleanMinecraftVersion:mcVersion];
            existing[@"mc_version"] = cleaned.length > 0 ? cleaned : mcVersion;
        }
        if (loader.length > 0) existing[@"loader"] = loader;
        if (projectType.length > 0) existing[@"project_type"] = projectType;
        else if (!existing[@"project_type"]) existing[@"project_type"] = @"mod";
        existing[@"installed_at"] = @([[NSDate date] timeIntervalSince1970]);
        m[projectId] = existing;
        if (profile) [self saveManifest:m forCategory:cat profile:profile];
        else [self saveManifest:m forCategory:cat];
    }
    [self postChange];
}

- (void)removeProjectId:(NSString *)projectId category:(NSString *)category {
    [self removeProjectId:projectId category:category profile:nil];
}

- (void)removeProjectId:(NSString *)projectId category:(NSString *)category profile:(NSDictionary *)profile {
    if (projectId.length == 0) return;
    @synchronized (self) {
        NSString *cat = [self normalizedCategory:category];
        NSMutableDictionary *m = profile ? [self loadManifestForCategory:cat profile:profile]
                                         : [self loadManifestForCategory:cat];
        if (m[projectId]) {
            [m removeObjectForKey:projectId];
            if (profile) [self saveManifest:m forCategory:cat profile:profile];
            else [self saveManifest:m forCategory:cat];
        }
    }
    [self postChange];
}

- (void)removeRecordForFilename:(NSString *)filename category:(NSString *)category {
    if (filename.length == 0) return;
    NSDictionary *info = [self infoForFilename:filename category:category];
    if (info[@"project_id"]) {
        [self removeProjectId:info[@"project_id"] category:category];
    }
}

- (void)updateFilename:(NSString *)newFilename forProjectId:(NSString *)projectId category:(NSString *)category {
    [self updateFilename:newFilename forProjectId:projectId category:category profile:nil];
}

- (void)updateFilename:(NSString *)newFilename forProjectId:(NSString *)projectId category:(NSString *)category profile:(NSDictionary *)profile {
    if (projectId.length == 0 || newFilename.length == 0) return;
    @synchronized (self) {
        NSString *cat = [self normalizedCategory:category];
        NSMutableDictionary *m = profile ? [self loadManifestForCategory:cat profile:profile]
                                         : [self loadManifestForCategory:cat];
        NSMutableDictionary *entry = [m[projectId] isKindOfClass:[NSDictionary class]]
            ? [(NSDictionary *)m[projectId] mutableCopy] : nil;
        if (!entry) return;
        entry[@"filename"] = newFilename;
        m[projectId] = entry;
        if (profile) [self saveManifest:m forCategory:cat profile:profile];
        else [self saveManifest:m forCategory:cat];
    }
    [self postChange];
}

#pragma mark - Enable / disable

- (NSString *)offDirForCategory:(NSString *)category profile:(NSDictionary *)profile {
    NSString *dir = profile ? [self dirForCategory:category profile:profile] : [self dirForCategory:category];
    return [dir stringByAppendingPathComponent:@"off"];
}

// One-time migration: legacy "<name>.off" next to the dir -> "off/<name>".
- (void)migrateLegacyOffFilesForCategory:(NSString *)category profile:(NSDictionary *)profile {
    NSString *dir = profile ? [self dirForCategory:category profile:profile] : [self dirForCategory:category];
    NSString *offDir = [self offDirForCategory:category profile:profile];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *files = [fm contentsOfDirectoryAtPath:dir error:nil];
    BOOL migrated = NO;
    for (NSString *f in files ?: @[]) {
        if (![f hasSuffix:@".off"]) continue;
        NSString *base = [f substringToIndex:f.length - 4];
        if (base.length == 0) continue;
        NSString *src = [dir stringByAppendingPathComponent:f];
        NSString *dst = [offDir stringByAppendingPathComponent:base];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:src isDirectory:&isDir] || isDir) continue;
        [fm createDirectoryAtPath:offDir withIntermediateDirectories:YES attributes:nil error:nil];
        if ([fm fileExistsAtPath:dst]) {
            // A live file with the same name already exists; drop the stale copy.
            [fm removeItemAtPath:src error:nil];
        } else if ([fm moveItemAtPath:src toPath:dst error:nil]) {
            migrated = YES;
        }
    }
    if (migrated) [self postChange];
}

- (NSString *)baseNameForFilename:(NSString *)filename {
    if ([filename isKindOfClass:[NSString class]] && [filename hasSuffix:@".off"]) {
        return [filename substringToIndex:filename.length - 4];
    }
    return filename;
}

- (NSString *)onDiskNameForFilename:(NSString *)filename category:(NSString *)category enabled:(BOOL)enabled {
    // enabled=NO appends .off; enabled=YES strips it
    if (enabled) {
        if ([filename hasSuffix:@".off"]) return [filename substringToIndex:filename.length - 4];
        return filename;
    }
    if ([filename hasSuffix:@".off"]) return filename;
    return [filename stringByAppendingString:@".off"];
}

- (BOOL)isEnabledForFilename:(NSString *)filename category:(NSString *)category {
    return [self isEnabledForFilename:filename category:category profile:nil];
}

- (BOOL)isEnabledForFilename:(NSString *)filename category:(NSString *)category profile:(NSDictionary *)profile {
    if (filename.length == 0) return YES;
    NSString *dir = profile ? [self dirForCategory:category profile:profile] : [self dirForCategory:category];
    NSString *offDir = [self offDirForCategory:category profile:profile];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [self baseNameForFilename:filename];
    NSString *onPath = [dir stringByAppendingPathComponent:base];
    NSString *offPath = [offDir stringByAppendingPathComponent:base];
    NSString *legacyOff = [dir stringByAppendingPathComponent:[base stringByAppendingString:@".off"]];
    BOOL isOn = [fm fileExistsAtPath:onPath];
    BOOL isOff = [fm fileExistsAtPath:offPath] || [fm fileExistsAtPath:legacyOff];
    if (isOn && !isOff) return YES;
    if (isOff && !isOn) return NO;
    return YES;
}

- (BOOL)setEnabled:(BOOL)enabled forFilename:(NSString *)filename category:(NSString *)category {
    return [self setEnabled:enabled forFilename:filename category:category profile:nil];
}

- (BOOL)setEnabled:(BOOL)enabled forFilename:(NSString *)filename category:(NSString *)category profile:(NSDictionary *)profile {
    if (filename.length == 0) return NO;
    NSString *dir = profile ? [self dirForCategory:category profile:profile] : [self dirForCategory:category];
    NSString *offDir = [self offDirForCategory:category profile:profile];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [self baseNameForFilename:filename];
    NSString *onPath = [dir stringByAppendingPathComponent:base];
    NSString *offPath = [offDir stringByAppendingPathComponent:base];
    NSString *legacyOff = [dir stringByAppendingPathComponent:[base stringByAppendingString:@".off"]];
    // Absorb legacy state first.
    if ([fm fileExistsAtPath:legacyOff] && ![fm fileExistsAtPath:onPath] && ![fm fileExistsAtPath:offPath]) {
        [fm createDirectoryAtPath:offDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm moveItemAtPath:legacyOff toPath:offPath error:nil];
    }
    NSError *err = nil;
    BOOL ok = YES;
    if (enabled) {
        if ([fm fileExistsAtPath:offPath] && ![fm fileExistsAtPath:onPath]) {
            ok = [fm moveItemAtPath:offPath toPath:onPath error:&err];
        }
    } else {
        if ([fm fileExistsAtPath:onPath] && ![fm fileExistsAtPath:offPath]) {
            [fm createDirectoryAtPath:offDir withIntermediateDirectories:YES attributes:nil error:nil];
            ok = [fm moveItemAtPath:onPath toPath:offPath error:&err];
        }
    }
    if (!ok) NSLog(@"[InstalledMods] setEnabled=%d %@ failed: %@", enabled, filename, err);
    else [self postChangeWithReason:@"enabled"];
    return ok;
}

- (NSInteger)setEnabledForAll:(BOOL)enabled category:(NSString *)category {
    return [self setEnabledForAll:enabled category:category profile:nil];
}

- (NSInteger)setEnabledForAll:(BOOL)enabled category:(NSString *)category profile:(NSDictionary *)profile {
    NSArray<NSDictionary *> *items = [self allInstalledForCategory:category profile:profile];
    NSInteger changed = 0;
    _suppressChangeNotifications = YES;
    for (NSDictionary *item in items) {
        NSString *filename = item[@"filename"];
        if (![filename isKindOfClass:[NSString class]] || filename.length == 0) continue;
        if ([self isEnabledForFilename:filename category:category profile:profile] == enabled) continue;
        if ([self setEnabled:enabled forFilename:filename category:category profile:profile]) changed++;
    }
    _suppressChangeNotifications = NO;
    if (changed > 0) [self postChangeWithReason:@"enabled"];
    return changed;
}

- (NSInteger)setEnabledForAllFiles:(BOOL)enabled category:(NSString *)category {
    return [self setEnabledForAllFiles:enabled category:category profile:nil];
}

- (NSInteger)setEnabledForAllFiles:(BOOL)enabled category:(NSString *)category profile:(NSDictionary *)profile {
    NSString *cat = [self normalizedCategory:category];
    NSString *dir = profile ? [self dirForCategory:cat profile:profile] : [self dirForCategory:cat];
    NSString *offDir = [self offDirForCategory:cat profile:profile];
    NSString *ext = [cat isEqualToString:InstalledItemCategoryMod] ? @".jar" : @".zip";
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (NSString *path in @[dir ?: @"", offDir ?: @""]) {
        for (NSString *f in [fm contentsOfDirectoryAtPath:path error:nil] ?: @[]) {
            if ([f hasPrefix:@"."]) continue;
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:[path stringByAppendingPathComponent:f] isDirectory:&isDir] || isDir) continue;
            if ([f hasSuffix:ext]) [names addObject:f];
            else if ([f hasSuffix:[ext stringByAppendingString:@".off"]]) [names addObject:[self baseNameForFilename:f]];
        }
    }
    NSInteger changed = 0;
    _suppressChangeNotifications = YES;
    for (NSString *filename in names) {
        if ([self isEnabledForFilename:filename category:cat profile:profile] == enabled) continue;
        if ([self setEnabled:enabled forFilename:filename category:cat profile:profile]) changed++;
    }
    _suppressChangeNotifications = NO;
    if (changed > 0) [self postChangeWithReason:@"enabled"];
    return changed;
}

@end

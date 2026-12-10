#import <Foundation/Foundation.h>

extern NSString * const InstalledModsDidChangeNotification;

// Category identifiers for profile content (mods / shader packs / resource packs).
// Plain NSString constants so they work across managers without extra imports.
typedef NSString * InstalledItemCategory;
extern NSString * const InstalledItemCategoryMod;
extern NSString * const InstalledItemCategoryShaderPack;
extern NSString * const InstalledItemCategoryResourcePack;

// Tracks which mods/shaders/resource packs were installed through the launcher, per profile.
// Manifest lives per content directory:
//   <modsDir>/installed_mods.json
//   <shaderpacksDir>/installed_shaderpacks.json
//   <resourcepacksDir>/installed_resourcepacks.json
// keyed by project_id:
//   { "<project_id>": { title, version_number, filename, icon_url, source, category,
//                        mc_version, loader, installed_at, last_check } }
@interface InstalledModsManager : NSObject

@property (class, readonly) InstalledModsManager *shared;

// --- Directories for the current profile ---
// Folder key of the version currently selected for launch (full version id,
// e.g. "fabric-loader-0.16.9-1.21.4"), never the bare MC release for modded
// profiles. Falls back to the selected launcher profile's lastVersionId.
- (NSString *)versionKeyForCurrentProfile;
- (NSString *)modsDirForCurrentProfile;
- (NSString *)resourcePacksDirForCurrentProfile;
- (NSString *)shaderPacksDirForCurrentProfile;
- (NSString *)savesDirForCurrentProfile;
- (NSString *)dirForCategory:(NSString *)category;

// --- Directories for an explicit profile dict (uses lastVersionId) ---
- (NSString *)versionKeyForProfile:(NSDictionary *)profile;
- (NSString *)modsDirForProfile:(NSDictionary *)profile;
- (NSString *)resourcePacksDirForProfile:(NSDictionary *)profile;
- (NSString *)shaderPacksDirForProfile:(NSDictionary *)profile;
- (NSString *)savesDirForProfile:(NSDictionary *)profile;
- (NSString *)serversDirForProfile:(NSDictionary *)profile;
- (NSString *)dirForCategory:(NSString *)category profile:(NSDictionary *)profile;

// --- Project-type routing (mod / shader / resourcepack / modpack) ---
// Maps a Modrinth/CurseForge project_type to a content category + extension.
- (NSString *)categoryForProjectType:(NSString *)projectType;
- (NSString *)dirForProjectType:(NSString *)projectType version:(NSString *)version;
- (NSString *)extensionForProjectType:(NSString *)projectType; // @"jar" or @"zip"

// --- Reads ---
- (NSArray<NSDictionary *> *)allInstalledForCategory:(NSString *)category;
- (NSArray<NSDictionary *> *)allInstalledForCategory:(NSString *)category profile:(NSDictionary *)profile;
- (NSDictionary *)infoForProjectId:(NSString *)projectId; // legacy: mods only
- (NSDictionary *)infoForProjectId:(NSString *)projectId category:(NSString *)category;
- (NSDictionary *)infoForFilename:(NSString *)filename category:(NSString *)category;

// --- Writes (legacy 4-arg kept for old callers, defaults to Mod category) ---
- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename;

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category;

- (void)recordProjectId:(NSString *)projectId
                   title:(NSString *)title
           versionNumber:(NSString *)versionNumber
                filename:(NSString *)filename
                 iconURL:(NSString *)iconURL
                  source:(NSString *)source
                category:(NSString *)category
               mcVersion:(NSString *)mcVersion
                  loader:(NSString *)loader;

// Same but stores the manifest in the given profile's directory.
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
                 profile:(NSDictionary *)profile;

- (void)removeProjectId:(NSString *)projectId category:(NSString *)category;
- (void)removeProjectId:(NSString *)projectId category:(NSString *)category profile:(NSDictionary *)profile;
- (void)removeRecordForFilename:(NSString *)filename category:(NSString *)category;
- (void)updateFilename:(NSString *)newFilename forProjectId:(NSString *)projectId category:(NSString *)category;
- (void)updateFilename:(NSString *)newFilename forProjectId:(NSString *)projectId category:(NSString *)category profile:(NSDictionary *)profile;

// --- Enable / disable (moves files to <dir>/off/, name untouched) ---
// Disabled files keep their exact name inside an "off" subfolder, so they
// never vanish from scans and never need renaming.
- (NSString *)baseNameForFilename:(NSString *)filename; // strips one trailing .off (legacy)
- (NSString *)offDirForCategory:(NSString *)category profile:(NSDictionary *)profile;
- (void)migrateLegacyOffFilesForCategory:(NSString *)category profile:(NSDictionary *)profile;
- (BOOL)isEnabledForFilename:(NSString *)filename category:(NSString *)category;
- (BOOL)isEnabledForFilename:(NSString *)filename category:(NSString *)category profile:(NSDictionary *)profile;
- (BOOL)setEnabled:(BOOL)enabled forFilename:(NSString *)filename category:(NSString *)category;
- (BOOL)setEnabled:(BOOL)enabled forFilename:(NSString *)filename category:(NSString *)category profile:(NSDictionary *)profile;

// Bulk on/off for every manifest item in a category. Moves only the files
// whose state actually changes, posts one InstalledModsDidChangeNotification
// when anything moved, and returns the number of files changed.
- (NSInteger)setEnabledForAll:(BOOL)enabled category:(NSString *)category;
- (NSInteger)setEnabledForAll:(BOOL)enabled category:(NSString *)category profile:(NSDictionary *)profile;

// Bulk on/off for every file on disk in a category, including files imported
// manually (not tracked in the manifest) and files currently in off/. Posts
// one InstalledModsDidChangeNotification when anything moved, and returns the
// number of files changed.
- (NSInteger)setEnabledForAllFiles:(BOOL)enabled category:(NSString *)category;
- (NSInteger)setEnabledForAllFiles:(BOOL)enabled category:(NSString *)category profile:(NSDictionary *)profile;

@end

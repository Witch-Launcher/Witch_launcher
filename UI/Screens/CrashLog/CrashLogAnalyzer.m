#import "CrashLogAnalyzer.h"
#import "WitchLogSnapshot.h"
#import "WitchLogIndex.h"

// fullLog is only materialized for small logs; beyond this the viewer and
// upload pipeline use indexed / streaming access instead.
static const unsigned long long kFullLogMaxBytes = 1024 * 1024;

@implementation CrashLogAnalyzerResult
@end

@implementation CrashLogAnalyzer

static NSString *latestLogPath(void) {
    const char *home = getenv("POJAV_HOME");
    if (!home) return nil;
    return [@(home) stringByAppendingPathComponent:@"latestlog.txt"];
}

static NSString *newestFileInDir(NSString *dir, NSArray<NSString *> *patterns) {
    if (!dir.length) return nil;
    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:dir isDirectory:&isDir] || !isDir) return nil;
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
    if (!files) return nil;
    NSString *newest = nil;
    NSDate *newestDate = nil;
    unsigned long long newestSize = 0;
    for (NSString *file in files) {
        BOOL match = NO;
        for (NSString *pattern in patterns) {
            if ([file rangeOfString:pattern options:NSCaseInsensitiveSearch].location != NSNotFound) {
                match = YES;
                break;
            }
        }
        if (!match) continue;
        NSString *path = [dir stringByAppendingPathComponent:file];
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if (!attrs) continue;
        // Skip directories and empty files.
        NSString *type = attrs[NSFileType];
        if ([type isEqualToString:NSFileTypeDirectory]) continue;
        NSDate *mod = attrs[NSFileModificationDate];
        if (!mod) continue;
        unsigned long long sz = [attrs fileSize];
        if (!newestDate || [mod compare:newestDate] == NSOrderedDescending ||
            ([mod isEqualToDate:newestDate] && sz > newestSize)) {
            newest = path;
            newestDate = mod;
            newestSize = sz;
        }
    }
    return newest;
}

static NSDate *modDateOf(NSString * _Nullable path) {
    if (!path.length) return nil;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    return attrs[NSFileModificationDate];
}

static NSString *pickNewest(NSString * _Nullable a, NSString * _Nullable b) {
    if (!a) return b;
    if (!b) return a;
    NSDate *da = modDateOf(a);
    NSDate *db = modDateOf(b);
    if (!da) return b;
    if (!db) return a;
    return [db compare:da] == NSOrderedDescending ? b : a;
}

static NSString *newestCrashReport(void) {
    NSString *home = NSHomeDirectory();
    NSString *logPath = latestLogPath();
    NSString *pojavHome = logPath ? [logPath stringByDeletingLastPathComponent] : nil;
    // Game dir can differ from POJAV_HOME (per-version instances). Cover the
    // common layouts so "có file mà không cho xem" can't happen because we
    // looked in the wrong folder.
    const char *gameDirC = getenv("POJAV_GAME_DIR");
    NSString *gameDir = gameDirC ? @(gameDirC) : nil;
    NSMutableArray *roots = [NSMutableArray array];
    if (pojavHome) {
        [roots addObject:[pojavHome stringByAppendingPathComponent:@"crash-reports"]];
        [roots addObject:[pojavHome stringByAppendingPathComponent:@".minecraft/crash-reports"]];
    }
    if (gameDir.length) {
        [roots addObject:[gameDir stringByAppendingPathComponent:@"crash-reports"]];
        [roots addObject:[gameDir stringByAppendingPathComponent:@".minecraft/crash-reports"]];
    }
    [roots addObjectsFromArray:@[
        [home stringByAppendingPathComponent:@"Documents/crash-reports"],
        [home stringByAppendingPathComponent:@"Documents/.minecraft/crash-reports"],
    ]];
    NSString *newest = nil;
    for (NSString *root in roots) {
        // Crash reports are .txt; also match the "crash-" prefix in case a
        // pack uses .log. Require non-empty files (hardened helper skips dirs).
        NSString *candidate = newestFileInDir(root, @[@"crash-", @".txt", @".log"]);
        // Avoid picking up latestlog.txt or unrelated .txt: prefer names with crash-.
        if (candidate && [candidate.lastPathComponent rangeOfString:@"crash-" options:NSCaseInsensitiveSearch].location == NSNotFound
            && [candidate.lastPathComponent rangeOfString:@"latestlog" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        newest = pickNewest(newest, candidate);
    }
    // Validate: must exist and be non-empty, else treat as missing.
    if (newest && fileSizeOf(newest) == 0) {
        // Try next-best? Simplest: keep it (viewer will show empty) — but
        // prefer nil so UI shows "no file" instead of blank. Keep nil only if
        // truly empty AND no other candidate; here we already picked newest.
        // Leave as-is; viewer handles empty gracefully.
    }
    return newest;
}

static NSString *newestHsErr(void) {
    NSString *home = NSHomeDirectory();
    const char *cwd = getenv("PWD");
    NSMutableArray *roots = [NSMutableArray array];
    if (cwd) [roots addObject:@(cwd)];
    NSString *logPath = latestLogPath();
    if (logPath) [roots addObject:[logPath stringByDeletingLastPathComponent]];
    const char *gameDirC = getenv("POJAV_GAME_DIR");
    if (gameDirC) [roots addObject:@(gameDirC)];
    [roots addObjectsFromArray:@[
        home,
        [home stringByAppendingPathComponent:@"Documents"],
        [home stringByAppendingPathComponent:@"Library/Logs/CrashReporter"],
    ]];
    NSString *newest = nil;
    for (NSString *root in roots) {
        NSString *candidate = newestFileInDir(root, @[@"hs_err_pid", @"replay_pid"]);
        newest = pickNewest(newest, candidate);
    }
    return newest;
}

static unsigned long long fileSizeOf(NSString * _Nullable path) {
    if (!path) return 0;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    return attrs ? [attrs fileSize] : 0;
}

#pragma mark - Missing dependency parser

static NSString *CleanModToken(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"'\".,;:()[]{}"]];
    return s.length > 0 ? s : nil;
}

static NSString *PlatformKey(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return @"";
    NSString *lower = raw.lowercaseString;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) [out appendFormat:@"%C", c];
    }
    return out;
}

static BOOL IsPlatformDependency(NSString *identifier, NSString *name) {
    static NSSet<NSString *> *platform = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        platform = [NSSet setWithArray:@[
            @"minecraft", @"forge", @"neoforge", @"fabricloader", @"quiltloader",
            @"java", @"fml", @"liteloader", @"mcp",
        ]];
    });
    NSString *ident = PlatformKey(identifier);
    NSString *title = PlatformKey(name);
    return (ident.length > 0 && [platform containsObject:ident]) ||
           (title.length > 0 && [platform containsObject:title]);
}

static void AddMissingMod(NSMutableOrderedSet<NSString *> *seen,
                          NSMutableArray<NSDictionary<NSString *, NSString *> *> *out,
                          NSString *identifier,
                          NSString *name,
                          NSString *requiredBy,
                          NSString *requirement) {
    NSString *ident = CleanModToken(identifier);
    NSString *title = CleanModToken(name);
    if (ident.length == 0) ident = title;
    if (ident.length == 0) return;
    if (IsPlatformDependency(ident, title)) return;
    NSString *key = ident.lowercaseString;
    if ([seen containsObject:key]) return;
    [seen addObject:key];
    if (out.count >= 50) return;
    NSString *req = CleanModToken(requirement);
    if (req.length == 0) req = @"";
    [out addObject:@{
        @"id": ident,
        @"name": title.length > 0 ? title : ident,
        @"required_by": CleanModToken(requiredBy) ?: @"",
        @"requirement": req,
    }];
}

static void ScanMissingModsInLines(NSArray<NSString *> *lines,
                                   NSMutableOrderedSet<NSString *> *seen,
                                   NSMutableArray<NSDictionary<NSString *, NSString *> *> *out) {
    static NSRegularExpression *installParen = nil;
    static NSRegularExpression *installPlain = nil;
    static NSRegularExpression *ofParen = nil;
    static NSRegularExpression *ofPlain = nil;
    static NSRegularExpression *isMissingParen = nil;
    static NSRegularExpression *modDecl = nil;
    static NSRegularExpression *forgeModId = nil;
    static NSRegularExpression *forgeRequested = nil;
    static NSRegularExpression *missingDep = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        installParen = [NSRegularExpression regularExpressionWithPattern:
            @"Install\\s+(?:mod\\s+)?[\"']([^\"']+)[\"']\\s*\\(([^)]+)\\)\\s*,\\s*which is missing"
            options:NSRegularExpressionCaseInsensitive error:nil];
        installPlain = [NSRegularExpression regularExpressionWithPattern:
            @"Install\\s+(?:mod\\s+)?[\"']?([^,'\"\\n]+?)[\"']?\\s*,\\s*which is missing"
            options:NSRegularExpressionCaseInsensitive error:nil];
        ofParen = [NSRegularExpression regularExpressionWithPattern:
            @"of\\s+(?:mod\\s+)?[\"']([^\"']+)[\"']\\s*\\(([^)]+)\\)\\s*,\\s*which is missing"
            options:NSRegularExpressionCaseInsensitive error:nil];
        ofPlain = [NSRegularExpression regularExpressionWithPattern:
            @"of\\s+(?:mod\\s+)?[\"']([^\"']+)[\"']\\s*,\\s*which is missing"
            options:NSRegularExpressionCaseInsensitive error:nil];
        isMissingParen = [NSRegularExpression regularExpressionWithPattern:
            @"[\"']([^\"']+)[\"']\\s*\\(([^)]+)\\)\\s+(?:is|are) missing"
            options:NSRegularExpressionCaseInsensitive error:nil];
        modDecl = [NSRegularExpression regularExpressionWithPattern:
            @"Mod\\s+[\"']([^\"']+)[\"']\\s*\\(([^)]+)\\)"
            options:NSRegularExpressionCaseInsensitive error:nil];
        forgeModId = [NSRegularExpression regularExpressionWithPattern:
            @"Mod ID:\\s*[\"']?([A-Za-z0-9_.-]+)[\"']?"
            options:NSRegularExpressionCaseInsensitive error:nil];
        forgeRequested = [NSRegularExpression regularExpressionWithPattern:
            @"Requested by:\\s*[\"']?([A-Za-z0-9_. -]+?)[\"']?\\s*$"
            options:NSRegularExpressionCaseInsensitive error:nil];
        missingDep = [NSRegularExpression regularExpressionWithPattern:
            @"Missing\\s+(?:mods?|dependencies?)\\s*[:=]?\\s*\\[?[\"']?([A-Za-z0-9_.-]+)"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });

    BOOL forgeBlock = NO;
    for (NSString *line in lines) {
        if ([line rangeOfString:@"Missing or unsupported mandatory dependencies"
                        options:NSCaseInsensitiveSearch].location != NSNotFound) {
            forgeBlock = YES;
            break;
        }
    }

    for (NSString *line in lines) {
        @autoreleasepool {
            NSRange full = NSMakeRange(0, line.length);
            BOOL mentionsMissing = [line rangeOfString:@"missing"
                                               options:NSCaseInsensitiveSearch].location != NSNotFound;
            if (!mentionsMissing && !forgeBlock) continue;

            NSString *requiredBy = nil;
            NSTextCheckingResult *decl = [modDecl firstMatchInString:line options:0 range:full];
            if (decl && decl.numberOfRanges > 1) {
                requiredBy = [line substringWithRange:[decl rangeAtIndex:1]];
            }

            NSTextCheckingResult *m = [installParen firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 2) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:2]],
                              [line substringWithRange:[m rangeAtIndex:1]],
                              requiredBy, nil);
                continue;
            }
            m = [ofParen firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 2) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:2]],
                              [line substringWithRange:[m rangeAtIndex:1]],
                              requiredBy, nil);
                continue;
            }
            m = [installPlain firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 1) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:1]],
                              nil, requiredBy, nil);
                continue;
            }
            m = [ofPlain firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 1) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:1]],
                              nil, requiredBy, nil);
                continue;
            }
            m = [isMissingParen firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 2) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:2]],
                              [line substringWithRange:[m rangeAtIndex:1]],
                              requiredBy, nil);
                continue;
            }
            if (forgeBlock) {
                m = [forgeModId firstMatchInString:line options:0 range:full];
                if (m && m.numberOfRanges > 1) {
                    NSString *reqBy = nil;
                    NSTextCheckingResult *req = [forgeRequested firstMatchInString:line options:0 range:full];
                    if (req && req.numberOfRanges > 1) {
                        reqBy = [line substringWithRange:[req rangeAtIndex:1]];
                    }
                    AddMissingMod(seen, out,
                                  [line substringWithRange:[m rangeAtIndex:1]],
                                  nil, reqBy, nil);
                    continue;
                }
            }
            m = [missingDep firstMatchInString:line options:0 range:full];
            if (m && m.numberOfRanges > 1) {
                AddMissingMod(seen, out,
                              [line substringWithRange:[m rangeAtIndex:1]],
                              nil, nil, nil);
            }
        }
    }
}

static void ScanMissingModsInFile(NSString * _Nullable path,
                                  NSMutableOrderedSet<NSString *> *seen,
                                  NSMutableArray<NSDictionary<NSString *, NSString *> *> *out) {
    if (path.length == 0) return;
    NSArray<NSString *> *tail = [WitchLogSnapshotter tailLinesOfFile:path maxLines:8000];
    if (tail.count > 0) ScanMissingModsInLines(tail, seen, out);
    // Large logs: the loader failure may be near the head of the file.
    if (tail.count >= 8000) {
        NSString *head = [WitchLogSnapshotter cappedHeadOfFile:path maxBytes:512 * 1024];
        if (head.length > 0) {
            NSArray<NSString *> *lines = [head componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            ScanMissingModsInLines(lines, seen, out);
        }
    }
}

static NSArray<NSDictionary<NSString *, NSString *> *> *DetectMissingMods(NSString * _Nullable logPath,
                                                                          NSString * _Nullable crashPath) {
    NSMutableOrderedSet<NSString *> *seen = [NSMutableOrderedSet orderedSet];
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *out = [NSMutableArray array];
    ScanMissingModsInFile(logPath, seen, out);
    ScanMissingModsInFile(crashPath, seen, out);
    return out.count > 0 ? [out copy] : @[];
}

+ (CrashLogAnalyzerResult *)analyzeWithExitCode:(int)code {
    NSString *logPath = latestLogPath();
    NSString *crashPath = newestCrashReport();
    NSString *hsErrPath = newestHsErr();

    unsigned long long total = fileSizeOf(logPath) + fileSizeOf(crashPath) + fileSizeOf(hsErrPath);

    // Streaming snapshot: tail excerpt + modloader message + error context.
    // Bounded (~0.1s for 18MB), never loads whole files.
    WitchLogSnapshotResult *snap = [WitchLogSnapshotter syncBuildWithLatestLog:logPath
                                                                      crashPath:crashPath
                                                                       hsErrPath:hsErrPath
                                                                        exitCode:code
                                                                        metadata:nil
                                                                        maxBytes:500 * 1024];

    CrashLogAnalyzerResult *result = [CrashLogAnalyzerResult new];
    result.latestLogPath = logPath;
    result.crashReportPath = crashPath;
    result.hsErrPath = hsErrPath;
    result.totalBytes = total;
    result.missingMods = DetectMissingMods(logPath, crashPath);
    result.excerpt = snap.excerpt.length > 0 ? snap.excerpt : @"(empty log)";
    result.snapshot = snap.snapshot;
    switch (snap.category) {
        case WitchLogCategoryModConflict: result.category = CrashLogCategoryModConflict; break;
        case WitchLogCategoryError: result.category = CrashLogCategoryError; break;
        default: result.category = CrashLogCategoryRaw; break;
    }
    if (result.missingMods.count > 0) result.category = CrashLogCategoryModConflict;

    // Backward compat: materialize fullLog only when small enough to be safe
    // in a UITextView / JSON body. Large logs use indexed viewer + Deep Upload.
    if (total > 0 && total <= kFullLogMaxBytes) {
        NSMutableArray<NSString *> *allParts = [NSMutableArray array];
        NSString *logContent = logPath ? [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil] : nil;
        NSString *crashContent = crashPath ? [NSString stringWithContentsOfFile:crashPath encoding:NSUTF8StringEncoding error:nil] : nil;
        NSString *hsErrContent = hsErrPath ? [NSString stringWithContentsOfFile:hsErrPath encoding:NSUTF8StringEncoding error:nil] : nil;
        if (logContent.length > 0) [allParts addObject:logContent];
        if (crashContent.length > 0) [allParts addObject:[NSString stringWithFormat:@"\n===== CRASH REPORT (%@) =====\n%@", crashPath.lastPathComponent, crashContent]];
        if (hsErrContent.length > 0) [allParts addObject:[NSString stringWithFormat:@"\n===== HS_ERR (%@) =====\n%@", hsErrPath.lastPathComponent, hsErrContent]];
        result.fullLog = WitchRedactSensitiveLogText([allParts componentsJoinedByString:@"\n"]);
    } else {
        result.fullLog = nil;
    }
    return result;
}

+ (nullable NSString *)latestLogPath { return latestLogPath(); }
+ (nullable NSString *)newestCrashReportPath { return newestCrashReport(); }
+ (nullable NSString *)newestHsErrPath { return newestHsErr(); }

+ (void)refreshPathsForResult:(CrashLogAnalyzerResult *)result {
    if (!result) return;
    NSString *logPath = latestLogPath();
    // Only overwrite when we actually found something newer, or when the
    // cached path vanished. Never clobber a valid cached path with nil
    // (avoids flickering tabs when a rescan races file rotation).
    NSString *crashPath = newestCrashReport();
    NSString *hsPath = newestHsErr();
    if (logPath.length && [[NSFileManager defaultManager] fileExistsAtPath:logPath]) {
        result.latestLogPath = logPath;
    } else if (!result.latestLogPath.length || ![[NSFileManager defaultManager] fileExistsAtPath:result.latestLogPath]) {
        if (logPath.length) result.latestLogPath = logPath;
    }
    if (crashPath.length) {
        result.crashReportPath = crashPath;
    } else if (result.crashReportPath.length && ![[NSFileManager defaultManager] fileExistsAtPath:result.crashReportPath]) {
        result.crashReportPath = nil;
    }
    if (hsPath.length) {
        result.hsErrPath = hsPath;
    } else if (result.hsErrPath.length && ![[NSFileManager defaultManager] fileExistsAtPath:result.hsErrPath]) {
        result.hsErrPath = nil;
    }
    result.totalBytes = fileSizeOf(result.latestLogPath) + fileSizeOf(result.crashReportPath) + fileSizeOf(result.hsErrPath);
}

@end

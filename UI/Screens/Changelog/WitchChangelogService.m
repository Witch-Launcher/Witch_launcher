#import "WitchChangelogService.h"
#import "LauncherPreferences.h"

static NSString *const kWitchNewsURL = @"https://raw.githubusercontent.com/Witch-Launcher/Witch_launcher/refs/heads/main/news.md";
static NSString *const kWitchChangelogSeenVersionKey = @"witch.changelog_seen_version";

static BOOL WitchChangelogMarkdownIsValid(NSString *markdown) {
    if (markdown.length == 0) return NO;
    NSString *trimmed = [markdown stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([trimmed hasPrefix:@"\uFEFF"]) trimmed = [trimmed substringFromIndex:1];
    if (trimmed.length == 0 || [trimmed hasPrefix:@"<"]) return NO;
    for (NSString *line in [markdown componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"# "]) return YES;
    }
    return NO;
}

@interface WitchChangelogService ()
@property (nonatomic) NSString *markdown;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL loaded;
@property (nonatomic) NSMutableArray<void (^)(NSString *)> *waiters;
@end

@implementation WitchChangelogService

+ (instancetype)shared {
    static WitchChangelogService *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[WitchChangelogService alloc] init];
    });
    return shared;
}

+ (NSString *)newsURLString {
    return kWitchNewsURL;
}

+ (NSString *)currentVersion {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"";
}

+ (BOOL)shouldShowForCurrentVersion {
    NSString *version = [self currentVersion];
    if (version.length == 0) return NO;
    id seen = getPrefObject(kWitchChangelogSeenVersionKey);
    return ![seen isKindOfClass:[NSString class]] || ![(NSString *)seen isEqualToString:version];
}

+ (void)markShownForCurrentVersion {
    NSString *version = [self currentVersion];
    if (version.length > 0) {
        setPrefObject(kWitchChangelogSeenVersionKey, version);
    }
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _waiters = [NSMutableArray array];
    }
    return self;
}

#pragma mark - Loading

- (void)loadForCurrentVersionWithCompletion:(void (^)(NSString *markdown))completion {
    if (self.loaded) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(self.markdown ?: @""); });
        return;
    }
    if (completion) [self.waiters addObject:[completion copy]];
    if (self.loading) return;
    self.loading = YES;

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 6.0;
    config.timeoutIntervalForResource = 8.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    NSURLSessionDataTask *task =
        [session dataTaskWithURL:[NSURL URLWithString:kWitchNewsURL]
               completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSString *raw = nil;
            NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? (NSHTTPURLResponse *)response : nil;
            BOOL httpOK = (http == nil) || (http.statusCode / 100 == 2);
            NSString *mime = http.MIMEType.lowercaseString;
            BOOL isHTML = [mime isEqualToString:@"text/html"] || [mime isEqualToString:@"application/xhtml+xml"];
            if (!error && httpOK && !isHTML && data.length > 0) {
                NSString *candidate = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if (WitchChangelogMarkdownIsValid(candidate)) raw = candidate;
            }
            if (raw.length > 0) {
                [self ensureCacheDirectory];
                [raw writeToFile:[self cachePath] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                [self finishWithRawMarkdown:raw];
                return;
            }
            [self useFallback];
        }];
    [task resume];
}

- (void)useFallback {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *raw = [NSString stringWithContentsOfFile:[self cachePath]
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
        if (!WitchChangelogMarkdownIsValid(raw)) {
            NSString *path = [NSBundle.mainBundle pathForResource:@"news" ofType:@"md"];
            raw = path.length > 0 ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
        }
        if (!WitchChangelogMarkdownIsValid(raw)) raw = nil;
        [self finishWithRawMarkdown:raw ?: @""];
    });
}

- (void)finishWithRawMarkdown:(NSString *)raw {
    NSString *section = [self sectionForCurrentVersionInMarkdown:raw ?: @""];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.loading = NO;
        self.loaded = YES;
        self.markdown = section ?: @"";
        NSArray<void (^)(NSString *)> *waiters = [self.waiters copy];
        [self.waiters removeAllObjects];
        for (void (^waiter)(NSString *) in waiters) {
            waiter(self.markdown);
        }
    });
}

#pragma mark - Parsing

- (NSString *)sectionForCurrentVersionInMarkdown:(NSString *)markdown {
    if (markdown.length == 0) return @"";

    NSMutableArray<NSArray<NSString *> *> *sections = [NSMutableArray array];
    NSMutableArray<NSString *> *current = [NSMutableArray array];

    for (NSString *rawLine in [markdown componentsSeparatedByString:@"\n"]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r"]];
        if ([line hasPrefix:@"# "] && ![line hasPrefix:@"## "]) {
            if (current.count > 0) {
                [sections addObject:[current copy]];
            }
            current = [NSMutableArray arrayWithObject:line];
        } else if (current.count > 0) {
            [current addObject:line];
        }
    }
    if (current.count > 0) {
        [sections addObject:[current copy]];
    }
    if (sections.count == 0) return markdown;

    NSString *version = [WitchChangelogService currentVersion];
    NSArray<NSString *> *chosen = sections.firstObject;
    if (version.length > 0) {
        for (NSArray<NSString *> *section in sections) {
            if ([section.firstObject containsString:version]) {
                chosen = section;
                break;
            }
        }
    }

    NSMutableArray<NSString *> *body = [chosen mutableCopy];
    if (body.count > 0) [body removeObjectAtIndex:0];
    while (body.count > 0 && [body.firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0) {
        [body removeObjectAtIndex:0];
    }
    return [body componentsJoinedByString:@"\n"];
}

#pragma mark - Cache

- (NSString *)cachePath {
    NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    return [[caches stringByAppendingPathComponent:@"witch-changelog"] stringByAppendingPathComponent:@"news.md"];
}

- (void)ensureCacheDirectory {
    [[NSFileManager defaultManager] createDirectoryAtPath:[[self cachePath] stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

@end

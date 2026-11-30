#import "WitchLegalService.h"
#import "LauncherPreferences.h"

static NSString *const kWitchPrivacyRawURL = @"https://raw.githubusercontent.com/Witch-Launcher/witch-launcher-web/refs/heads/main/docs-md/en/privacy.md";
static NSString *const kWitchTermsRawURL = @"https://raw.githubusercontent.com/Witch-Launcher/witch-launcher-web/refs/heads/main/docs-md/en/terms.md";
static NSString *const kWitchPrivacyWebURL = @"https://witch-launcher-web.pages.dev/docs/#/privacy";
static NSString *const kWitchTermsWebURL = @"https://witch-launcher-web.pages.dev/docs/#/terms";

// The downloaded documents start with a small YAML front matter block
// (title / group / desc) used by the web docs. It is metadata, not content.
static NSString *WitchStripFrontMatter(NSString *text) {
    if (![text hasPrefix:@"---"]) return text;
    NSRange firstNewline = [text rangeOfString:@"\n"];
    if (firstNewline.location == NSNotFound) return text;
    NSRange searchRange = NSMakeRange(NSMaxRange(firstNewline), text.length - NSMaxRange(firstNewline));
    NSRange closing = [text rangeOfString:@"\n---" options:0 range:searchRange];
    if (closing.location == NSNotFound) return text;
    NSUInteger afterClosing = NSMaxRange(closing);
    if (afterClosing >= text.length) return @"";
    NSRange lineEnd = [text rangeOfString:@"\n" options:0 range:NSMakeRange(afterClosing, text.length - afterClosing)];
    if (lineEnd.location == NSNotFound) return @"";
    return [text substringFromIndex:NSMaxRange(lineEnd)];
}

// The web docs annotate headings with VitePress anchors ("## Title {#id}").
// They are navigation metadata, not text, and MMMarkdown would print them.
static NSString *WitchStripHeadingAnchors(NSString *text) {
    if (text.length == 0) return text;
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"[ \\t]*\\{#[^}\\n]*\\}[ \\t]*$"
                                                          options:NSRegularExpressionAnchorsMatchLines
                                                            error:nil];
    });
    if (!regex) return text;
    return [regex stringByReplacingMatchesInString:text
                                           options:0
                                             range:NSMakeRange(0, text.length)
                                      withTemplate:@""];
}

static NSString *WitchCleanMarkdown(NSString *text) {
    return WitchStripHeadingAnchors(WitchStripFrontMatter(text));
}

@interface WitchLegalService ()
@property (nonatomic) NSString *privacyMarkdown;
@property (nonatomic) NSString *termsMarkdown;
@property (nonatomic) BOOL privacyIsOffline;
@property (nonatomic) BOOL termsIsOffline;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL loaded;
@property (nonatomic) NSMutableArray<void (^)(void)> *waiters;
@end

@implementation WitchLegalService

+ (instancetype)shared {
    static WitchLegalService *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[WitchLegalService alloc] init];
    });
    return shared;
}

+ (NSString *)privacyWebURLString { return kWitchPrivacyWebURL; }
+ (NSString *)termsWebURLString { return kWitchTermsWebURL; }

- (instancetype)init {
    self = [super init];
    if (self) {
        _waiters = [NSMutableArray array];
    }
    return self;
}

- (BOOL)accepted {
    return getPrefBool(@"witch.legal_accepted");
}

- (void)markAccepted {
    setPrefObject(@"witch.legal_accepted", @YES);
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0";
    setPrefObject(@"witch.legal_accepted_version", version);
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    setPrefObject(@"witch.legal_accepted_at", [formatter stringFromDate:[NSDate date]]);
}

#pragma mark - Cache

- (NSString *)cacheDirectory {
    NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    return [caches stringByAppendingPathComponent:@"witch-legal"];
}

- (NSString *)cachePathForName:(NSString *)name {
    return [[self cacheDirectory] stringByAppendingPathComponent:name];
}

- (void)ensureCacheDirectory {
    [[NSFileManager defaultManager] createDirectoryAtPath:[self cacheDirectory]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

- (NSString *)bundledMarkdownNamed:(NSString *)name {
    NSString *path = [NSBundle.mainBundle pathForResource:name ofType:@"md" inDirectory:@"legal"];
    if (path.length == 0) return nil;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    return text.length > 0 ? WitchCleanMarkdown(text) : nil;
}

- (NSString *)cachedMarkdownNamed:(NSString *)name {
    NSString *path = [self cachePathForName:name];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    return text.length > 0 ? WitchCleanMarkdown(text) : nil;
}

#pragma mark - Loading

- (void)prefetchIfNeeded {
    if (self.accepted) return;
    if (self.loaded || self.loading) return;
    [self loadDocumentsWithCompletion:nil];
}

- (void)loadDocumentsWithCompletion:(void (^)(void))completion {
    if (self.loaded) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    if (completion) [self.waiters addObject:[completion copy]];
    if (self.loading) return;
    self.loading = YES;

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 6.0;
    config.timeoutIntervalForResource = 10.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    dispatch_group_t group = dispatch_group_create();
    dispatch_group_enter(group);
    [self fetchMarkdownFromURL:kWitchPrivacyRawURL
                          name:@"privacy.md"
                         store:^(NSString *markdown, BOOL network) {
        self.privacyMarkdown = markdown;
        self.privacyIsOffline = !network;
        dispatch_group_leave(group);
    } session:session];

    dispatch_group_enter(group);
    [self fetchMarkdownFromURL:kWitchTermsRawURL
                          name:@"terms.md"
                         store:^(NSString *markdown, BOOL network) {
        self.termsMarkdown = markdown;
        self.termsIsOffline = !network;
        dispatch_group_leave(group);
    } session:session];

    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        WitchLegalService *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.loading = NO;
        strongSelf.loaded = YES;
        NSArray<void (^)(void)> *waiters = [strongSelf.waiters copy];
        [strongSelf.waiters removeAllObjects];
        for (void (^waiter)(void) in waiters) {
            waiter();
        }
    });
}

- (void)fetchMarkdownFromURL:(NSString *)urlString
                        name:(NSString *)name
                       store:(void (^)(NSString *markdown, BOOL network))store
                     session:(NSURLSession *)session {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        [self useFallbackForName:name store:store];
        return;
    }
    NSURLSessionDataTask *task =
        [session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSString *markdown = nil;
            NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? (NSHTTPURLResponse *)response : nil;
            BOOL httpOK = (http == nil) || (http.statusCode / 100 == 2);
            if (!error && httpOK && data.length > 0) {
                markdown = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                markdown = WitchCleanMarkdown(markdown ?: @"");
            }
            if (markdown.length > 0) {
                [self ensureCacheDirectory];
                [markdown writeToFile:[self cachePathForName:name] atomically:YES encoding:NSUTF8StringEncoding error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    store(markdown, YES);
                });
                return;
            }
            [self useFallbackForName:name store:store];
        }];
    [task resume];
}

- (void)useFallbackForName:(NSString *)name store:(void (^)(NSString *markdown, BOOL network))store {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *markdown = [self cachedMarkdownNamed:name];
        if (markdown.length == 0) {
            NSString *resource = [name stringByDeletingPathExtension];
            markdown = [self bundledMarkdownNamed:resource];
        }
        if (markdown.length == 0) markdown = @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            store(markdown, NO);
        });
    });
}

- (NSString *)markdownForDocument:(WitchLegalDocumentKind)kind {
    if (kind == WitchLegalDocumentPrivacy) return self.privacyMarkdown ?: @"";
    return self.termsMarkdown ?: @"";
}

- (BOOL)isOfflineCopyForDocument:(WitchLegalDocumentKind)kind {
    return kind == WitchLegalDocumentPrivacy ? self.privacyIsOffline : self.termsIsOffline;
}

@end

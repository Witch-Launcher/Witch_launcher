#import "CrashScreenViewController.h"
#import "CrashLogAnalyzer.h"
#import "ThemeManager.h"
#import "CustomButton.h"
#import "utils.h"
#import "ios_uikit_bridge.h"
#import "WitchAIChatViewController.h"
#import "WitchLogReporter.h"
#import "WitchLogIndex.h"
#import <limits.h>
#import "AppSheet.h"
#import "ErrorPresenter.h"
#import "ModSourceService.h"
#import "ModrinthService.h"
#import "InstalledModsManager.h"
#import "VersionDirectoryManager.h"
#import "HapticManager.h"

static NSString *categoryLocalizedKey(CrashLogCategory category) {
    switch (category) {
        case CrashLogCategoryModConflict: return @"crash.screen.category.mod";
        case CrashLogCategoryError: return @"crash.screen.category.error";
        default: return @"crash.screen.category.raw";
    }
}

static NSString *MissingModNormalize(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return @"";
    NSMutableString *out = [NSMutableString string];
    NSString *lower = raw.lowercaseString;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static BOOL MissingModIsDigit(unichar c) { return c >= '0' && c <= '9'; }
static BOOL MissingModIsLetter(unichar c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

/// A jar's normalized name starts with the mod id, then a version or a loader
/// suffix ("sodium-fabric-0.5.8"). Plain containment would let "sodium" match
/// "sodium-extra", so require a token boundary on both sides.
static BOOL MissingModFilenameHasToken(NSString *normFile, NSString *token) {
    if (normFile.length == 0 || token.length < 3) return NO;
    NSRange search = NSMakeRange(0, normFile.length);
    while (search.length > 0) {
        NSRange r = [normFile rangeOfString:token options:0 range:search];
        if (r.location == NSNotFound) break;
        BOOL leftOK = (r.location == 0) ||
                      !MissingModIsLetter([normFile characterAtIndex:r.location - 1]);
        BOOL rightOK = NO;
        NSUInteger end = NSMaxRange(r);
        if (end >= normFile.length) {
            rightOK = YES;
        } else {
            unichar c = [normFile characterAtIndex:end];
            if (MissingModIsDigit(c)) {
                rightOK = YES;
            } else if (c == 'v' && end + 1 < normFile.length &&
                       MissingModIsDigit([normFile characterAtIndex:end + 1])) {
                rightOK = YES;
            } else {
                NSString *suffix = [normFile substringFromIndex:end];
                for (NSString *loader in @[@"fabric", @"forge", @"neoforge", @"quilt",
                                           @"common", @"universal", @"mc", @"jar"]) {
                    if (![suffix hasPrefix:loader]) continue;
                    NSUInteger n = loader.length;
                    if (suffix.length == n) { rightOK = YES; break; }
                    unichar d = [suffix characterAtIndex:n];
                    if (MissingModIsDigit(d) ||
                        (d == 'v' && n + 1 < suffix.length &&
                         MissingModIsDigit([suffix characterAtIndex:n + 1]))) {
                        rightOK = YES;
                        break;
                    }
                }
            }
        }
        if (leftOK && rightOK) return YES;
        NSUInteger nextLoc = r.location + 1;
        if (nextLoc >= normFile.length) break;
        search = NSMakeRange(nextLoc, normFile.length - nextLoc);
    }
    return NO;
}

typedef NS_ENUM(NSInteger, LogViewMode) {
    LogViewModeExcerpt = 0, // last 100 lines of current file
    LogViewModeFull,        // indexed whole file, virtualized rows
    LogViewModeResults,     // search hits (tap to jump)
    LogViewModeMissingMods, // install/enable missing dependency mods
};

typedef NS_ENUM(NSInteger, CrashSectionKind) {
    CrashSectionKindLog = 0,
    CrashSectionKindCrashReport,
    CrashSectionKindHsErr,
    CrashSectionKindMissingMods,
};

static const NSUInteger kWindowRadius = 200;   // lines before target
static const NSUInteger kWindowSize = 800;     // lines per window fetch
static const NSUInteger kCacheKeep = 2400;     // max cached lines
static const NSUInteger kMaxSearchHits = 2000;

@interface CrashScreenViewController () <UISearchBarDelegate, UITableViewDelegate, UITableViewDataSource, UITableViewDataSourcePrefetching>
@property (nonatomic) int exitCode;
@property (nonatomic) BOOL showingFullLog;
@property (nonatomic, strong) CrashLogAnalyzerResult *analysis;

@property (nonatomic, strong) UIImageView *backgroundImageView;
@property (nonatomic, strong) UIView *backgroundDimView;
@property (nonatomic, strong) UIStackView *rootStack;
@property (nonatomic, strong) UIView *summaryPanel;
@property (nonatomic, strong) UIStackView *summaryStack;
@property (nonatomic, strong) UIView *summarySpacer;
@property (nonatomic, strong) UIView *contentPanel;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIView *toolbarCard;
@property (nonatomic, strong) UIStackView *toolbarStack;

@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *codeLabel;
@property (nonatomic, strong) UILabel *categoryLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UIButton *closeButton;

@property (nonatomic, strong) UIStackView *actionGrid;
@property (nonatomic, strong) UIStackView *buttonRowAI;
@property (nonatomic, strong) UIStackView *buttonRowFile;
@property (nonatomic, strong) CustomButton *shareButton;
@property (nonatomic, strong) CustomButton *toggleButton;
@property (nonatomic, strong) CustomButton *aiChatButton;
@property (nonatomic, strong) CustomButton *sendButton;

@property (nonatomic, strong) UISearchBar *logSearchBar;
@property (nonatomic, strong) UILabel *matchLabel;
@property (nonatomic, strong) UISegmentedControl *fileSegments;
@property (nonatomic, strong) UIStackView *navRow;
@property (nonatomic, strong) CustomButton *topButton;
@property (nonatomic, strong) CustomButton *bottomButton;
@property (nonatomic, strong) CustomButton *goButton;

@property (nonatomic, strong) UITableView *logTable;
@property (nonatomic, strong) UIActivityIndicatorView *loadingIndicator;

@property (nonatomic, copy) NSArray<NSNumber *> *visibleSectionKinds;
@property (nonatomic) CrashSectionKind selectedSectionKind;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *missingModRows;
@property (nonatomic) BOOL missingModsPrepared;
@property (nonatomic) BOOL installingAllMissingMods;
@property (nonatomic) NSUInteger missingModsInstallDone;
@property (nonatomic) NSUInteger missingModsInstallTotal;
@property (nonatomic, strong) UIView *missingModsHeader;
@property (nonatomic, strong) UILabel *missingModsHeaderLabel;
@property (nonatomic, strong) CustomButton *installAllMissingButton;

@property (nonatomic, strong) NSLayoutConstraint *summaryWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *summaryHeightConstraint;
@property (nonatomic) BOOL horizontalLayout;
@property (nonatomic) CGSize lastLayoutSize;

// Log engine state. Heavy objects live here; UI only holds a window.
@property (nonatomic) LogViewMode viewMode;
@property (nonatomic, copy) NSString *currentPath;
@property (nonatomic, strong) WitchLogFileInfo *fileInfo;   // lite (excerpt) or indexed (full)
@property (nonatomic, strong) WitchLogReader *reader;
@property (nonatomic, strong) WitchLogIndexer *indexer;
@property (nonatomic) BOOL indexing;
@property (nonatomic, copy) NSArray<NSString *> *excerptLines;
@property (nonatomic, copy) NSArray<NSString *> *filteredExcerpt; // excerpt search
@property (nonatomic) NSUInteger excerptStartLine;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *lineCache;
@property (nonatomic) NSUInteger totalLines;
@property (nonatomic) NSUInteger windowBase; // base line of cached window
@property (nonatomic) BOOL windowLoading;
@property (nonatomic) NSUInteger pendingLine;
@property (nonatomic) BOOL windowLoadQueued;
@property (nonatomic, copy) NSArray<NSNumber *> *hitLines;
@property (nonatomic, copy) NSArray<NSString *> *hitTexts;
@property (nonatomic, copy) NSString *searchQuery;
@property (atomic) NSUInteger searchSeq;
@end

#pragma mark - Log cell

// A fixed-height cell keeps 100k-line logs smooth. Two lines are enough to
// scan a crash; long lines can be copied from the context menu.
@interface CrashLogCell : UITableViewCell
@property (nonatomic, strong) UILabel *numberLabel;
@property (nonatomic, strong) UILabel *logLabel;
@property (nonatomic, strong) UIView *separator;
@property (nonatomic, strong) UIFont *numberFont;
@property (nonatomic, strong) UIFont *logFont;
- (void)applyTheme:(ThemeManager *)theme;
- (void)setNumber:(NSUInteger)number text:(NSString *)text showNumber:(BOOL)showNumber;
@end

@implementation CrashLogCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;

        _numberLabel = [[UILabel alloc] init];
        _numberLabel.textAlignment = NSTextAlignmentRight;
        _numberLabel.numberOfLines = 1;
        _numberLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_numberLabel];

        _logLabel = [[UILabel alloc] init];
        _logLabel.numberOfLines = 2;
        _logLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_logLabel];

        _separator = [[UIView alloc] init];
        [self.contentView addSubview:_separator];

        _numberFont = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightRegular];
        _logFont = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
        _numberLabel.font = _numberFont;
        _logLabel.font = _logFont;
    }
    return self;
}

- (void)applyTheme:(ThemeManager *)theme {
    _numberLabel.textColor = [theme.secondaryTextColor colorWithAlphaComponent:0.85];
    _logLabel.textColor = theme.primaryTextColor;
    _separator.backgroundColor = [theme.separatorColor colorWithAlphaComponent:0.45];
}

- (void)setNumber:(NSUInteger)number text:(NSString *)text showNumber:(BOOL)showNumber {
    _numberLabel.hidden = !showNumber;
    _numberLabel.text = showNumber ? [NSString stringWithFormat:@"%lu", (unsigned long)number] : nil;
    _logLabel.text = text ?: @"";
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat inset = 12.0;
    CGFloat numberWidth = 48.0;
    CGFloat logX = _numberLabel.hidden ? inset : inset + numberWidth + 8.0;
    CGFloat logWidth = MAX(0, CGRectGetWidth(bounds) - logX - inset);
    CGFloat textY = 5.0;
    CGFloat textH = MAX(0, CGRectGetHeight(bounds) - 10.0);
    _numberLabel.frame = _numberLabel.hidden ? CGRectZero : CGRectMake(inset, textY, numberWidth, textH);
    _logLabel.frame = CGRectMake(logX, textY, logWidth, textH);
    _separator.frame = CGRectMake(inset, CGRectGetHeight(bounds) - 0.5, MAX(0, CGRectGetWidth(bounds) - inset * 2), 0.5);
}

@end

#pragma mark - Missing mod cell

@interface MissingModCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIView *separator;
@property (nonatomic, copy) NSString *status;
@property (nonatomic, copy) void (^onAction)(void);
- (void)applyTheme:(ThemeManager *)theme;
- (void)configureWithRow:(NSDictionary *)row;
@end

@implementation MissingModCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;

        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"puzzlepiece.extension.fill"]];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self.contentView addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
        _subtitleLabel.numberOfLines = 1;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_subtitleLabel];

        _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _actionButton.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
        _actionButton.layer.cornerRadius = 8;
        _actionButton.layer.borderWidth = 1;
        _actionButton.clipsToBounds = YES;
        [_actionButton addTarget:self action:@selector(actionTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_actionButton];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.hidesWhenStopped = YES;
        _spinner.userInteractionEnabled = NO;
        [self.contentView addSubview:_spinner];

        _separator = [[UIView alloc] init];
        [self.contentView addSubview:_separator];
    }
    return self;
}

- (void)actionTapped {
    if (self.onAction) self.onAction();
}

- (void)applyTheme:(ThemeManager *)theme {
    _titleLabel.textColor = theme.primaryTextColor;
    _subtitleLabel.textColor = theme.secondaryTextColor;
    _iconView.tintColor = theme.accentColor;
    _separator.backgroundColor = [theme.separatorColor colorWithAlphaComponent:0.45];
    _spinner.color = theme.accentColor;

    NSString *status = self.status ?: @"missing";
    UIColor *accent = theme.accentColor;
    UIColor *contrast = [theme contrastTextColorForBackground:accent];
    if ([status isEqualToString:@"installed"]) {
        _actionButton.backgroundColor = UIColor.clearColor;
        _actionButton.layer.borderColor = UIColor.clearColor.CGColor;
        [_actionButton setTitleColor:theme.secondaryTextColor forState:UIControlStateNormal];
        _actionButton.enabled = NO;
    } else if ([status isEqualToString:@"disabled"]) {
        _actionButton.backgroundColor = UIColor.clearColor;
        _actionButton.layer.borderColor = accent.CGColor;
        [_actionButton setTitleColor:accent forState:UIControlStateNormal];
        _actionButton.enabled = YES;
    } else if ([status isEqualToString:@"resolving"] || [status isEqualToString:@"downloading"]) {
        _actionButton.backgroundColor = [theme.separatorColor colorWithAlphaComponent:0.32];
        _actionButton.layer.borderColor = UIColor.clearColor.CGColor;
        [_actionButton setTitleColor:theme.secondaryTextColor forState:UIControlStateNormal];
        _actionButton.enabled = NO;
    } else {
        _actionButton.backgroundColor = accent;
        _actionButton.layer.borderColor = accent.CGColor;
        [_actionButton setTitleColor:contrast forState:UIControlStateNormal];
        _actionButton.enabled = YES;
    }
}

- (void)configureWithRow:(NSDictionary *)row {
    NSString *status = [row[@"status"] isKindOfClass:[NSString class]] ? row[@"status"] : @"missing";
    self.status = status;

    NSString *title = row[@"title"];
    if (![title isKindOfClass:[NSString class]] || title.length == 0) title = row[@"name"];
    if (![title isKindOfClass:[NSString class]] || title.length == 0) title = row[@"id"];
    _titleLabel.text = title ?: @"";

    NSString *subtitle = nil;
    if ([status isEqualToString:@"installed"]) {
        subtitle = localize(@"mod.dependency_installed", nil);
    } else if ([status isEqualToString:@"disabled"]) {
        subtitle = localize(@"crash.screen.missing_mods.disabled_note", nil);
    } else if ([status isEqualToString:@"resolving"]) {
        subtitle = localize(@"crash.screen.missing_mods.resolving", nil);
    } else if ([status isEqualToString:@"downloading"]) {
        double p = [row[@"progress"] doubleValue];
        subtitle = [NSString stringWithFormat:localize(@"crash.screen.missing_mods.downloading", nil),
                    (int)(MAX(0, MIN(1, p)) * 100)];
    } else if ([status isEqualToString:@"failed"]) {
        subtitle = row[@"error"] ?: localize(@"crash.screen.missing_mods.failed", nil);
    } else {
        NSString *reqBy = row[@"required_by"];
        if ([reqBy isKindOfClass:[NSString class]] && reqBy.length > 0) {
            subtitle = [NSString stringWithFormat:localize(@"crash.screen.missing_mods.required_by", nil), reqBy];
        } else {
            subtitle = localize(@"mod.dependency_missing", nil);
        }
    }
    _subtitleLabel.text = subtitle ?: @"";

    NSString *actionTitle = nil;
    BOOL spinner = NO;
    if ([status isEqualToString:@"installed"]) {
        actionTitle = localize(@"crash.screen.missing_mods.enabled", nil);
    } else if ([status isEqualToString:@"disabled"]) {
        actionTitle = localize(@"crash.screen.missing_mods.enable", nil);
    } else if ([status isEqualToString:@"resolving"]) {
        actionTitle = @"";
        spinner = YES;
    } else if ([status isEqualToString:@"downloading"]) {
        actionTitle = [NSString stringWithFormat:@"%d%%", (int)(MAX(0, MIN(1, [row[@"progress"] doubleValue])) * 100)];
    } else if ([status isEqualToString:@"failed"]) {
        actionTitle = localize(@"crash.screen.missing_mods.retry", nil);
    } else {
        actionTitle = localize(@"crash.screen.missing_mods.download", nil);
    }
    [_actionButton setTitle:actionTitle forState:UIControlStateNormal];
    if (spinner) [_spinner startAnimating];
    else [_spinner stopAnimating];

    [self applyTheme:ThemeManager.shared];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat inset = 12.0;
    CGFloat iconSize = 28.0;
    CGFloat buttonWidth = 92.0;
    CGFloat textX = inset + iconSize + 10.0;
    CGFloat textWidth = MAX(0, CGRectGetWidth(bounds) - textX - buttonWidth - inset - 10.0);
    CGFloat height = CGRectGetHeight(bounds);
    _iconView.frame = CGRectMake(inset, (height - iconSize) / 2.0, iconSize, iconSize);
    _titleLabel.frame = CGRectMake(textX, 8.0, textWidth, 20.0);
    _subtitleLabel.frame = CGRectMake(textX, height - 26.0, textWidth, 18.0);
    _actionButton.frame = CGRectMake(CGRectGetWidth(bounds) - inset - buttonWidth,
                                     (height - 32.0) / 2.0, buttonWidth, 32.0);
    _spinner.center = _actionButton.center;
    _separator.frame = CGRectMake(textX, height - 0.5, MAX(0, CGRectGetWidth(bounds) - textX - inset), 0.5);
}

@end

@implementation CrashScreenViewController

- (instancetype)initWithExitCode:(int)code {
    self = [super init];
    if (self) {
        _exitCode = code;
        _showingFullLog = NO;
        _viewMode = LogViewModeExcerpt;
        _excerptStartLine = 0;
        _lineCache = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)shouldAutorotate {
    // Locking rotation prevents the freeze that happened when the crash
    // screen rotated after unlock (the frozen game surface below could not
    // relayout safely).
    return NO;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return amethyst_orientation_mask();
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return [UIApplication.sharedApplication.windows.firstObject windowScene].interfaceOrientation;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self setupViews];
    [self updateColors];
    [self updateLayoutForSize:self.view.bounds.size];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(clearLineCache) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    [self runAnalysis];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [self updateLayoutForSize:size];
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self.view layoutIfNeeded];
    } completion:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    if (fabs(size.width - self.lastLayoutSize.width) > 0.5 ||
        fabs(size.height - self.lastLayoutSize.height) > 0.5) {
        [self updateLayoutForSize:size];
    }
    [self layoutMissingModsTableHeader];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_indexer cancel];
    _searchSeq++;
}

#pragma mark - Setup

- (void)setupViews {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.backgroundColor;
    self.view.clipsToBounds = YES;

    _backgroundImageView = [[UIImageView alloc] init];
    _backgroundImageView.translatesAutoresizingMaskIntoConstraints = NO;
    _backgroundImageView.contentMode = UIViewContentModeScaleAspectFill;
    _backgroundImageView.clipsToBounds = YES;
    _backgroundImageView.hidden = YES;
    [self.view addSubview:_backgroundImageView];

    _backgroundDimView = [[UIView alloc] init];
    _backgroundDimView.translatesAutoresizingMaskIntoConstraints = NO;
    _backgroundDimView.userInteractionEnabled = NO;
    [self.view addSubview:_backgroundDimView];

    _rootStack = [[UIStackView alloc] init];
    _rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    _rootStack.axis = UILayoutConstraintAxisVertical;
    _rootStack.alignment = UIStackViewAlignmentFill;
    _rootStack.distribution = UIStackViewDistributionFill;
    _rootStack.spacing = 10;
    [self.view addSubview:_rootStack];

    [NSLayoutConstraint activateConstraints:@[
        [_backgroundImageView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_backgroundImageView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_backgroundImageView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_backgroundImageView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_backgroundDimView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_backgroundDimView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_backgroundDimView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_backgroundDimView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_rootStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [_rootStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [_rootStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [_rootStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
    ]];

    // Summary card: compact on top in portrait, a proper sidebar in landscape.
    _summaryPanel = [[UIView alloc] init];
    _summaryPanel.translatesAutoresizingMaskIntoConstraints = NO;
    _summaryPanel.backgroundColor = theme.cardBackgroundColor;
    _summaryPanel.layer.cornerRadius = 18;
    _summaryPanel.layer.borderWidth = 1;
    _summaryPanel.layer.borderColor = [theme.separatorColor colorWithAlphaComponent:0.55].CGColor;
    _summaryPanel.clipsToBounds = YES;
    [_rootStack addArrangedSubview:_summaryPanel];

    _summaryStack = [[UIStackView alloc] init];
    _summaryStack.translatesAutoresizingMaskIntoConstraints = NO;
    _summaryStack.axis = UILayoutConstraintAxisVertical;
    _summaryStack.spacing = 8;
    _summaryStack.alignment = UIStackViewAlignmentFill;
    [_summaryPanel addSubview:_summaryStack];

    _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.triangle.fill"]];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [_iconView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    _titleLabel.text = localize(@"crash.screen.title", nil);
    _titleLabel.numberOfLines = 2;
    [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisVertical];

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_closeButton setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    _closeButton.accessibilityLabel = localize(@"crash.screen.close", nil);
    [_closeButton addTarget:self action:@selector(actionClose) forControlEvents:UIControlEventTouchUpInside];
    [_closeButton.widthAnchor constraintEqualToConstant:32].active = YES;
    [_closeButton.heightAnchor constraintEqualToConstant:32].active = YES;

    UIStackView *headerRow = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _closeButton]];
    headerRow.translatesAutoresizingMaskIntoConstraints = NO;
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 10;
    [_summaryStack addArrangedSubview:headerRow];
    [_iconView.widthAnchor constraintEqualToConstant:32].active = YES;
    [_iconView.heightAnchor constraintEqualToConstant:32].active = YES;

    _codeLabel = [[UILabel alloc] init];
    _codeLabel.font = [UIFont monospacedDigitSystemFontOfSize:36 weight:UIFontWeightHeavy];
    _codeLabel.adjustsFontSizeToFitWidth = YES;
    _codeLabel.minimumScaleFactor = 0.65;
    _codeLabel.numberOfLines = 1;
    [_summaryStack addArrangedSubview:_codeLabel];

    _categoryLabel = [[UILabel alloc] init];
    _categoryLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    _categoryLabel.numberOfLines = 2;
    [_summaryStack addArrangedSubview:_categoryLabel];

    _versionLabel = [[UILabel alloc] init];
    _versionLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _versionLabel.numberOfLines = 1;
    _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    NSString *ver = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0";
    _versionLabel.text = [NSString stringWithFormat:@"Witch v%@", ver];
    [_summaryStack addArrangedSubview:_versionLabel];

    // 2x2 action grid: every crash action stays visible on narrow phones
    // without a horizontally scrolling strip that hid the toggles.
    _aiChatButton = [[CustomButton alloc] initWithStyle:CustomButtonStylePrimary title:localize(@"crash.screen.ai_chat", nil)];
    [_aiChatButton addTarget:self action:@selector(actionAIChat) forControlEvents:UIControlEventTouchUpInside];

    _sendButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.send", nil)];
    [_sendButton addTarget:self action:@selector(actionSendToDiscord) forControlEvents:UIControlEventTouchUpInside];

    _shareButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.share", nil)];
    [_shareButton addTarget:self action:@selector(actionShare) forControlEvents:UIControlEventTouchUpInside];

    _toggleButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.toggle_full", nil)];
    [_toggleButton addTarget:self action:@selector(actionToggleLog) forControlEvents:UIControlEventTouchUpInside];

    _buttonRowAI = [[UIStackView alloc] initWithArrangedSubviews:@[_aiChatButton, _sendButton]];
    _buttonRowAI.axis = UILayoutConstraintAxisHorizontal;
    _buttonRowAI.spacing = 8;
    _buttonRowAI.distribution = UIStackViewDistributionFillEqually;

    _buttonRowFile = [[UIStackView alloc] initWithArrangedSubviews:@[_shareButton, _toggleButton]];
    _buttonRowFile.axis = UILayoutConstraintAxisHorizontal;
    _buttonRowFile.spacing = 8;
    _buttonRowFile.distribution = UIStackViewDistributionFillEqually;

    _actionGrid = [[UIStackView alloc] initWithArrangedSubviews:@[_buttonRowAI, _buttonRowFile]];
    _actionGrid.translatesAutoresizingMaskIntoConstraints = NO;
    _actionGrid.axis = UILayoutConstraintAxisVertical;
    _actionGrid.spacing = 8;
    _actionGrid.distribution = UIStackViewDistributionFillEqually;
    [_summaryStack addArrangedSubview:_actionGrid];
    [_actionGrid.heightAnchor constraintEqualToConstant:84].active = YES;

    for (UIButton *button in @[_aiChatButton, _sendButton, _shareButton, _toggleButton]) {
        [button.heightAnchor constraintEqualToConstant:38].active = YES;
    }

    _summarySpacer = [[UIView alloc] init];
    _summarySpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [_summarySpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [_summarySpacer.heightAnchor constraintGreaterThanOrEqualToConstant:0].active = YES;
    [_summaryStack addArrangedSubview:_summarySpacer];

    [NSLayoutConstraint activateConstraints:@[
        [_summaryStack.topAnchor constraintEqualToAnchor:_summaryPanel.topAnchor constant:14],
        [_summaryStack.leadingAnchor constraintEqualToAnchor:_summaryPanel.leadingAnchor constant:14],
        [_summaryStack.trailingAnchor constraintEqualToAnchor:_summaryPanel.trailingAnchor constant:-14],
        [_summaryStack.bottomAnchor constraintEqualToAnchor:_summaryPanel.bottomAnchor constant:-14],

    ]];

    _summaryWidthConstraint = [_summaryPanel.widthAnchor constraintEqualToConstant:280];
    _summaryHeightConstraint = [_summaryPanel.heightAnchor constraintEqualToAnchor:_summaryStack.heightAnchor constant:28];
    _summaryHeightConstraint.active = YES;

    // Main content: file picker + search + virtualized log table.
    _contentPanel = [[UIView alloc] init];
    _contentPanel.translatesAutoresizingMaskIntoConstraints = NO;
    [_rootStack addArrangedSubview:_contentPanel];

    _contentStack = [[UIStackView alloc] init];
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.spacing = 10;
    _contentStack.alignment = UIStackViewAlignmentFill;
    _contentStack.distribution = UIStackViewDistributionFill;
    [_contentPanel addSubview:_contentStack];
    [NSLayoutConstraint activateConstraints:@[
        [_contentStack.topAnchor constraintEqualToAnchor:_contentPanel.topAnchor],
        [_contentStack.leadingAnchor constraintEqualToAnchor:_contentPanel.leadingAnchor],
        [_contentStack.trailingAnchor constraintEqualToAnchor:_contentPanel.trailingAnchor],
        [_contentStack.bottomAnchor constraintEqualToAnchor:_contentPanel.bottomAnchor],
    ]];

    _toolbarCard = [[UIView alloc] init];
    _toolbarCard.translatesAutoresizingMaskIntoConstraints = NO;
    _toolbarCard.backgroundColor = theme.cardBackgroundColor;
    _toolbarCard.layer.cornerRadius = 14;
    _toolbarCard.layer.borderWidth = 1;
    _toolbarCard.layer.borderColor = [theme.separatorColor colorWithAlphaComponent:0.55].CGColor;
    _toolbarCard.clipsToBounds = YES;
    [_contentStack addArrangedSubview:_toolbarCard];

    _toolbarStack = [[UIStackView alloc] init];
    _toolbarStack.translatesAutoresizingMaskIntoConstraints = NO;
    _toolbarStack.axis = UILayoutConstraintAxisVertical;
    _toolbarStack.spacing = 6;
    _toolbarStack.alignment = UIStackViewAlignmentFill;
    [_toolbarCard addSubview:_toolbarStack];
    [NSLayoutConstraint activateConstraints:@[
        [_toolbarStack.topAnchor constraintEqualToAnchor:_toolbarCard.topAnchor constant:10],
        [_toolbarStack.leadingAnchor constraintEqualToAnchor:_toolbarCard.leadingAnchor constant:10],
        [_toolbarStack.trailingAnchor constraintEqualToAnchor:_toolbarCard.trailingAnchor constant:-10],
        [_toolbarStack.bottomAnchor constraintEqualToAnchor:_toolbarCard.bottomAnchor constant:-10],
    ]];

    _fileSegments = [[UISegmentedControl alloc] initWithItems:@[]];
    _fileSegments.selectedSegmentIndex = UISegmentedControlNoSegment;
    [ThemeManager.shared styleSegmentedControl:_fileSegments];
    [_fileSegments addTarget:self action:@selector(actionSwitchFile) forControlEvents:UIControlEventValueChanged];
    [_toolbarStack addArrangedSubview:_fileSegments];
    [_fileSegments.heightAnchor constraintEqualToConstant:32].active = YES;

    _logSearchBar = [[UISearchBar alloc] init];
    _logSearchBar.searchBarStyle = UISearchBarStyleMinimal;
    _logSearchBar.placeholder = localize(@"crash.screen.search_placeholder", nil);
    _logSearchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _logSearchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    _logSearchBar.spellCheckingType = UITextSpellCheckingTypeNo;
    _logSearchBar.enablesReturnKeyAutomatically = NO;
    _logSearchBar.delegate = self;
    [_toolbarStack addArrangedSubview:_logSearchBar];
    [_logSearchBar.heightAnchor constraintEqualToConstant:44].active = YES;

    _navRow = [[UIStackView alloc] init];
    _navRow.axis = UILayoutConstraintAxisHorizontal;
    _navRow.spacing = 8;
    _navRow.alignment = UIStackViewAlignmentCenter;
    [_toolbarStack addArrangedSubview:_navRow];
    [_navRow.heightAnchor constraintEqualToConstant:30].active = YES;

    _topButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.top", nil)];
    [_topButton addTarget:self action:@selector(actionGoTop) forControlEvents:UIControlEventTouchUpInside];
    [_navRow addArrangedSubview:_topButton];

    _bottomButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.bottom", nil)];
    [_bottomButton addTarget:self action:@selector(actionGoBottom) forControlEvents:UIControlEventTouchUpInside];
    [_navRow addArrangedSubview:_bottomButton];

    _goButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleSecondary title:localize(@"crash.screen.go_line", nil)];
    [_goButton addTarget:self action:@selector(actionGoLine) forControlEvents:UIControlEventTouchUpInside];
    [_navRow addArrangedSubview:_goButton];

    UIView *navSpacer = [[UIView alloc] init];
    [navSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [navSpacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_navRow addArrangedSubview:navSpacer];

    _matchLabel = [[UILabel alloc] init];
    _matchLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _matchLabel.textAlignment = NSTextAlignmentRight;
    _matchLabel.numberOfLines = 1;
    _matchLabel.lineBreakMode = NSLineBreakByTruncatingHead;
    [_matchLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_matchLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_navRow addArrangedSubview:_matchLabel];

    for (UIButton *button in @[_topButton, _bottomButton, _goButton]) {
        [button.heightAnchor constraintEqualToConstant:30].active = YES;
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:62].active = YES;
    }

    _logTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _logTable.translatesAutoresizingMaskIntoConstraints = NO;
    _logTable.delegate = self;
    _logTable.dataSource = self;
    _logTable.prefetchDataSource = self;
    _logTable.separatorStyle = UITableViewCellSeparatorStyleNone;
    _logTable.backgroundColor = theme.cardBackgroundColor;
    _logTable.layer.cornerRadius = 14;
    _logTable.clipsToBounds = YES;
    _logTable.rowHeight = 40;
    _logTable.estimatedRowHeight = 40;
    _logTable.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [_logTable registerClass:[CrashLogCell class] forCellReuseIdentifier:@"LogCell"];
    [_logTable registerClass:[MissingModCell class] forCellReuseIdentifier:@"MissingModCell"];
    [_contentStack addArrangedSubview:_logTable];
    [_logTable.heightAnchor constraintGreaterThanOrEqualToConstant:100].active = YES;
    [_logTable setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisVertical];
    [_logTable setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisVertical];

    _loadingIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _loadingIndicator.translatesAutoresizingMaskIntoConstraints = NO;
    _loadingIndicator.hidesWhenStopped = YES;
    [self.view addSubview:_loadingIndicator];
    [NSLayoutConstraint activateConstraints:@[
        [_loadingIndicator.centerXAnchor constraintEqualToAnchor:_logTable.centerXAnchor],
        [_loadingIndicator.centerYAnchor constraintEqualToAnchor:_logTable.centerYAnchor],
    ]];

    [self updateNavVisibility];
}

- (void)updateLayoutForSize:(CGSize)size {
    if (size.width < 1 || size.height < 1) return;
    self.lastLayoutSize = size;
    BOOL horizontal = size.width > size.height;
    self.horizontalLayout = horizontal;

    _rootStack.axis = horizontal ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    _rootStack.spacing = horizontal ? 14 : 10;

    _summaryWidthConstraint.constant = MIN(300, MAX(260, size.width * 0.3));
    _summaryWidthConstraint.active = horizontal;
    _summaryHeightConstraint.active = !horizontal;
    // The spacer soaks up slack in the landscape sidebar. Keep it out of the
    // vertical layout, otherwise its low hugging leaves the summary height
    // ambiguous and the panel keeps the tall height from the rotated state.
    _summarySpacer.hidden = !horizontal;

    [self.view setNeedsLayout];
}

- (void)updateNavVisibility {
    BOOL mods = (self.viewMode == LogViewModeMissingMods);
    BOOL full = (self.viewMode == LogViewModeFull);
    _navRow.hidden = !full;
    _logSearchBar.hidden = mods;
    _toggleButton.hidden = mods;
    _fileSegments.hidden = (self.visibleSectionKinds.count <= 1);
}

- (void)updateBackground {
    ThemeManager *theme = ThemeManager.shared;
    _backgroundImageView.image = theme.blurredBackgroundImage ?: theme.backgroundImage;
    _backgroundImageView.hidden = !theme.hasCustomBackground;
    _backgroundDimView.backgroundColor = theme.hasCustomBackground
        ? [theme.backgroundColor colorWithAlphaComponent:0.62]
        : theme.backgroundColor;
}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.backgroundColor;
    [self updateBackground];

    _summaryPanel.backgroundColor = theme.cardBackgroundColor;
    _summaryPanel.layer.borderColor = [theme.separatorColor colorWithAlphaComponent:0.55].CGColor;
    _toolbarCard.backgroundColor = theme.cardBackgroundColor;
    _toolbarCard.layer.borderColor = [theme.separatorColor colorWithAlphaComponent:0.55].CGColor;
    _logTable.backgroundColor = theme.cardBackgroundColor;

    _iconView.tintColor = theme.errorColor;
    _titleLabel.textColor = theme.primaryTextColor;
    _codeLabel.textColor = theme.errorColor;
    _categoryLabel.textColor = theme.secondaryTextColor;
    _versionLabel.textColor = theme.secondaryTextColor;
    _matchLabel.textColor = theme.secondaryTextColor;
    _closeButton.tintColor = theme.secondaryTextColor;
    _loadingIndicator.color = theme.accentColor;

    [theme styleSegmentedControl:_fileSegments];
    _logSearchBar.tintColor = theme.accentColor;
    UITextField *searchField = _logSearchBar.searchTextField;
    searchField.textColor = theme.primaryTextColor;
    searchField.backgroundColor = [theme.separatorColor colorWithAlphaComponent:0.32];
    searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:localize(@"crash.screen.search_placeholder", nil)
                                                                       attributes:@{NSForegroundColorAttributeName: theme.secondaryTextColor}];

    for (UITableViewCell *cell in _logTable.visibleCells) {
        if ([cell respondsToSelector:@selector(applyTheme:)]) {
            [(id)cell applyTheme:theme];
        }
    }
    _missingModsHeaderLabel.textColor = theme.primaryTextColor;
}

- (void)clearLineCache {
    [_lineCache removeAllObjects];
    [_logTable reloadData];
}

#pragma mark - Analysis (streaming, background)

- (void)runAnalysis {
    [_loadingIndicator startAnimating];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        CrashLogAnalyzerResult *analysis = [CrashLogAnalyzer analyzeWithExitCode:weakSelf.exitCode];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf applyAnalysis:analysis];
        });
    });
}

- (void)applyAnalysis:(CrashLogAnalyzerResult *)analysis {
    self.analysis = analysis;
    self.missingModsPrepared = NO;
    self.missingModRows = nil;
    self.installingAllMissingMods = NO;
    [_loadingIndicator stopAnimating];

    self.codeLabel.text = [NSString stringWithFormat:localize(@"crash.screen.code", nil), self.exitCode];
    self.categoryLabel.text = localize(categoryLocalizedKey(analysis.category), nil);
    NSString *ver = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1.0";
    if (analysis.totalBytes > 0) {
        NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)analysis.totalBytes
                                                        countStyle:NSByteCountFormatterCountStyleFile];
        self.versionLabel.text = [NSString stringWithFormat:@"Witch v%@ · %@", ver, size];
    } else {
        self.versionLabel.text = [NSString stringWithFormat:@"Witch v%@", ver];
    }

    // Missing dependencies are the most actionable crash: show that tab first.
    CrashSectionKind preferred = CrashSectionKindLog;
    if (analysis.missingMods.count > 0) {
        preferred = CrashSectionKindMissingMods;
    } else if (analysis.crashReportPath.length &&
               [[NSFileManager defaultManager] fileExistsAtPath:analysis.crashReportPath]) {
        preferred = CrashSectionKindCrashReport;
    } else if (analysis.hsErrPath.length &&
               [[NSFileManager defaultManager] fileExistsAtPath:analysis.hsErrPath]) {
        preferred = CrashSectionKindHsErr;
    }
    [self rebuildFileSegmentsPreferringKind:preferred];
    [self openCurrentFileExcerpt];
    [self scheduleAvailabilityRefresh];
}

/// Crash reports are often flushed to disk a moment after the crash screen
/// appears. Re-scan once or twice so their tabs appear without a manual retap.
- (void)scheduleAvailabilityRefresh {
    __weak typeof(self) weakSelf = self;
    for (NSNumber *delay in @[@1.5, @4.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            typeof(self) strong = weakSelf;
            if (!strong) return;
            [strong updateFileSegments];
        });
    }
}

- (BOOL)fileExistsForSectionKind:(CrashSectionKind)kind {
    if (!self.analysis) return NO;
    if (kind == CrashSectionKindMissingMods) return self.analysis.missingMods.count > 0;
    if (kind == CrashSectionKindLog) {
        return self.analysis.latestLogPath.length &&
               [[NSFileManager defaultManager] fileExistsAtPath:self.analysis.latestLogPath];
    }
    if (kind == CrashSectionKindCrashReport) {
        return self.analysis.crashReportPath.length &&
               [[NSFileManager defaultManager] fileExistsAtPath:self.analysis.crashReportPath];
    }
    if (kind == CrashSectionKindHsErr) {
        return self.analysis.hsErrPath.length &&
               [[NSFileManager defaultManager] fileExistsAtPath:self.analysis.hsErrPath];
    }
    return NO;
}

- (NSString *)titleForSectionKind:(CrashSectionKind)kind {
    if (kind == CrashSectionKindCrashReport) return localize(@"crash.screen.file.crash", nil);
    if (kind == CrashSectionKindHsErr) return localize(@"crash.screen.file.hserr", nil);
    if (kind == CrashSectionKindMissingMods) {
        return [NSString stringWithFormat:localize(@"crash.screen.file.missing_mods", nil),
                (unsigned long)self.analysis.missingMods.count];
    }
    return localize(@"crash.screen.file.log", nil);
}

- (void)updateFileSegments {
    [self rebuildFileSegmentsPreferringKind:self.selectedSectionKind];
}

- (void)rebuildFileSegmentsPreferringKind:(CrashSectionKind)preferred {
    if (self.analysis) [CrashLogAnalyzer refreshPathsForResult:self.analysis];

    NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
    if ([self fileExistsForSectionKind:CrashSectionKindLog]) [kinds addObject:@(CrashSectionKindLog)];
    if ([self fileExistsForSectionKind:CrashSectionKindCrashReport]) [kinds addObject:@(CrashSectionKindCrashReport)];
    if ([self fileExistsForSectionKind:CrashSectionKindHsErr]) [kinds addObject:@(CrashSectionKindHsErr)];
    if ([self fileExistsForSectionKind:CrashSectionKindMissingMods]) [kinds addObject:@(CrashSectionKindMissingMods)];

    BOOL changed = ![kinds isEqualToArray:self.visibleSectionKinds];
    self.visibleSectionKinds = kinds;

    if (changed) {
        [_fileSegments removeAllSegments];
        for (NSInteger i = 0; i < (NSInteger)kinds.count; i++) {
            CrashSectionKind kind = (CrashSectionKind)kinds[i].integerValue;
            [_fileSegments insertSegmentWithTitle:[self titleForSectionKind:kind] atIndex:i animated:NO];
        }
    } else {
        for (NSInteger i = 0; i < (NSInteger)kinds.count; i++) {
            CrashSectionKind kind = (CrashSectionKind)kinds[i].integerValue;
            [_fileSegments setTitle:[self titleForSectionKind:kind] forSegmentAtIndex:i];
        }
    }

    NSInteger currentIndex = _fileSegments.selectedSegmentIndex;
    NSInteger targetIndex = NSNotFound;
    NSInteger preferredIndex = [kinds indexOfObject:@(preferred)];
    if (preferredIndex != NSNotFound) {
        targetIndex = preferredIndex;
    } else if (currentIndex >= 0 && currentIndex < (NSInteger)kinds.count &&
               self.selectedSectionKind < CrashSectionKindMissingMods + 1 &&
               [kinds[currentIndex] integerValue] == self.selectedSectionKind) {
        targetIndex = currentIndex;
    } else if (kinds.count > 0) {
        targetIndex = 0;
    }

    if (targetIndex != NSNotFound && targetIndex < (NSInteger)kinds.count) {
        _fileSegments.selectedSegmentIndex = targetIndex;
        self.selectedSectionKind = (CrashSectionKind)kinds[targetIndex].integerValue;
    } else {
        _fileSegments.selectedSegmentIndex = UISegmentedControlNoSegment;
    }

    // Never show a switch button for a file that does not exist. With only one
    // available destination the segmented control is just noise.
    _fileSegments.hidden = (kinds.count <= 1);
    [self updateNavVisibility];
}

- (nullable NSString *)pathForSectionKind:(CrashSectionKind)kind {
    if (!self.analysis) return nil;
    NSString *p = nil;
    switch (kind) {
        case CrashSectionKindCrashReport: p = self.analysis.crashReportPath; break;
        case CrashSectionKindHsErr: p = self.analysis.hsErrPath; break;
        case CrashSectionKindLog: p = self.analysis.latestLogPath; break;
        default: return nil;
    }
    if (p.length && [[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    // Fallback direct query (in case refresh kept a stale nil).
    if (kind == CrashSectionKindCrashReport) {
        NSString *fresh = [CrashLogAnalyzer newestCrashReportPath];
        if (fresh.length) { self.analysis.crashReportPath = fresh; return fresh; }
    } else if (kind == CrashSectionKindHsErr) {
        NSString *fresh = [CrashLogAnalyzer newestHsErrPath];
        if (fresh.length) { self.analysis.hsErrPath = fresh; return fresh; }
    } else if (kind == CrashSectionKindLog) {
        NSString *fresh = [CrashLogAnalyzer latestLogPath];
        if (fresh.length && [[NSFileManager defaultManager] fileExistsAtPath:fresh]) {
            self.analysis.latestLogPath = fresh; return fresh;
        }
    }
    return nil;
}

- (NSString *)displayNameForSectionKind:(CrashSectionKind)kind {
    if (kind == CrashSectionKindCrashReport) return localize(@"crash.screen.file.crash", nil);
    if (kind == CrashSectionKindHsErr) return localize(@"crash.screen.file.hserr", nil);
    if (kind == CrashSectionKindMissingMods) {
        return [NSString stringWithFormat:localize(@"crash.screen.file.missing_mods", nil),
                (unsigned long)self.analysis.missingMods.count];
    }
    return localize(@"crash.screen.file.log", nil);
}

#pragma mark - File opening (bounded reads only)

/// Lite file info (stat only, no line scan) for excerpt mode.
- (WitchLogFileInfo *)liteInfoForPath:(NSString *)path {
    WitchLogFileInfo *info = [WitchLogFileInfo new];
    info.path = path;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    info.fileSize = attrs ? [attrs fileSize] : 0;
    info.modDate = attrs[NSFileModificationDate];
    info.lineCount = NSNotFound;
    WitchLogCheckpoint *zero = [WitchLogCheckpoint new];
    zero.line = 0; zero.byteOffset = 0;
    info.checkpoints = @[zero];
    return info;
}

- (void)openCurrentFileExcerpt {
    [self updateFileSegments];
    CrashSectionKind kind = self.selectedSectionKind;

    self.showingFullLog = NO;
    [self.toggleButton setTitle:localize(@"crash.screen.toggle_full", nil) forState:UIControlStateNormal];
    [self.indexer cancel];
    self.indexer = nil;
    self.indexing = NO;
    self.windowLoading = NO;
    self.windowLoadQueued = NO;
    self.excerptStartLine = 0;
    [self.lineCache removeAllObjects];
    self.hitLines = nil;
    self.hitTexts = nil;
    self.filteredExcerpt = nil;
    self.searchQuery = nil;
    self.logSearchBar.text = @"";

    if (kind == CrashSectionKindMissingMods) {
        self.currentPath = nil;
        self.viewMode = LogViewModeMissingMods;
        self.reader = nil;
        [self prepareMissingModsIfNeeded];
        self.logTable.tableHeaderView = [self missingModsTableHeader];
        [self updateMissingModsHeaderState];
        self.matchLabel.text = [NSString stringWithFormat:localize(@"crash.screen.missing_mods.count", nil),
                                (unsigned long)self.missingModRows.count];
        [self updateNavVisibility];
        [self.logTable reloadData];
        return;
    }

    NSString *path = [self pathForSectionKind:kind];
    self.currentPath = path;
    self.viewMode = LogViewModeExcerpt;
    self.logTable.tableHeaderView = nil;
    [self updateNavVisibility];
    if (!path.length || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        NSString *name = [self displayNameForSectionKind:kind];
        NSString *base = localize(@"ai.no_log_file", nil);
        self.excerptLines = @[[NSString stringWithFormat:@"%@ (%@)", base, name]];
        self.filteredExcerpt = nil;
        self.reader = nil;
        self.matchLabel.text = @"0";
        [self.logTable reloadData];
        return;
    }
    self.matchLabel.text = localize(@"crash.screen.loading", nil);
    __weak typeof(self) weakSelf = self;
    WitchLogFileInfo *lite = [self liteInfoForPath:path];
    self.fileInfo = lite;
    self.reader = [[WitchLogReader alloc] initWithFileInfo:lite];
    WitchLogReader *reader = self.reader;
    NSString *wantPath = path;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSUInteger start = 0;
        NSArray<NSString *> *tail = [reader syncReadTail:100 startLine:&start];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strong = weakSelf;
            if (!strong || ![strong.currentPath isEqualToString:wantPath]) return;
            strong.excerptLines = tail.count > 0 ? tail : @[localize(@"ai.no_log_file", nil)];
            strong.excerptStartLine = tail.count > 0 ? start : 0;
            strong.filteredExcerpt = nil;
            strong.matchLabel.text = [NSString stringWithFormat:localize(@"crash.lines", nil),
                                      (unsigned long)strong.excerptLines.count];
            [strong.logTable reloadData];
            if (tail.count > 0) {
                [strong.logTable scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]
                                       atScrollPosition:UITableViewScrollPositionTop animated:NO];
            }
        });
    });
}

- (void)actionSwitchFile {
    NSInteger selectedIndex = self.fileSegments.selectedSegmentIndex;
    if (selectedIndex >= 0 && selectedIndex < (NSInteger)self.visibleSectionKinds.count) {
        self.selectedSectionKind = (CrashSectionKind)self.visibleSectionKinds[selectedIndex].integerValue;
    }
    [self.view endEditing:YES];
    self.searchQuery = nil;
    self.logSearchBar.text = @"";
    // Refresh availability immediately so the user sees what exists.
    [self updateFileSegments];
    if (self.selectedSectionKind == CrashSectionKindMissingMods) {
        [self openCurrentFileExcerpt];
    } else if (self.showingFullLog) {
        [self enterFullMode];
    } else {
        [self openCurrentFileExcerpt];
    }
}

#pragma mark - Full mode (sparse index + virtualized rows)

- (void)actionToggleLog {
    if (!self.analysis) return;
    // Rescan before toggling: the file may have appeared since analysis.
    [CrashLogAnalyzer refreshPathsForResult:self.analysis];
    [self updateFileSegments];
    if (self.selectedSectionKind == CrashSectionKindMissingMods) return;
    if (self.showingFullLog) {
        [self openCurrentFileExcerpt];
    } else {
        [self enterFullMode];
    }
}

- (void)enterFullMode {
    [self updateFileSegments];
    CrashSectionKind kind = self.selectedSectionKind;
    if (kind == CrashSectionKindMissingMods) {
        [self openCurrentFileExcerpt];
        return;
    }
    NSString *path = [self pathForSectionKind:kind];
    if (!path.length || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        // Do NOT fall back to latestlog here — that showed the wrong file and
        // made users think Crash/hs_err "không cho xem". Stay on excerpt with
        // the friendly empty state.
        [self openCurrentFileExcerpt];
        return;
    }
    self.currentPath = path;
    self.showingFullLog = YES;
    self.viewMode = LogViewModeFull;
    [self.toggleButton setTitle:localize(@"crash.screen.toggle_excerpt", nil) forState:UIControlStateNormal];
    [self.logSearchBar setText:@""];
    self.searchQuery = nil;
    self.hitLines = nil;
    [self.lineCache removeAllObjects];
    [self updateNavVisibility];
    [self.indexer cancel];
    self.totalLines = 0;
    self.indexing = YES;
    self.windowLoading = NO;
    self.windowLoadQueued = NO;
    [self.logTable reloadData];
    self.matchLabel.text = localize(@"crash.screen.indexing", nil);
    __weak typeof(self) weakSelf = self;
    NSString *wantPath = path;
    WitchLogIndexer *indexer = [[WitchLogIndexer alloc] initWithPath:path checkpointEvery:4096];
    self.indexer = indexer;
    [indexer buildWithProgress:^(double fraction) {
        typeof(self) strong = weakSelf;
        if (!strong || ![strong.currentPath isEqualToString:wantPath]) return;
        strong.matchLabel.text = [NSString stringWithFormat:localize(@"crash.screen.indexing_pct", nil),
                                  (int)(fraction * 100)];
    } completion:^(WitchLogFileInfo *info, NSError *error) {
        typeof(self) strong = weakSelf;
        if (!strong || ![strong.currentPath isEqualToString:wantPath]) return;
        strong.indexing = NO;
        if (!info || error) {
            strong.matchLabel.text = error.localizedDescription ?: @"Error";
            return;
        }
        strong.fileInfo = info;
        strong.reader = [[WitchLogReader alloc] initWithFileInfo:info];
        strong.totalLines = info.lineCount;
        strong.matchLabel.text = [NSString stringWithFormat:localize(@"crash.lines", nil),
                                  (unsigned long)info.lineCount];
        [strong.logTable reloadData];
        // Start at the tail (where crashes are) with a real window loaded.
        if (info.lineCount > 0) [strong jumpToLine:info.lineCount - 1];
    }];
}

#pragma mark - Missing mods (auto-detected from log)

- (NSString *)missingModsDirectory {
    return InstalledModsManager.shared.modsDirForCurrentProfile;
}

- (NSString *)existingFilenameForMissingRow:(NSDictionary *)row {
    NSString *ident = row[@"id"];
    NSString *name = row[@"name"];
    NSString *projectId = row[@"project_id"];
    NSString *normIdent = MissingModNormalize(ident);
    NSString *normName = MissingModNormalize(name);
    NSString *normProject = MissingModNormalize(projectId);
    NSString *modsDir = [self missingModsDirectory];
    if (modsDir.length == 0) return nil;
    NSString *offDir = [modsDir stringByAppendingPathComponent:@"off"];
    NSFileManager *fm = [NSFileManager defaultManager];

    for (NSDictionary *item in [InstalledModsManager.shared allInstalledForCategory:InstalledItemCategoryMod]) {
        NSString *filename = item[@"filename"];
        if (![filename isKindOfClass:[NSString class]] || filename.length == 0) continue;
        NSString *pid = MissingModNormalize(item[@"project_id"]);
        NSString *title = MissingModNormalize(item[@"title"]);
        NSString *normFile = MissingModNormalize(filename);
        BOOL match = (normIdent.length > 0 && [pid isEqualToString:normIdent]) ||
                     (normProject.length > 0 && [pid isEqualToString:normProject]) ||
                     (normName.length > 0 && [title isEqualToString:normName]) ||
                     MissingModFilenameHasToken(normFile, normIdent) ||
                     MissingModFilenameHasToken(normFile, normProject) ||
                     MissingModFilenameHasToken(normFile, normName);
        if (!match) continue;
        if ([fm fileExistsAtPath:[modsDir stringByAppendingPathComponent:filename]] ||
            [fm fileExistsAtPath:[offDir stringByAppendingPathComponent:filename]]) {
            return filename;
        }
    }

    for (NSString *dir in @[modsDir, offDir]) {
        for (NSString *filename in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
            if (![filename.lowercaseString hasSuffix:@".jar"]) continue;
            NSString *normFile = MissingModNormalize(filename);
            if (MissingModFilenameHasToken(normFile, normIdent) ||
                MissingModFilenameHasToken(normFile, normProject) ||
                MissingModFilenameHasToken(normFile, normName)) {
                return filename;
            }
        }
    }
    return nil;
}

- (void)prepareMissingModsIfNeeded {
    if (self.missingModsPrepared) return;
    self.missingModsPrepared = YES;
    NSMutableArray<NSMutableDictionary *> *rows = [NSMutableArray array];
    for (NSDictionary *info in self.analysis.missingMods ?: @[]) {
        NSMutableDictionary *row = [info mutableCopy];
        row[@"status"] = @"missing";
        row[@"progress"] = @0;
        row[@"busy"] = @NO;
        NSString *existing = [self existingFilenameForMissingRow:row];
        if (existing.length > 0) {
            row[@"filename"] = existing;
            BOOL enabled = [InstalledModsManager.shared isEnabledForFilename:existing
                                                                   category:InstalledItemCategoryMod];
            row[@"status"] = enabled ? @"installed" : @"disabled";
        }
        [rows addObject:row];
    }
    self.missingModRows = rows;
    [self updateMissingModsHeaderState];
    for (NSMutableDictionary *row in rows) {
        if ([row[@"status"] isEqualToString:@"missing"]) {
            [self resolveMissingModRow:row completion:nil];
        }
    }
}

- (void)updateMissingModRowInUI:(NSMutableDictionary *)row {
    NSUInteger index = [self.missingModRows indexOfObjectIdenticalTo:row];
    if (index == NSNotFound) return;
    if (self.viewMode == LogViewModeMissingMods) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
        MissingModCell *cell = (MissingModCell *)[self.logTable cellForRowAtIndexPath:ip];
        if (cell) [cell configureWithRow:row];
    }
    [self updateMissingModsHeaderState];
}

- (void)resolveMissingModRow:(NSMutableDictionary *)row completion:(void (^)(BOOL))completion {
    if (!row) {
        if (completion) completion(NO);
        return;
    }
    if (row[@"resolvedVersion"] && row[@"resolvedMod"]) {
        if (completion) completion(YES);
        return;
    }
    NSMutableArray *waiters = row[@"resolveWaiters"];
    if (waiters) {
        if (completion) [waiters addObject:[completion copy]];
        return;
    }
    waiters = [NSMutableArray array];
    row[@"resolveWaiters"] = waiters;
    if (completion) [waiters addObject:[completion copy]];

    BOOL wasResolving = [row[@"status"] isEqualToString:@"missing"] ||
                        [row[@"status"] isEqualToString:@"failed"] ||
                        [row[@"status"] isEqualToString:@"resolving"];
    if (wasResolving) row[@"status"] = @"resolving";
    [self updateMissingModRowInUI:row];

    __weak typeof(self) weakSelf = self;
    void (^finish)(BOOL, NSDictionary *) = ^(BOOL ok, NSDictionary *project) {
        NSArray *callbacks = [row[@"resolveWaiters"] copy];
        [row removeObjectForKey:@"resolveWaiters"];
        typeof(self) strong = weakSelf;
        if (!strong) return;
        if (ok) {
            NSString *title = project[@"title"];
            if ([title isKindOfClass:[NSString class]] && title.length > 0) row[@"title"] = title;
            NSString *icon = project[@"icon_url"];
            if ([icon isKindOfClass:[NSString class]]) row[@"icon_url"] = icon;
        }
        NSString *existing = [strong existingFilenameForMissingRow:row];
        if (existing.length > 0) {
            row[@"filename"] = existing;
            BOOL enabled = [InstalledModsManager.shared isEnabledForFilename:existing
                                                                   category:InstalledItemCategoryMod];
            row[@"status"] = enabled ? @"installed" : @"disabled";
        } else if (wasResolving) {
            row[@"status"] = ok ? @"missing" : @"failed";
            if (!ok) row[@"error"] = localize(@"crash.screen.missing_mods.failed", nil);
        }
        [strong updateMissingModRowInUI:row];
        for (void (^cb)(BOOL) in callbacks) cb(ok);
    };

    void (^loadVersionsForProject)(NSDictionary *) = ^(NSDictionary *project) {
        typeof(self) strong = weakSelf;
        if (!strong) return;
        NSString *pid = project[@"project_id"];
        if (![pid isKindOfClass:[NSString class]] || pid.length == 0) pid = row[@"id"];
        NSDictionary *mod = @{@"project_id": pid ?: @"", @"_source": @"modrinth"};
        [ModSourceService loadVersionsForMod:mod completion:^(NSArray<NSDictionary *> *versions, NSError *error) {
            typeof(self) s = weakSelf;
            if (!s) return;
            if (error || versions.count == 0) { finish(NO, project); return; }
            NSDictionary *best = [s bestVersionForMissingRow:row versions:versions];
            if (!best) { finish(NO, project); return; }
            row[@"project_id"] = pid ?: @"";
            row[@"resolvedMod"] = mod;
            row[@"resolvedVersion"] = best;
            finish(YES, project);
        }];
    };

    NSString *identifier = row[@"id"];
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0) identifier = row[@"name"];
    NSString *displayName = row[@"name"];
    if (![displayName isKindOfClass:[NSString class]] || displayName.length == 0) displayName = identifier;
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0) {
        finish(NO, nil);
        return;
    }
    if (![displayName isKindOfClass:[NSString class]] || displayName.length == 0) displayName = identifier;

    [ModrinthService.shared loadProjectDetails:identifier completion:^(NSDictionary *raw, NSError *error) {
        if ([raw isKindOfClass:[NSDictionary class]] &&
            [raw[@"id"] isKindOfClass:[NSString class]] && [raw[@"id"] length] > 0) {
            NSDictionary *project = @{
                @"project_id": raw[@"id"],
                @"title": raw[@"title"] ?: displayName ?: identifier,
                @"icon_url": ([raw[@"icon_url"] isKindOfClass:[NSString class]] ? raw[@"icon_url"] : @""),
            };
            loadVersionsForProject(project);
            return;
        }
        [ModrinthService.shared searchProjectsWithType:@"mod"
                                                 query:displayName ?: identifier
                                                offset:0
                                                 limit:8
                                        categoryFilter:nil
                                          loaderFilter:nil
                                     gameVersionFilter:nil
                                           completion:^(NSArray<NSDictionary *> *hits, NSError *searchError) {
            NSDictionary *hit = nil;
            NSString *normIdent = MissingModNormalize(identifier);
            NSString *normName = MissingModNormalize(displayName);
            for (NSDictionary *candidate in hits) {
                NSString *pid = MissingModNormalize(candidate[@"project_id"]);
                NSString *title = MissingModNormalize(candidate[@"title"]);
                BOOL match = (normIdent.length > 0 && [pid isEqualToString:normIdent]) ||
                             (normName.length > 0 && [title isEqualToString:normName]) ||
                             (normIdent.length >= 4 && pid.length >= 4 &&
                              ([pid containsString:normIdent] || [normIdent containsString:pid])) ||
                             (normName.length >= 4 && title.length >= 4 &&
                              ([title containsString:normName] || [normName containsString:title]));
                if (match) { hit = candidate; break; }
            }
            if (!hit) { finish(NO, nil); return; }
            NSDictionary *project = @{
                @"project_id": hit[@"project_id"] ?: @"",
                @"title": hit[@"title"] ?: displayName ?: identifier,
                @"icon_url": ([hit[@"icon_url"] isKindOfClass:[NSString class]] ? hit[@"icon_url"] : @""),
            };
            loadVersionsForProject(project);
        }];
    }];
}

- (NSDictionary *)bestVersionForMissingRow:(NSDictionary *)row versions:(NSArray<NSDictionary *> *)versions {
    (void)row;
    VersionProfile *profile = VersionDirectoryManager.shared.currentProfile;
    NSString *mc = profile.mcVersion ?: VersionDirectoryManager.shared.currentVersion ?: @"";
    NSString *loader = profile.modLoader.lowercaseString ?: @"";
    BOOL vanilla = loader.length == 0 || [loader isEqualToString:@"vanilla"];
    NSDictionary *mcMatch = nil;
    NSDictionary *loaderMatch = nil;
    for (NSDictionary *ver in versions) {
        NSArray *gameVersions = ver[@"game_versions"];
        NSArray *loaders = ver[@"loaders"];
        BOOL vm = mc.length == 0 || [gameVersions containsObject:mc];
        BOOL lm = vanilla || [loaders containsObject:loader] ||
                  ([loader isEqualToString:@"quilt"] && [loaders containsObject:@"fabric"]);
        if (vm && lm) return ver;
        if (vm && !mcMatch) mcMatch = ver;
        if (lm && !loaderMatch) loaderMatch = ver;
    }
    // Never install a build for the wrong game version or loader: that only
    // turns a missing dependency into a different crash.
    if (mc.length > 0 && !vanilla) return nil;
    if (mc.length > 0) return mcMatch;
    if (!vanilla) return loaderMatch;
    return versions.firstObject;
}

- (void)installMissingModRow:(NSMutableDictionary *)row completion:(void (^)(BOOL))completion {
    if (!row) {
        if (completion) completion(NO);
        return;
    }
    if ([row[@"status"] isEqualToString:@"installed"]) {
        if (completion) completion(YES);
        return;
    }
    if ([row[@"busy"] boolValue]) {
        if (completion) completion(NO);
        return;
    }
    row[@"busy"] = @YES;

    __weak typeof(self) weakSelf = self;
    if ([row[@"status"] isEqualToString:@"disabled"]) {
        NSString *filename = row[@"filename"];
        BOOL ok = filename.length > 0 &&
            [InstalledModsManager.shared setEnabled:YES forFilename:filename category:InstalledItemCategoryMod];
        row[@"busy"] = @NO;
        if (ok) {
            row[@"status"] = @"installed";
            [HapticManager.shared play:HapticTypeSuccess];
        } else {
            row[@"status"] = @"failed";
            row[@"error"] = localize(@"crash.screen.missing_mods.enable_failed", nil);
        }
        [self updateMissingModRowInUI:row];
        if (completion) completion(ok);
        return;
    }

    void (^proceed)(void) = ^{
        typeof(self) strong = weakSelf;
        if (!strong) return;
        NSDictionary *version = row[@"resolvedVersion"];
        NSDictionary *mod = row[@"resolvedMod"];
        if (![version isKindOfClass:[NSDictionary class]] || ![mod isKindOfClass:[NSDictionary class]]) {
            row[@"busy"] = @NO;
            row[@"status"] = @"failed";
            row[@"error"] = localize(@"crash.screen.missing_mods.failed", nil);
            [strong updateMissingModRowInUI:row];
            if (completion) completion(NO);
            return;
        }
        if ([strong missingModsDirectory].length == 0) {
            row[@"busy"] = @NO;
            row[@"status"] = @"failed";
            row[@"error"] = localize(@"crash.screen.missing_mods.failed", nil);
            [strong updateMissingModRowInUI:row];
            if (completion) completion(NO);
            return;
        }
        row[@"status"] = @"downloading";
        row[@"progress"] = @0;
        [strong updateMissingModRowInUI:row];
        [ModSourceService downloadVersion:version ofMod:mod progress:^(float p) {
            row[@"progress"] = @(p);
            [strong updateMissingModRowInUI:row];
        } completion:^(NSString *path, NSError *error) {
            void (^handle)(void) = ^{
            typeof(self) s = weakSelf;
            if (!s) return;
            if (!path) {
                row[@"busy"] = @NO;
                row[@"status"] = @"failed";
                row[@"error"] = error.localizedDescription ?: localize(@"crash.screen.missing_mods.failed", nil);
                [s updateMissingModRowInUI:row];
                if (completion) completion(NO);
                return;
            }
            NSString *filename = version[@"filename"];
            if (![filename isKindOfClass:[NSString class]] || filename.length == 0) filename = @"mod.jar";
            filename = filename.lastPathComponent;
            if (filename.length == 0 || [filename isEqualToString:@"."] || [filename isEqualToString:@".."]) {
                filename = @"mod.jar";
            }
            if (![filename.lowercaseString hasSuffix:@".jar"]) {
                filename = [filename stringByAppendingPathExtension:@"jar"];
            }
            NSString *modsDir = [s missingModsDirectory];
            if (modsDir.length == 0) {
                row[@"busy"] = @NO;
                row[@"status"] = @"failed";
                row[@"error"] = localize(@"crash.screen.missing_mods.failed", nil);
                [s updateMissingModRowInUI:row];
                if (completion) completion(NO);
                return;
            }
            NSString *targetPath = [modsDir stringByAppendingPathComponent:filename];
            NSString *offPath = [[modsDir stringByAppendingPathComponent:@"off"]
                                 stringByAppendingPathComponent:filename];
            NSError *moveError = nil;
            [[NSFileManager defaultManager] createDirectoryAtPath:modsDir
                                      withIntermediateDirectories:YES attributes:nil error:nil];
            [[NSFileManager defaultManager] removeItemAtPath:targetPath error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:path toPath:targetPath error:&moveError];
            if (moveError) {
                row[@"busy"] = @NO;
                row[@"status"] = @"failed";
                row[@"error"] = moveError.localizedDescription ?: localize(@"crash.screen.missing_mods.failed", nil);
                [s updateMissingModRowInUI:row];
                if (completion) completion(NO);
                return;
            }
            [[NSFileManager defaultManager] removeItemAtPath:offPath error:nil];
            VersionProfile *profile = VersionDirectoryManager.shared.currentProfile;
            NSString *mcVersion = profile.mcVersion ?: VersionDirectoryManager.shared.currentVersion ?: @"";
            NSString *loader = profile.modLoader.lowercaseString ?: @"";
            [[InstalledModsManager shared] recordProjectId:(row[@"project_id"] ?: row[@"id"] ?: @"")
                                                     title:(row[@"title"] ?: row[@"name"] ?: row[@"id"] ?: filename)
                                             versionNumber:(version[@"version_number"] ?: @"")
                                                  filename:targetPath.lastPathComponent
                                                   iconURL:(row[@"icon_url"] ?: @"")
                                                    source:@"modrinth"
                                                  category:InstalledItemCategoryMod
                                                 mcVersion:mcVersion
                                                    loader:loader
                                               projectType:@"mod"
                                                   profile:nil];
            row[@"filename"] = targetPath.lastPathComponent;
            row[@"status"] = @"installed";
            row[@"busy"] = @NO;
            [HapticManager.shared play:HapticTypeSuccess];
            [s updateMissingModRowInUI:row];
            if (completion) completion(YES);
            };
            if (NSThread.isMainThread) handle();
            else dispatch_async(dispatch_get_main_queue(), handle);
        }];
    };

    if (row[@"resolvedVersion"]) {
        proceed();
    } else {
        [self resolveMissingModRow:row completion:^(BOOL ok) {
            if (ok) {
                proceed();
            } else {
                row[@"busy"] = @NO;
                if (![row[@"status"] isEqualToString:@"disabled"] &&
                    ![row[@"status"] isEqualToString:@"installed"]) {
                    row[@"status"] = @"failed";
                }
                [weakSelf updateMissingModRowInUI:row];
                if (completion) completion(NO);
            }
        }];
    }
}

- (void)actionInstallAllMissingMods {
    if (self.installingAllMissingMods) return;
    NSMutableArray<NSMutableDictionary *> *pending = [NSMutableArray array];
    for (NSMutableDictionary *row in self.missingModRows) {
        if (![row[@"status"] isEqualToString:@"installed"] && ![row[@"busy"] boolValue]) {
            [pending addObject:row];
        }
    }
    if (pending.count == 0) return;
    self.installingAllMissingMods = YES;
    self.missingModsInstallDone = 0;
    self.missingModsInstallTotal = pending.count;
    [self updateMissingModsHeaderState];
    [self installMissingModRows:pending index:0];
}

- (void)installMissingModRows:(NSArray<NSMutableDictionary *> *)rows index:(NSUInteger)index {
    if (index >= rows.count) {
        self.installingAllMissingMods = NO;
        self.missingModsInstallDone = 0;
        self.missingModsInstallTotal = 0;
        [self updateMissingModsHeaderState];
        if (self.viewMode == LogViewModeMissingMods) [self.logTable reloadData];
        return;
    }
    NSMutableDictionary *row = rows[index];
    [self installMissingModRow:row completion:^(BOOL ok) {
        (void)ok;
        self.missingModsInstallDone = index + 1;
        [self updateMissingModsHeaderState];
        [self installMissingModRows:rows index:index + 1];
    }];
}

- (UIView *)missingModsTableHeader {
    if (_missingModsHeader) return _missingModsHeader;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 58)];
    header.backgroundColor = UIColor.clearColor;

    _missingModsHeaderLabel = [[UILabel alloc] init];
    _missingModsHeaderLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _missingModsHeaderLabel.textColor = ThemeManager.shared.primaryTextColor;
    _missingModsHeaderLabel.numberOfLines = 1;
    _missingModsHeaderLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [header addSubview:_missingModsHeaderLabel];

    _installAllMissingButton = [[CustomButton alloc] initWithStyle:CustomButtonStylePrimary
                                                            title:localize(@"crash.screen.missing_mods.install_all", nil)];
    [_installAllMissingButton addTarget:self
                                 action:@selector(actionInstallAllMissingMods)
                       forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:_installAllMissingButton];

    _missingModsHeader = header;
    [self layoutMissingModsTableHeader];
    return header;
}

- (void)layoutMissingModsTableHeader {
    if (!_missingModsHeader || self.logTable.tableHeaderView != _missingModsHeader) return;
    CGFloat width = self.logTable.bounds.size.width;
    if (width <= 1) return;
    CGRect frame = _missingModsHeader.frame;
    BOOL widthChanged = (frame.size.width != width);
    frame.size.width = width;
    frame.size.height = 58;
    _missingModsHeader.frame = frame;
    CGFloat buttonWidth = 104;
    _missingModsHeaderLabel.frame = CGRectMake(14, 8, MAX(0, width - 14 * 2 - buttonWidth - 12), 20);
    _installAllMissingButton.frame = CGRectMake(width - 14 - buttonWidth, 13, buttonWidth, 32);
    if (widthChanged) self.logTable.tableHeaderView = _missingModsHeader;
}

- (void)updateMissingModsHeaderState {
    if (!_missingModsHeader) [self missingModsTableHeader];
    NSUInteger total = self.missingModRows.count;
    NSUInteger installed = 0;
    for (NSDictionary *row in self.missingModRows) {
        if ([row[@"status"] isEqualToString:@"installed"]) installed++;
    }
    if (self.installingAllMissingMods) {
        _missingModsHeaderLabel.text = [NSString stringWithFormat:
            localize(@"crash.screen.missing_mods.installing", nil),
            (unsigned long)self.missingModsInstallDone,
            (unsigned long)self.missingModsInstallTotal];
        [_installAllMissingButton setTitle:localize(@"crash.screen.missing_mods.installing_short", nil)
                                  forState:UIControlStateNormal];
        _installAllMissingButton.enabled = NO;
    } else {
        if (total > 0 && installed >= total) {
            _missingModsHeaderLabel.text = localize(@"crash.screen.missing_mods.all_installed", nil);
        } else if (installed > 0) {
            _missingModsHeaderLabel.text = [NSString stringWithFormat:
                localize(@"crash.screen.missing_mods.progress", nil),
                (unsigned long)installed, (unsigned long)total];
        } else {
            _missingModsHeaderLabel.text = [NSString stringWithFormat:
                localize(@"crash.screen.missing_mods.title", nil), (unsigned long)total];
        }
        [_installAllMissingButton setTitle:localize(@"crash.screen.missing_mods.install_all", nil)
                                  forState:UIControlStateNormal];
        _installAllMissingButton.enabled = installed < total;
    }
    _installAllMissingButton.alpha = _installAllMissingButton.enabled ? 1.0 : 0.5;
    if (self.viewMode == LogViewModeMissingMods && self.logTable.tableHeaderView != _missingModsHeader) {
        self.logTable.tableHeaderView = _missingModsHeader;
    }
    [self layoutMissingModsTableHeader];
}

#pragma mark - Windowed cache (only viewport lives in RAM)

- (void)fillCache:(NSArray<NSString *> *)lines base:(NSUInteger)base {
    // Evict anything outside the keep window.
    NSUInteger lo = base > 1000 ? base - 1000 : 0;
    NSUInteger hi = base + kWindowSize + 1000;
    NSMutableArray *drop = [NSMutableArray array];
    for (NSNumber *k in self.lineCache) {
        NSUInteger n = k.unsignedIntegerValue;
        if (n < lo || n >= hi) [drop addObject:k];
    }
    [self.lineCache removeObjectsForKeys:drop];
    // Enforce hard cap (evict farthest first).
    while (self.lineCache.count + lines.count > kCacheKeep && self.lineCache.count > 0) {
        NSNumber *farthest = nil;
        NSUInteger farDist = 0;
        for (NSNumber *k in self.lineCache) {
            NSUInteger n = k.unsignedIntegerValue;
            NSUInteger d = n > base ? n - base : base - n;
            if (!farthest || d > farDist) { farthest = k; farDist = d; }
        }
        if (farthest) [self.lineCache removeObjectForKey:farthest];
        else break;
    }
    for (NSUInteger i = 0; i < lines.count; i++) {
        self.lineCache[@(base + i)] = lines[i];
    }
    self.windowBase = base;
}

- (void)requestWindowAround:(NSUInteger)line {
    if (!self.reader || self.indexing || self.totalLines == 0) return;
    self.pendingLine = line;
    if (self.windowLoading) { self.windowLoadQueued = YES; return; }
    [self loadPendingWindow];
}

- (void)loadPendingWindow {
    NSUInteger target = self.pendingLine;
    NSUInteger start = target > kWindowRadius ? target - kWindowRadius : 0;
    self.windowLoading = YES;
    self.windowLoadQueued = NO;
    __weak typeof(self) weakSelf = self;
    WitchLogReader *reader = self.reader;
    NSString *wantPath = self.currentPath;
    [reader readLinesFrom:start count:kWindowSize completion:^(NSArray<NSString *> *lines, NSUInteger actualStart) {
        typeof(self) strong = weakSelf;
        if (!strong) return;
        strong.windowLoading = NO;
        if (![strong.currentPath isEqualToString:wantPath] ||
            strong.viewMode != LogViewModeFull) {
            if (strong.windowLoadQueued) [strong loadPendingWindow];
            return;
        }
        [strong fillCache:lines base:actualStart];
        // Reload only visible rows (no scroll jitter).
        NSArray<NSIndexPath *> *visible = [strong.logTable indexPathsForVisibleRows] ?: @[];
        NSMutableArray<NSIndexPath *> *missing = [NSMutableArray array];
        for (NSIndexPath *ip in visible) {
            NSString *line = strong.lineCache[@((NSUInteger)ip.row)];
            if (!line) [missing addObject:ip];
            else {
                CrashLogCell *cell = (CrashLogCell *)[strong.logTable cellForRowAtIndexPath:ip];
                [cell setNumber:(NSUInteger)ip.row + 1 text:line showNumber:YES];
            }
        }
        if (missing.count > 0) [strong.logTable reloadRowsAtIndexPaths:missing withRowAnimation:UITableViewRowAnimationNone];
        if (strong.windowLoadQueued) [strong loadPendingWindow];
    }];
}

- (void)jumpToLine:(NSUInteger)line {
    if (self.viewMode != LogViewModeFull || self.indexing || self.totalLines == 0) return;
    if (line >= self.totalLines) line = self.totalLines - 1;
    NSUInteger start = line > kWindowRadius ? line - kWindowRadius : 0;
    self.matchLabel.text = localize(@"crash.screen.loading", nil);
    __weak typeof(self) weakSelf = self;
    WitchLogReader *reader = self.reader;
    NSString *wantPath = self.currentPath;
    NSUInteger wantLine = line;
    [reader readLinesFrom:start count:kWindowSize completion:^(NSArray<NSString *> *lines, NSUInteger actualStart) {
        typeof(self) strong = weakSelf;
        if (!strong || ![strong.currentPath isEqualToString:wantPath] ||
            strong.viewMode != LogViewModeFull) return;
        [strong fillCache:lines base:actualStart];
        strong.windowLoading = NO;
        [strong.logTable reloadData];
        NSIndexPath *ip = [NSIndexPath indexPathForRow:wantLine inSection:0];
        [strong.logTable scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
        [strong updatePositionLabel];
    }];
}

- (void)updatePositionLabel {
    NSArray<NSIndexPath *> *visible = [self.logTable indexPathsForVisibleRows];
    NSUInteger first = self.totalLines;
    for (NSIndexPath *ip in visible) first = MIN(first, (NSUInteger)ip.row);
    if (first == self.totalLines) first = 0;
    self.matchLabel.text = [NSString stringWithFormat:localize(@"crash.screen.position", nil),
                            (unsigned long)(first + 1), (unsigned long)self.totalLines];
}

#pragma mark - Table (virtualized: only visible rows exist)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (self.viewMode) {
        case LogViewModeExcerpt:
            return (self.filteredExcerpt ?: self.excerptLines).count;
        case LogViewModeResults:
            return self.hitLines.count;
        case LogViewModeMissingMods:
            return self.missingModRows.count;
        default:
            return self.indexing ? 0 : (NSInteger)self.totalLines;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.viewMode == LogViewModeMissingMods) return 70.0;
    return 40.0;
}

- (nullable NSString *)lineTextAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row < 0) return nil;
    switch (self.viewMode) {
        case LogViewModeExcerpt: {
            NSArray<NSString *> *lines = self.filteredExcerpt ?: self.excerptLines;
            return indexPath.row < (NSInteger)lines.count ? lines[indexPath.row] : nil;
        }
        case LogViewModeResults:
            return indexPath.row < (NSInteger)self.hitTexts.count ? self.hitTexts[indexPath.row] : nil;
        case LogViewModeFull:
            return self.lineCache[@((NSUInteger)indexPath.row)];
        case LogViewModeMissingMods:
            return nil;
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.viewMode == LogViewModeMissingMods) {
        MissingModCell *cell = (MissingModCell *)[tableView dequeueReusableCellWithIdentifier:@"MissingModCell" forIndexPath:indexPath];
        if (indexPath.row < (NSInteger)self.missingModRows.count) {
            NSMutableDictionary *row = self.missingModRows[indexPath.row];
            [cell applyTheme:ThemeManager.shared];
            [cell configureWithRow:row];
            __weak typeof(self) weakSelf = self;
            cell.onAction = ^{
                [weakSelf installMissingModRow:row completion:nil];
            };
        }
        return cell;
    }
    CrashLogCell *cell = (CrashLogCell *)[tableView dequeueReusableCellWithIdentifier:@"LogCell" forIndexPath:indexPath];
    [cell applyTheme:ThemeManager.shared];

    if (self.viewMode == LogViewModeExcerpt) {
        NSArray<NSString *> *lines = self.filteredExcerpt ?: self.excerptLines;
        if (indexPath.row < (NSInteger)lines.count) {
            BOOL filtered = (self.filteredExcerpt != nil);
            NSUInteger number = filtered ? 0 : self.excerptStartLine + (NSUInteger)indexPath.row + 1;
            [cell setNumber:number text:lines[indexPath.row] showNumber:!filtered];
        } else {
            [cell setNumber:0 text:@"" showNumber:NO];
        }
    } else if (self.viewMode == LogViewModeResults) {
        if (indexPath.row < (NSInteger)self.hitLines.count) {
            NSUInteger number = [self.hitLines[indexPath.row] unsignedIntegerValue];
            [cell setNumber:number + 1 text:self.hitTexts[indexPath.row] showNumber:YES];
        } else {
            [cell setNumber:0 text:@"" showNumber:NO];
        }
    } else {
        NSString *line = self.lineCache[@((NSUInteger)indexPath.row)];
        if (line) {
            [cell setNumber:(NSUInteger)indexPath.row + 1 text:line showNumber:YES];
        } else {
            [cell setNumber:(NSUInteger)indexPath.row + 1 text:@"…" showNumber:YES];
            [self requestWindowAround:(NSUInteger)indexPath.row];
        }
    }
    return cell;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    NSString *line = [self lineTextAtIndexPath:indexPath];
    if (line.length == 0) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu * _Nullable(NSArray<UIMenuElement *> * _Nonnull suggestedActions) {
        UIAction *copy = [UIAction actionWithTitle:localize(@"Copy", nil)
                                            image:[UIImage systemImageNamed:@"doc.on.doc"]
                                       identifier:nil
                                          handler:^(__kindof UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = line;
        }];
        return [UIMenu menuWithTitle:@"" children:@[copy]];
    }];
}

- (void)tableView:(UITableView *)tableView prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    if (self.viewMode != LogViewModeFull || self.indexing) return;
    NSIndexPath *first = indexPaths.firstObject;
    if (first && !self.lineCache[@((NSUInteger)first.row)]) {
        [self requestWindowAround:(NSUInteger)first.row];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    if (self.viewMode == LogViewModeMissingMods && indexPath.row < (NSInteger)self.missingModRows.count) {
        [self installMissingModRow:self.missingModRows[indexPath.row] completion:nil];
        return;
    }
    if (self.viewMode == LogViewModeResults && indexPath.row < (NSInteger)self.hitLines.count) {
        NSUInteger line = [self.hitLines[indexPath.row] unsignedIntegerValue];
        self.viewMode = LogViewModeFull;
        [self updateNavVisibility];
        [self.logTable reloadData];
        [self jumpToLine:line];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView == self.logTable && self.viewMode == LogViewModeFull) [self updatePositionLabel];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (scrollView == self.logTable && self.viewMode == LogViewModeFull && !decelerate) [self updatePositionLabel];
}

#pragma mark - Nav actions

- (void)actionGoTop {
    if (self.totalLines > 0) [self jumpToLine:0];
}
- (void)actionGoBottom {
    if (self.totalLines > 0) [self jumpToLine:self.totalLines - 1];
}
- (void)actionGoLine {
    if (self.viewMode != LogViewModeFull || self.totalLines == 0) return;
    __weak typeof(self) weakSelf = self;
    [AppSheet showPromptWithTitle:localize(@"crash.screen.go_line", nil)
                          message:[NSString stringWithFormat:localize(@"crash.screen.go_line_msg", nil), (unsigned long)self.totalLines]
                      placeholder:@"1" initialText:@"" onConfirm:^(NSString *text) {
        NSInteger n = [text integerValue];
        if (n >= 1) [weakSelf jumpToLine:(NSUInteger)(n - 1)];
    }];
}

#pragma mark - Search (debounced, background, capped)

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    // Debounce: coalesce fast typing into one background search.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(runDebouncedSearch) object:nil];
    [self performSelector:@selector(runDebouncedSearch) withObject:nil afterDelay:0.3];
}
- (void)runDebouncedSearch {
    [self runSearch:self.logSearchBar.text ?: @""];
}

- (void)runSearch:(NSString *)query {
    if (self.viewMode == LogViewModeMissingMods) return;
    NSString *q = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.searchQuery = q;
    self.searchSeq++;
    if (q.length == 0) {
        // Restore current mode.
        if (self.viewMode == LogViewModeResults) {
            self.viewMode = self.showingFullLog ? LogViewModeFull : LogViewModeExcerpt;
        }
        self.filteredExcerpt = nil;
        self.hitLines = nil;
        self.hitTexts = nil;
        [self updateNavVisibility];
        [self.logTable reloadData];
        if (self.viewMode == LogViewModeFull) [self updatePositionLabel];
        else self.matchLabel.text = [NSString stringWithFormat:localize(@"crash.lines", nil),
                                     (unsigned long)self.excerptLines.count];
        return;
    }
    // Excerpt mode (or full mode before index is ready): filter the ~100 lines inline.
    if (self.viewMode == LogViewModeExcerpt || self.indexing || !self.reader) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (NSString *line in self.excerptLines) {
            if ([line rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [filtered addObject:line];
            }
        }
        if (filtered.count == 0) {
            self.filteredExcerpt = @[localize(@"crash.screen.no_match", nil)];
            self.matchLabel.text = @"0 match";
        } else {
            self.filteredExcerpt = filtered;
            self.matchLabel.text = [NSString stringWithFormat:@"%lu / %lu",
                                    (unsigned long)filtered.count, (unsigned long)self.excerptLines.count];
        }
        [self.logTable reloadData];
        return;
    }
    // Full mode: stream the file on a background queue, cap hits.
    NSUInteger seq = self.searchSeq;
    self.matchLabel.text = localize(@"crash.screen.searching", nil);
    WitchLogReader *reader = self.reader;
    NSString *wantPath = self.currentPath;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        // Whole-file scan, one pass, bounded result set.
        [reader syncEnumerateLinesWithMaxBytes:ULLONG_MAX batchSize:1024
                                       handler:^(NSArray<NSString *> *batch, NSUInteger startLine, BOOL *stop) {
            typeof(self) strong = weakSelf;
            if (!strong || strong.searchSeq != seq) { *stop = YES; return; }
            for (NSUInteger i = 0; i < batch.count; i++) {
                if ([batch[i] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    [nums addObject:@(startLine + i)];
                    [texts addObject:batch[i]];
                    if (nums.count >= kMaxSearchHits) { *stop = YES; break; }
                }
            }
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strong = weakSelf;
            if (!strong || strong.searchSeq != seq || ![strong.currentPath isEqualToString:wantPath]) return;
            if (nums.count == 0) {
                strong.viewMode = LogViewModeResults;
                strong.hitLines = @[];
                strong.hitTexts = @[];
                strong.matchLabel.text = localize(@"crash.screen.no_match", nil);
                [strong updateNavVisibility];
                [strong.logTable reloadData];
                return;
            }
            strong.viewMode = LogViewModeResults;
            strong.hitLines = nums;
            strong.hitTexts = texts;
            strong.matchLabel.text = [NSString stringWithFormat:localize(@"crash.screen.hits", nil),
                                      (unsigned long)nums.count,
                                      nums.count >= kMaxSearchHits ? @"+" : @""];
            [strong updateNavVisibility];
            [strong.logTable reloadData];
            [strong.logTable scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]
                                   atScrollPosition:UITableViewScrollPositionTop animated:NO];
        });
    });
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar { searchBar.text = @""; [self runSearch:@""]; [searchBar resignFirstResponder]; }

#pragma mark - Actions

- (void)actionAIChat {
    if (self.analysis) [CrashLogAnalyzer refreshPathsForResult:self.analysis];
    [self updateFileSegments];
    WitchAIChatViewController *vc = [[WitchAIChatViewController alloc] initWithAnalysis:self.analysis exitCode:self.exitCode];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    // OverFullScreen on iPhone: the chat's backdrop is the themed translucent
    // color, so the crash screen must stay underneath it.
    nav.modalPresentationStyle = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad
        ? UIModalPresentationFormSheet : UIModalPresentationOverFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)actionShare {
    if (self.analysis) [CrashLogAnalyzer refreshPathsForResult:self.analysis];
    [self updateFileSegments];
    NSMutableArray *items = [NSMutableArray array];
    NSMutableArray<NSString *> *tempPaths = [NSMutableArray array];
    void (^addSanitizedFile)(NSString *) = ^(NSString *path) {
        if (path.length == 0 || ![NSFileManager.defaultManager fileExistsAtPath:path]) return;
        NSString *name = path.lastPathComponent ?: @"log.txt";
        NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"witch-share-%@-%@", [NSUUID UUID].UUIDString, name]];
        if (WitchWriteSanitizedLogFile(path, dst)) {
            [items addObject:[NSURL fileURLWithPath:dst]];
            [tempPaths addObject:dst];
        } else {
            [NSFileManager.defaultManager removeItemAtPath:dst error:nil];
        }
    };
    addSanitizedFile(self.analysis.latestLogPath);
    addSanitizedFile(self.analysis.crashReportPath);
    addSanitizedFile(self.analysis.hsErrPath);
    if (items.count == 0) {
        // Fallback: share visible text (bounded).
        NSMutableString *s = [NSMutableString string];
        NSArray *lines = self.filteredExcerpt ?: self.excerptLines;
        for (NSString *l in lines) {
            if (s.length > 200000) break;
            [s appendString:l];
            [s appendString:@"\n"];
        }
        [items addObject:s.length > 0 ? WitchRedactSensitiveLogText(s) : @""];
    }

    UIActivityViewController *activityVC = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    if (tempPaths.count > 0) {
        activityVC.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed, NSArray *returnedItems, NSError *activityError) {
            (void)activityType; (void)completed; (void)returnedItems; (void)activityError;
            for (NSString *path in tempPaths) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        };
    }
    activityVC.popoverPresentationController.sourceView = self.shareButton;
    activityVC.popoverPresentationController.sourceRect = self.shareButton.bounds;
    [self presentViewController:activityVC animated:YES completion:nil];
}

- (void)actionSendToDiscord {
    if (!self.analysis) return;
    [CrashLogAnalyzer refreshPathsForResult:self.analysis];
    [self updateFileSegments];
    __weak typeof(self) weakSelf = self;
    [AppSheet showPromptWithTitle:localize(@"crash.screen.send_title", nil) message:localize(@"crash.screen.send_msg", nil) placeholder:localize(@"crash.screen.send_note_placeholder", nil) initialText:@"" onConfirm:^(NSString *noteText) {
        NSString *note = noteText ?: @"";
        UIAlertController *progress = [UIAlertController alertControllerWithTitle:localize(@"crash.screen.sending", nil)
                                                                          message:@"0%"
                                                                   preferredStyle:UIAlertControllerStyleAlert];
        [weakSelf presentViewController:progress animated:YES completion:nil];
        WitchLogUploadJob *job = [WitchLogReporter sendReportWithAnalysis:weakSelf.analysis
                                                                 exitCode:weakSelf.exitCode
                                                                     note:note
                                                                 progress:^(double f) {
            dispatch_async(dispatch_get_main_queue(), ^{
                progress.message = [NSString stringWithFormat:@"%d%%", (int)(f * 100)];
            });
        } completion:^(BOOL success, NSString *logId, NSError *error){
            dispatch_async(dispatch_get_main_queue(), ^{
                [progress dismissViewControllerAnimated:YES completion:^{
                    if (success) {
                        [ErrorPresenter showSuccess:localize(@"crash.screen.send_ok", nil)
                                           message:[NSString stringWithFormat:localize(@"crash.screen.send_ok_msg", nil), logId ?: @""]];
                    } else {
                        [ErrorPresenter showNetworkError:error message:@"Send failed."];
                    }
                }];
            });
        }];
        (void)job;
    }];
}

- (void)actionClose {
    crashScreenCloseLauncher();
}

@end

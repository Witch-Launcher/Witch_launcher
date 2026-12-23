#import "WitchLegalViewController.h"
#import "WitchLegalService.h"
#import "WitchChangelogService.h"
#import "ThemeManager.h"
#import "LauncherLogoManager.h"
#import "MarkdownRenderer.h"
#import "HapticManager.h"
#import "utils.h"
#import <WebKit/WebKit.h>

typedef NS_ENUM(NSInteger, WitchDocumentTab) {
    WitchDocumentTabPrivacy = 0,
    WitchDocumentTabTerms = 1,
    WitchDocumentTabChangelog = 2,
};

@interface WitchLegalViewController () <WKNavigationDelegate, UITextViewDelegate>
@property (nonatomic) UIView *contentView;
@property (nonatomic) UIImageView *logoView;
@property (nonatomic) UILabel *titleLabel;
@property (nonatomic) UILabel *subtitleLabel;
@property (nonatomic) UIButton *closeButton;
@property (nonatomic) UISegmentedControl *segmentedControl;
@property (nonatomic) UILabel *offlineLabel;
@property (nonatomic) WKWebView *webView;
@property (nonatomic) UIView *loadingOverlay;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UILabel *loadingLabel;

@property (nonatomic) UIView *footerCard;
@property (nonatomic) UIView *checkboxView;
@property (nonatomic) UIButton *checkboxButton;
@property (nonatomic) UITextView *agreementView;
@property (nonatomic) UIButton *acceptButton;
@property (nonatomic) NSLayoutConstraint *webViewToFooterConstraint;
@property (nonatomic) NSLayoutConstraint *webViewToBottomConstraint;

@property (nonatomic) BOOL accepted;
@property (nonatomic) BOOL checkboxOn;
@property (nonatomic) BOOL documentsLoaded;
@property (nonatomic) BOOL changelogLoaded;
@property (nonatomic) BOOL changelogViewed;
@property (nonatomic, copy) NSString *changelogMarkdown;
@end

@implementation WitchLegalViewController

+ (BOOL)hasAccepted {
    return WitchLegalService.shared.accepted;
}

+ (BOOL)shouldPresent {
    if (!WitchLegalService.shared.accepted) return YES;
    return [WitchChangelogService shouldShowForCurrentVersion];
}

+ (void)presentIfNeededFromViewController:(UIViewController *)presenter {
    if (![self shouldPresent]) return;
    WitchLegalViewController *vc = [[WitchLegalViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    vc.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    vc.startOnChangelog = WitchLegalService.shared.accepted;
    UIViewController *top = presenter;
    while (top.presentedViewController) {
        top = top.presentedViewController;
    }
    [top presentViewController:vc animated:YES completion:nil];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _accepted = WitchLegalService.shared.accepted;
        self.title = localize(@"legal.title", nil);
        self.modalInPresentation = !_accepted;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ThemeManager.shared.contentBackgroundColor;
    [self buildViews];
    [self applyTheme];
    [self loadDocuments];
    [self loadChangelog];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(themeDidChange)
                                                 name:ThemeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(logoDidChange)
                                                 name:LauncherLogoDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.accepted && self.changelogViewed) {
        [WitchChangelogService markShownForCurrentVersion];
    }
}

- (void)themeDidChange {
    [self applyTheme];
    [self renderSelectedDocument];
}

- (void)logoDidChange {
    self.logoView.image = [LauncherLogoManager currentLogoImage];
}

#pragma mark - Layout

- (void)buildViews {
    self.contentView = [[UIView alloc] init];
    self.contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.contentView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.contentView.topAnchor constraintEqualToAnchor:safe.topAnchor constant:10],
        [self.contentView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
        [self.contentView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.contentView.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:20],
        [self.contentView.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-20],
        [self.contentView.widthAnchor constraintLessThanOrEqualToConstant:820],
    ]];
    NSLayoutConstraint *width = [self.contentView.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-40];
    width.priority = UILayoutPriorityDefaultHigh;
    width.active = YES;

    self.logoView = [[UIImageView alloc] initWithImage:[LauncherLogoManager currentLogoImage]];
    self.logoView.translatesAutoresizingMaskIntoConstraints = NO;
    self.logoView.contentMode = UIViewContentModeScaleAspectFit;
    self.logoView.layer.cornerRadius = 10;
    self.logoView.layer.masksToBounds = YES;
    [self.contentView addSubview:self.logoView];

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    [self.contentView addSubview:self.titleLabel];

    self.subtitleLabel = [[UILabel alloc] init];
    self.subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.subtitleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    self.subtitleLabel.numberOfLines = 2;
    [self.contentView addSubview:self.subtitleLabel];

    self.segmentedControl = [[UISegmentedControl alloc] initWithItems:@[
        localize(@"legal.tab.privacy_short", nil),
        localize(@"legal.tab.terms_short", nil),
        localize(@"changelog.title", nil),
    ]];
    self.segmentedControl.translatesAutoresizingMaskIntoConstraints = NO;
    self.segmentedControl.selectedSegmentIndex = self.startOnChangelog ? WitchDocumentTabChangelog : WitchDocumentTabPrivacy;
    [self.segmentedControl addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:self.segmentedControl];

    self.offlineLabel = [[UILabel alloc] init];
    self.offlineLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.offlineLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
    self.offlineLabel.numberOfLines = 0;
    self.offlineLabel.hidden = YES;
    [self.contentView addSubview:self.offlineLabel];

    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    self.webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    self.webView.translatesAutoresizingMaskIntoConstraints = NO;
    self.webView.navigationDelegate = self;
    self.webView.backgroundColor = UIColor.clearColor;
    self.webView.opaque = NO;
    self.webView.scrollView.backgroundColor = UIColor.clearColor;
    [self.contentView addSubview:self.webView];

    self.loadingOverlay = [[UIView alloc] init];
    self.loadingOverlay.translatesAutoresizingMaskIntoConstraints = NO;
    self.loadingOverlay.backgroundColor = UIColor.clearColor;
    [self.contentView addSubview:self.loadingOverlay];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.spinner startAnimating];
    [self.loadingOverlay addSubview:self.spinner];

    self.loadingLabel = [[UILabel alloc] init];
    self.loadingLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.loadingLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.loadingLabel.textAlignment = NSTextAlignmentCenter;
    self.loadingLabel.numberOfLines = 0;
    [self.loadingOverlay addSubview:self.loadingLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.logoView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
        [self.logoView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.logoView.widthAnchor constraintEqualToConstant:42],
        [self.logoView.heightAnchor constraintEqualToConstant:42],

        [self.titleLabel.topAnchor constraintEqualToAnchor:self.logoView.topAnchor constant:1],
        [self.titleLabel.leadingAnchor constraintEqualToAnchor:self.logoView.trailingAnchor constant:12],
        [self.titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor],

        [self.subtitleLabel.topAnchor constraintEqualToAnchor:self.titleLabel.bottomAnchor constant:2],
        [self.subtitleLabel.leadingAnchor constraintEqualToAnchor:self.titleLabel.leadingAnchor],
        [self.subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor],

        [self.segmentedControl.topAnchor constraintEqualToAnchor:self.logoView.bottomAnchor constant:16],
        [self.segmentedControl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.segmentedControl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [self.segmentedControl.heightAnchor constraintEqualToConstant:34],

        [self.offlineLabel.topAnchor constraintEqualToAnchor:self.segmentedControl.bottomAnchor constant:6],
        [self.offlineLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2],
        [self.offlineLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor],

        [self.webView.topAnchor constraintEqualToAnchor:self.offlineLabel.bottomAnchor constant:8],
        [self.webView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.webView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],

        [self.loadingOverlay.topAnchor constraintEqualToAnchor:self.webView.topAnchor],
        [self.loadingOverlay.leadingAnchor constraintEqualToAnchor:self.webView.leadingAnchor],
        [self.loadingOverlay.trailingAnchor constraintEqualToAnchor:self.webView.trailingAnchor],
        [self.loadingOverlay.bottomAnchor constraintEqualToAnchor:self.webView.bottomAnchor],

        [self.spinner.centerXAnchor constraintEqualToAnchor:self.loadingOverlay.centerXAnchor],
        [self.spinner.centerYAnchor constraintEqualToAnchor:self.loadingOverlay.centerYAnchor constant:-12],

        [self.loadingLabel.topAnchor constraintEqualToAnchor:self.spinner.bottomAnchor constant:10],
        [self.loadingLabel.leadingAnchor constraintEqualToAnchor:self.loadingOverlay.leadingAnchor constant:20],
        [self.loadingLabel.trailingAnchor constraintEqualToAnchor:self.loadingOverlay.trailingAnchor constant:-20],
    ]];

    self.webViewToBottomConstraint = [self.webView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor];
    if (self.accepted) {
        self.webViewToBottomConstraint.active = YES;
        if (!self.navigationController) {
            [self addCloseButton];
        }
    } else {
        [self buildFooter];
        self.webViewToFooterConstraint = [self.webView.bottomAnchor constraintEqualToAnchor:self.footerCard.topAnchor constant:-12];
        self.webViewToFooterConstraint.active = YES;
    }

    [self updateHeader];
    [self updateCheckboxAppearance];
    [self renderSelectedDocument];
}

- (void)buildFooter {
    self.footerCard = [[UIView alloc] init];
    self.footerCard.translatesAutoresizingMaskIntoConstraints = NO;
    self.footerCard.layer.cornerRadius = 18;
    self.footerCard.layer.borderWidth = 1;
    self.footerCard.clipsToBounds = YES;
    [self.contentView addSubview:self.footerCard];

    [NSLayoutConstraint activateConstraints:@[
        [self.footerCard.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [self.footerCard.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [self.footerCard.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
    ]];

    self.checkboxView = [[UIView alloc] init];
    self.checkboxView.translatesAutoresizingMaskIntoConstraints = NO;
    self.checkboxView.layer.cornerRadius = 8;
    self.checkboxView.layer.borderWidth = 1.5;
    self.checkboxView.userInteractionEnabled = NO;
    [self.footerCard addSubview:self.checkboxView];

    UIImageView *check = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"
                                                                   withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIFontWeightBold]]];
    check.translatesAutoresizingMaskIntoConstraints = NO;
    check.tag = 41;
    check.contentMode = UIViewContentModeScaleAspectFit;
    [self.checkboxView addSubview:check];
    [NSLayoutConstraint activateConstraints:@[
        [check.centerXAnchor constraintEqualToAnchor:self.checkboxView.centerXAnchor],
        [check.centerYAnchor constraintEqualToAnchor:self.checkboxView.centerYAnchor],
        [check.widthAnchor constraintEqualToConstant:16],
        [check.heightAnchor constraintEqualToConstant:16],
    ]];

    self.checkboxButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.checkboxButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.checkboxButton.accessibilityLabel = localize(@"legal.agree", nil);
    [self.checkboxButton addTarget:self action:@selector(toggleCheckbox) forControlEvents:UIControlEventTouchUpInside];
    [self.footerCard addSubview:self.checkboxButton];

    self.agreementView = [[UITextView alloc] init];
    self.agreementView.translatesAutoresizingMaskIntoConstraints = NO;
    self.agreementView.editable = NO;
    self.agreementView.selectable = YES;
    self.agreementView.scrollEnabled = NO;
    self.agreementView.backgroundColor = UIColor.clearColor;
    self.agreementView.textContainerInset = UIEdgeInsetsZero;
    self.agreementView.textContainer.lineFragmentPadding = 0;
    self.agreementView.delegate = self;
    [self.footerCard addSubview:self.agreementView];

    self.acceptButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.acceptButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.acceptButton.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    self.acceptButton.layer.cornerRadius = 14;
    [self.acceptButton setTitle:localize(@"legal.accept", nil) forState:UIControlStateNormal];
    [self.acceptButton addTarget:self action:@selector(acceptTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.footerCard addSubview:self.acceptButton];

    [NSLayoutConstraint activateConstraints:@[
        [self.checkboxView.topAnchor constraintEqualToAnchor:self.footerCard.topAnchor constant:14],
        [self.checkboxView.leadingAnchor constraintEqualToAnchor:self.footerCard.leadingAnchor constant:16],
        [self.checkboxView.widthAnchor constraintEqualToConstant:26],
        [self.checkboxView.heightAnchor constraintEqualToConstant:26],

        [self.checkboxButton.centerXAnchor constraintEqualToAnchor:self.checkboxView.centerXAnchor],
        [self.checkboxButton.centerYAnchor constraintEqualToAnchor:self.checkboxView.centerYAnchor],
        [self.checkboxButton.widthAnchor constraintEqualToConstant:44],
        [self.checkboxButton.heightAnchor constraintEqualToConstant:44],

        [self.agreementView.topAnchor constraintEqualToAnchor:self.footerCard.topAnchor constant:12],
        [self.agreementView.leadingAnchor constraintEqualToAnchor:self.checkboxView.trailingAnchor constant:8],
        [self.agreementView.trailingAnchor constraintEqualToAnchor:self.footerCard.trailingAnchor constant:-16],
        [self.agreementView.bottomAnchor constraintEqualToAnchor:self.acceptButton.topAnchor constant:-10],

        [self.acceptButton.leadingAnchor constraintEqualToAnchor:self.footerCard.leadingAnchor constant:14],
        [self.acceptButton.trailingAnchor constraintEqualToAnchor:self.footerCard.trailingAnchor constant:-14],
        [self.acceptButton.bottomAnchor constraintEqualToAnchor:self.footerCard.bottomAnchor constant:-14],
        [self.acceptButton.heightAnchor constraintEqualToConstant:50],
    ]];

    [self updateCheckboxAppearance];
}

- (void)addCloseButton {
    if (self.closeButton) return;
    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.closeButton setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIFontWeightBold]] forState:UIControlStateNormal];
    self.closeButton.layer.cornerRadius = 17;
    self.closeButton.layer.borderWidth = 1;
    self.closeButton.layer.shadowOpacity = 0.22;
    self.closeButton.layer.shadowRadius = 9;
    self.closeButton.layer.shadowOffset = CGSizeMake(0, 4);
    [self.closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:self.closeButton];
    [NSLayoutConstraint activateConstraints:@[
        [self.closeButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [self.closeButton.centerYAnchor constraintEqualToAnchor:self.logoView.centerYAnchor],
        [self.closeButton.widthAnchor constraintEqualToConstant:34],
        [self.closeButton.heightAnchor constraintEqualToConstant:34],
        [self.titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.closeButton.leadingAnchor constant:-8],
        [self.subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.closeButton.leadingAnchor constant:-8],
    ]];
    [self styleCloseButton];
}

- (void)styleCloseButton {
    if (!self.closeButton) return;
    ThemeManager *theme = ThemeManager.shared;
    self.closeButton.backgroundColor = [theme.accentColor colorWithAlphaComponent:0.14];
    self.closeButton.layer.borderColor = [theme.accentColor colorWithAlphaComponent:0.38].CGColor;
    self.closeButton.tintColor = theme.accentColor;
    self.closeButton.layer.shadowColor = (theme.isDarkMode ? UIColor.blackColor : theme.primaryTextColor).CGColor;
}

- (void)closeTapped {
    [HapticManager.shared play:HapticTypeLight];
    if (self.onClose) {
        self.onClose();
        return;
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Theme

- (void)applyTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.contentBackgroundColor;
    self.titleLabel.textColor = theme.primaryTextColor;
    self.subtitleLabel.textColor = theme.secondaryTextColor;
    self.offlineLabel.textColor = theme.warningColor;

    [theme styleSegmentedControl:self.segmentedControl];

    self.footerCard.backgroundColor = theme.cardBackgroundColor;
    self.footerCard.layer.borderColor = [theme.accentColor colorWithAlphaComponent:0.30].CGColor;
    self.checkboxView.layer.borderColor = [theme.accentColor colorWithAlphaComponent:0.55].CGColor;
    self.acceptButton.backgroundColor = theme.accentColor;
    [self.acceptButton setTitleColor:theme.buttonTextColor forState:UIControlStateNormal];
    [self.acceptButton setTitleColor:[theme.buttonTextColor colorWithAlphaComponent:0.55] forState:UIControlStateDisabled];
    self.spinner.color = theme.secondaryTextColor;
    self.loadingLabel.textColor = theme.secondaryTextColor;
    self.webView.scrollView.indicatorStyle = theme.isDarkMode ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;

    [self styleCloseButton];
    [self updateAgreementText];
    [self updateCheckboxAppearance];
    [self updateAcceptState];
}

- (void)updateHeader {
    self.titleLabel.text = localize(self.accepted ? @"legal.title_extended" : @"legal.title", nil);
    self.subtitleLabel.text = localize(self.accepted ? @"legal.subtitle_review_updates" : @"legal.subtitle", nil);
}

- (void)updateAgreementText {
    ThemeManager *theme = ThemeManager.shared;
    NSString *agreement = localize(@"legal.agree", nil);
    NSString *privacyTitle = localize(@"legal.tab.privacy", nil);
    NSString *termsTitle = localize(@"legal.tab.terms", nil);

    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:agreement attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: theme.secondaryTextColor,
    }];

    NSRange privacyRange = [agreement rangeOfString:privacyTitle];
    if (privacyRange.location != NSNotFound) {
        [attr addAttributes:@{
            NSLinkAttributeName: [NSURL URLWithString:WitchLegalService.privacyWebURLString],
            NSForegroundColorAttributeName: theme.accentColor,
            NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
        } range:privacyRange];
    }
    NSRange termsRange = [agreement rangeOfString:termsTitle];
    if (termsRange.location != NSNotFound) {
        [attr addAttributes:@{
            NSLinkAttributeName: [NSURL URLWithString:WitchLegalService.termsWebURLString],
            NSForegroundColorAttributeName: theme.accentColor,
            NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
        } range:termsRange];
    }

    self.agreementView.attributedText = attr;
    self.agreementView.linkTextAttributes = @{
        NSForegroundColorAttributeName: theme.accentColor,
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
    };
}

- (void)updateCheckboxAppearance {
    ThemeManager *theme = ThemeManager.shared;
    UIImageView *check = [self.checkboxView viewWithTag:41];
    check.tintColor = theme.buttonTextColor;
    check.hidden = !self.checkboxOn;
    self.checkboxView.backgroundColor = self.checkboxOn
        ? theme.accentColor
        : [theme.primaryTextColor colorWithAlphaComponent:0.03];
    self.checkboxView.layer.borderColor = (self.checkboxOn
        ? theme.accentColor
        : [theme.accentColor colorWithAlphaComponent:0.55]).CGColor;
    self.checkboxButton.accessibilityValue = self.checkboxOn ? localize(@"legal.checked", nil) : localize(@"legal.unchecked", nil);
}

- (void)updateAcceptState {
    self.acceptButton.enabled = self.checkboxOn;
    self.acceptButton.alpha = self.checkboxOn ? 1.0 : 0.4;
}

#pragma mark - Loading state

- (void)showLoading:(NSString *)message {
    self.loadingLabel.text = message;
    self.loadingOverlay.hidden = NO;
    [self.spinner startAnimating];
}

- (void)hideLoading {
    self.loadingOverlay.hidden = YES;
    [self.spinner stopAnimating];
}

#pragma mark - Documents

- (void)loadDocuments {
    __weak typeof(self) weakSelf = self;
    [[WitchLegalService shared] loadDocumentsWithCompletion:^{
        WitchLegalViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.documentsLoaded = YES;
        [strongSelf renderSelectedDocument];
    }];
}

- (void)loadChangelog {
    __weak typeof(self) weakSelf = self;
    [[WitchChangelogService shared] loadForCurrentVersionWithCompletion:^(NSString *markdown) {
        WitchLegalViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.changelogLoaded = YES;
        strongSelf.changelogMarkdown = markdown ?: @"";
        if (strongSelf.segmentedControl.selectedSegmentIndex == WitchDocumentTabChangelog) {
            [strongSelf renderChangelogAnimated:NO];
        }
    }];
}

- (void)renderSelectedDocument {
    NSInteger tab = self.segmentedControl.selectedSegmentIndex;
    if (tab == WitchDocumentTabChangelog) {
        [self renderChangelogAnimated:NO];
        return;
    }

    if (!self.documentsLoaded) {
        [self showLoading:localize(@"legal.loading", nil)];
        return;
    }

    WitchLegalDocumentKind kind = tab == WitchDocumentTabTerms
        ? WitchLegalDocumentTerms
        : WitchLegalDocumentPrivacy;
    NSString *markdown = [[WitchLegalService shared] markdownForDocument:kind];
    BOOL offline = [[WitchLegalService shared] isOfflineCopyForDocument:kind];
    self.offlineLabel.text = offline ? localize(@"legal.offline_notice", nil) : nil;
    self.offlineLabel.hidden = !offline;
    [self hideLoading];

    ThemeManager *theme = ThemeManager.shared;
    if (markdown.length == 0) {
        [self.webView loadHTMLString:[self placeholderHTMLWithTitle:localize(@"legal.title", nil)
                                                            message:localize(@"legal.load_failed", nil)]
                             baseURL:nil];
        return;
    }

    NSString *html = [MarkdownRenderer htmlFromMarkdown:markdown
                                              textColor:theme.primaryTextColor
                                        secondaryColor:theme.secondaryTextColor
                                           accentColor:theme.accentColor
                                           codeBgColor:theme.isDarkMode
                                               ? [UIColor colorWithRed:0.12 green:0.12 blue:0.15 alpha:1.0]
                                               : [UIColor colorWithRed:0.93 green:0.93 blue:0.95 alpha:1.0]
                                                 isDark:theme.isDarkMode];
    [self.webView loadHTMLString:html baseURL:[NSURL URLWithString:@"https://witch-launcher-web.pages.dev/docs/"]];
}

- (void)renderChangelogAnimated:(BOOL)animated {
    self.offlineLabel.text = nil;
    self.offlineLabel.hidden = YES;

    if (!self.changelogLoaded) {
        [self showLoading:self.documentsLoaded ? localize(@"changelog.loading", nil) : localize(@"legal.loading", nil)];
        return;
    }

    [self hideLoading];
    self.changelogViewed = YES;

    ThemeManager *theme = ThemeManager.shared;
    NSString *html;
    if (self.changelogMarkdown.length == 0) {
        html = [self placeholderHTMLWithTitle:localize(@"changelog.title", nil)
                                      message:localize(@"changelog.load_failed", nil)];
    } else {
        html = [MarkdownRenderer htmlFromMarkdown:self.changelogMarkdown
                                        textColor:theme.primaryTextColor
                                  secondaryColor:theme.secondaryTextColor
                                     accentColor:theme.accentColor
                                     codeBgColor:theme.isDarkMode
                                         ? [UIColor colorWithRed:0.12 green:0.12 blue:0.15 alpha:1.0]
                                         : [UIColor colorWithRed:0.93 green:0.93 blue:0.95 alpha:1.0]
                                           isDark:theme.isDarkMode];
    }

    NSURL *baseURL = [NSURL URLWithString:WitchChangelogService.newsURLString];
    if (animated) {
        [UIView transitionWithView:self.webView
                          duration:0.25
                           options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{
            [self.webView loadHTMLString:html baseURL:baseURL];
        } completion:nil];
    } else {
        [self.webView loadHTMLString:html baseURL:baseURL];
    }
}

- (NSString *)placeholderHTMLWithTitle:(NSString *)title message:(NSString *)message {
    ThemeManager *theme = ThemeManager.shared;
    return [NSString stringWithFormat:
        @"<html><head><meta name='viewport' content='width=device-width, initial-scale=1.0'>"
        "<style>body{font-family:-apple-system,sans-serif;padding:24px 8px;background:transparent;color:%@}"
        "h2{color:%@;font-size:17px;margin:0 0 8px 0}p{color:%@;font-size:14px;line-height:1.5}</style></head>"
        "<body><h2>%@</h2><p>%@</p></body></html>",
        [self hexStringFromColor:theme.primaryTextColor],
        [self hexStringFromColor:theme.accentColor],
        [self hexStringFromColor:theme.secondaryTextColor],
        title,
        message];
}

- (NSString *)hexStringFromColor:(UIColor *)color {
    CGFloat r, g, b, a;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) return @"#FFFFFF";
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)(r * 255), (int)(g * 255), (int)(b * 255)];
}

- (void)segmentChanged {
    [HapticManager.shared play:HapticTypeSelection];
    [self renderSelectedDocument];
}

#pragma mark - Acceptance

- (void)toggleCheckbox {
    self.checkboxOn = !self.checkboxOn;
    [HapticManager.shared play:HapticTypeSelection];
    [self updateCheckboxAppearance];
    [self updateAcceptState];
}

- (void)acceptTapped {
    if (!self.checkboxOn || self.accepted) return;
    [HapticManager.shared play:HapticTypeMedium];
    [[WitchLegalService shared] markAccepted];
    self.accepted = YES;
    self.modalInPresentation = NO;
    [self updateHeader];
    [self addCloseButton];
    [self collapseFooter];
    self.segmentedControl.selectedSegmentIndex = WitchDocumentTabChangelog;
    [self renderChangelogAnimated:YES];
}

- (void)collapseFooter {
    if (!self.footerCard || self.footerCard.hidden) return;
    self.footerCard.userInteractionEnabled = NO;
    self.webViewToFooterConstraint.active = NO;
    self.webViewToBottomConstraint.active = YES;
    [UIView animateWithDuration:0.25
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        self.footerCard.alpha = 0.0;
        [self.contentView layoutIfNeeded];
    } completion:^(BOOL finished) {
        self.footerCard.hidden = YES;
    }];
}

#pragma mark - UITextViewDelegate

- (BOOL)textView:(UITextView *)textView
    shouldInteractWithURL:(NSURL *)URL
                  inRange:(NSRange)characterRange
              interaction:(UITextItemInteraction)interaction {
    [UIApplication.sharedApplication openURL:URL options:@{} completionHandler:nil];
    return NO;
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    if (navigationAction.navigationType == WKNavigationTypeLinkActivated) {
        NSURL *url = navigationAction.request.URL;
        if (url.scheme.length > 0) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}

@end

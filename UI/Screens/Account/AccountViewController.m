#import "AccountViewController.h"
#import "AmethystGlassControl.h"
#import "ThemeManager.h"
#import "authenticator/BaseAuthenticator.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "utils.h"
#import "HapticManager.h"
#import "DownloadProgressOverlay.h"
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#import "AFNetworking.h"
#import "AmethystBlurView.h"
#import "AppSheet.h"
#import "ErrorPresenter.h"
#import "Skin3DView.h"
#import "SkinTextureManager.h"

extern NSString *ELY_OAUTH_REDIRECT_URI;

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Account kind helpers

static BOOL AccountIsEly(NSDictionary *account) {
    return [account[@"accountType"] isEqualToString:@"elyby"];
}

static BOOL AccountIsDemo(NSDictionary *account) {
    return [account[@"xboxGamertag"] length] > 0 && [account[@"profileId"] isEqualToString:@"00000000-0000-0000-0000-000000000000"];
}

static BOOL AccountIsPremium(NSDictionary *account) {
    if (AccountIsEly(account)) return NO;
    NSString *profileId = account[@"profileId"];
    if (![profileId isKindOfClass:NSString.class] || profileId.length == 0) return NO;
    if ([profileId isEqualToString:@"00000000-0000-0000-0000-000000000000"]) {
        return [account[@"xboxGamertag"] length] > 0;
    }
    return YES;
}

static BOOL AccountIsLocal(NSDictionary *account) {
    return !AccountIsEly(account) && !AccountIsPremium(account);
}

static BOOL AccountHasUUID(NSDictionary *account) {
    NSString *uuid = account[@"profileId"];
    if (![uuid isKindOfClass:NSString.class] || uuid.length == 0) return NO;
    return ![uuid isEqualToString:@"00000000-0000-0000-0000-000000000000"];
}

static NSString *AccountKindText(NSDictionary *account) {
    if (AccountIsEly(account)) return localize(@"account.type.ely", nil);
    if (AccountIsDemo(account)) return localize(@"account.type.demo", nil);
    if (AccountIsPremium(account)) return localize(@"account.type.premium", nil);
    return localize(@"account.type.local", nil);
}

static UIColor *AccountKindColor(NSDictionary *account) {
    if (AccountIsEly(account)) return [UIColor colorWithRed:0.55 green:0.35 blue:0.86 alpha:1];
    if (AccountIsDemo(account)) return [UIColor colorWithRed:0.95 green:0.60 blue:0.20 alpha:1];
    if (AccountIsPremium(account)) return [UIColor colorWithRed:0.20 green:0.60 blue:0.86 alpha:1];
    return [UIColor colorWithRed:0.647 green:0.631 blue:0.690 alpha:1];
}

static BOOL AccountFileNameIsValid(NSString *name) {
    if (name.length == 0 || name.length > 64) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    NSCharacterSet *forbidden = [NSCharacterSet characterSetWithCharactersInString:@"/\\:"];
    if ([name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    return [name rangeOfCharacterFromSet:forbidden].location == NSNotFound;
}

static NSString *AccountShortID(NSDictionary *account) {
    NSString *uuid = account[@"profileId"];
    if (![uuid isKindOfClass:[NSString class]] || uuid.length < 5) return @"";
    NSString *clean = [uuid stringByReplacingOccurrencesOfString:@"-" withString:@""];
    if (clean.length <= 8) return clean;
    return [[clean substringToIndex:4] stringByAppendingFormat:@"…%@", [clean substringFromIndex:clean.length - 4]];
}

#pragma mark - Color helpers

static void AccountGetRGBA(UIColor *color, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
    if ([color getRed:r green:g blue:b alpha:a]) return;
    CGFloat white = 0;
    if ([color getWhite:&white alpha:a]) {
        *r = white;
        *g = white;
        *b = white;
        return;
    }
    *r = 0;
    *g = 0;
    *b = 0;
    *a = 1;
}

static UIColor *AccountBlendColor(UIColor *foreground, UIColor *background, CGFloat alpha) {
    CGFloat fr, fg, fb, fa, br, bg, bb, ba;
    AccountGetRGBA(foreground, &fr, &fg, &fb, &fa);
    AccountGetRGBA(background, &br, &bg, &bb, &ba);
    CGFloat outA = alpha + ba * (1.0 - alpha);
    if (outA <= 0.0001) return UIColor.clearColor;
    CGFloat outR = (fr * alpha + br * ba * (1.0 - alpha)) / outA;
    CGFloat outG = (fg * alpha + bg * ba * (1.0 - alpha)) / outA;
    CGFloat outB = (fb * alpha + bb * ba * (1.0 - alpha)) / outA;
    return [UIColor colorWithRed:outR green:outG blue:outB alpha:outA];
}

static UIColor *AccountAccentInk(UIColor *accent) {
    UIColor *base = ThemeManager.shared.isDarkMode ? UIColor.blackColor : UIColor.whiteColor;
    return AccountBlendColor(base, accent, ThemeManager.shared.isDarkMode ? 0.18 : 0.20);
}

static UIColor *AccountAccentSoft(UIColor *accent) {
    return AccountBlendColor(accent, ThemeManager.shared.cardBackgroundColor, 0.10);
}

static UIColor *AccountAccentRow(UIColor *accent) {
    return AccountBlendColor(accent, ThemeManager.shared.cardBackgroundColor, 0.055);
}

static UIColor *AccountDangerSoft(UIColor *error) {
    return AccountBlendColor(error, ThemeManager.shared.cardBackgroundColor, 0.10);
}

static UIColor *AccountFaintColor(void) {
    return AccountBlendColor(ThemeManager.shared.secondaryTextColor, ThemeManager.shared.cardBackgroundColor, 0.65);
}

#pragma mark - Action row

@interface AccountActionRow : UIControl
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UIView *iconWrap;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIImageView *chevronView;
@property (nonatomic, strong) UIView *separatorView;
@property (nonatomic, strong) UIColor *iconColor;
@property (nonatomic, assign) BOOL destructive;
- (instancetype)initWithIcon:(NSString *)icon title:(NSString *)title subtitle:(NSString *)subtitle;
- (void)refreshTheme;
@end

@implementation AccountActionRow

- (instancetype)initWithIcon:(NSString *)icon title:(NSString *)title subtitle:(NSString *)subtitle {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = subtitle.length > 0 ? [NSString stringWithFormat:@"%@, %@", title, subtitle] : title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    _iconColor = ThemeManager.shared.accentColor;

    _iconWrap = [[UIView alloc] init];
    _iconWrap.translatesAutoresizingMaskIntoConstraints = NO;
    _iconWrap.layer.cornerRadius = 10;
    _iconWrap.userInteractionEnabled = NO;
    [self addSubview:_iconWrap];

    _iconView = [[UIImageView alloc] init];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.image = [UIImage systemImageNamed:icon];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [_iconWrap addSubview:_iconView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.text = title;
    _titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    _titleLabel.numberOfLines = 1;
    _titleLabel.userInteractionEnabled = NO;
    [self addSubview:_titleLabel];

    _subtitleLabel = [[UILabel alloc] init];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.text = subtitle;
    _subtitleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _subtitleLabel.numberOfLines = 1;
    _subtitleLabel.userInteractionEnabled = NO;
    [self addSubview:_subtitleLabel];

    _chevronView = [[UIImageView alloc] init];
    _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
    _chevronView.image = [UIImage systemImageNamed:@"chevron.right"];
    _chevronView.contentMode = UIViewContentModeScaleAspectFit;
    _chevronView.userInteractionEnabled = NO;
    [self addSubview:_chevronView];

    _separatorView = [[UIView alloc] init];
    _separatorView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_separatorView];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:62],

        [_iconWrap.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [_iconWrap.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_iconWrap.widthAnchor constraintEqualToConstant:36],
        [_iconWrap.heightAnchor constraintEqualToConstant:36],

        [_iconView.centerXAnchor constraintEqualToAnchor:_iconWrap.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:_iconWrap.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:18],
        [_iconView.heightAnchor constraintEqualToConstant:18],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:_iconWrap.trailingAnchor constant:12],
        [_titleLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_chevronView.leadingAnchor constant:-8],

        [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_subtitleLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
        [_subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_chevronView.leadingAnchor constant:-8],
        [_subtitleLabel.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor constant:-11],

        [_chevronView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [_chevronView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_chevronView.widthAnchor constraintEqualToConstant:13],
        [_chevronView.heightAnchor constraintEqualToConstant:13],

        [_separatorView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:64],
        [_separatorView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [_separatorView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_separatorView.heightAnchor constraintEqualToConstant:0.5],
    ]];

    [self refreshTheme];
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted
        ? [ThemeManager.shared.primaryTextColor colorWithAlphaComponent:0.05]
        : UIColor.clearColor;
}

- (void)setDestructive:(BOOL)destructive {
    _destructive = destructive;
    [self refreshTheme];
}

- (void)setIconColor:(UIColor *)iconColor {
    _iconColor = iconColor;
    [self refreshTheme];
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    UIColor *iconColor = self.destructive ? theme.errorColor : self.iconColor;
    _titleLabel.textColor = self.destructive ? theme.errorColor : theme.primaryTextColor;
    _subtitleLabel.textColor = theme.secondaryTextColor;
    _iconView.tintColor = iconColor;
    _iconWrap.backgroundColor = [iconColor colorWithAlphaComponent:0.14];
    _chevronView.tintColor = theme.secondaryTextColor;
    _separatorView.backgroundColor = theme.separatorColor;
}

- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

@end

#pragma mark - Filter tab

@interface AccountFilterTab : UIControl
@property (nonatomic, copy) NSString *filterKey;
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, assign) NSUInteger count;
@property (nonatomic, assign, getter=isActive) BOOL active;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *countLabel;
- (instancetype)initWithKey:(NSString *)key title:(NSString *)title;
- (void)refreshTheme;
@end

@implementation AccountFilterTab

- (instancetype)initWithKey:(NSString *)key title:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _filterKey = [key copy];
    _titleText = [title copy];
    _count = 0;
    self.layer.cornerRadius = 8;
    self.clipsToBounds = YES;

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.text = title;
    _titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    _titleLabel.numberOfLines = 1;
    _titleLabel.userInteractionEnabled = NO;
    [self addSubview:_titleLabel];

    _countLabel = [[UILabel alloc] init];
    _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _countLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
    _countLabel.text = @"0";
    _countLabel.numberOfLines = 1;
    _countLabel.userInteractionEnabled = NO;
    [self addSubview:_countLabel];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _countLabel]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 5;
    [self addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:38],
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:11],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-11],
        [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];

    [self refreshTheme];
    return self;
}

- (void)setCount:(NSUInteger)count {
    _count = count;
    _countLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    [self updateAccessibility];
}

- (void)setActive:(BOOL)active {
    _active = active;
    [self refreshTheme];
    [self updateAccessibility];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [self refreshTheme];
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    if (self.isActive) {
        self.backgroundColor = [theme.primaryTextColor colorWithAlphaComponent:theme.isDarkMode ? 0.14 : 0.08];
        _titleLabel.textColor = theme.primaryTextColor;
        _countLabel.textColor = AccountBlendColor(theme.primaryTextColor, theme.cardBackgroundColor, 0.62);
    } else {
        self.backgroundColor = self.isHighlighted ? [theme.primaryTextColor colorWithAlphaComponent:0.05] : UIColor.clearColor;
        _titleLabel.textColor = theme.secondaryTextColor;
        _countLabel.textColor = AccountFaintColor();
    }
    [self updateAccessibility];
}

- (void)updateAccessibility {
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@ %lu", self.titleText, (unsigned long)self.count];
    self.accessibilityTraits = UIAccessibilityTraitButton | (self.isActive ? UIAccessibilityTraitSelected : 0);
}

- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

@end

#pragma mark - Account popup menu

@interface AccountPopupRow : UIControl
@property (nonatomic, strong) UIView *highlightView;
@end

@implementation AccountPopupRow

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _highlightView = [[UIView alloc] initWithFrame:CGRectInset(self.bounds, 4, 2)];
    _highlightView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _highlightView.layer.cornerRadius = 8;
    _highlightView.hidden = YES;
    // A user-interactive subview swallows the touch before the row's UIControl
    // tracking starts, which made every popup row dead. Let hits fall through.
    _highlightView.userInteractionEnabled = NO;
    [self addSubview:_highlightView];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _highlightView.frame = CGRectInset(self.bounds, 4, 2);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    _highlightView.hidden = !highlighted;
}

@end

@interface AccountPopupMenu : UIView
@property (nonatomic, copy, nullable) void (^onSelect)(NSString *action);
@property (nonatomic, copy) NSArray<NSDictionary *> *actions;
@property (nonatomic, weak, nullable) UIView *anchorView;
@property (nonatomic, strong, nullable) UIView *cardView;
@property (nonatomic, assign) BOOL dismissing;
+ (void)showFromView:(UIView *)anchor
             actions:(NSArray<NSDictionary *> *)actions
            onSelect:(void (^)(NSString *action))onSelect;
- (void)dismissAnimated:(BOOL)animated completion:(void (^ _Nullable)(void))completion;
@end

static __weak AccountPopupMenu *gActiveAccountPopupMenu;

@implementation AccountPopupMenu

+ (void)showFromView:(UIView *)anchor actions:(NSArray<NSDictionary *> *)actions onSelect:(void (^)(NSString *))onSelect {
    UIWindow *window = anchor.window;
    if (!window) return;
    [gActiveAccountPopupMenu dismissAnimated:NO completion:nil];
    AccountPopupMenu *menu = [[AccountPopupMenu alloc] initWithFrame:window.bounds];
    menu.actions = actions;
    menu.onSelect = onSelect;
    menu.anchorView = anchor;
    menu.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    menu.accessibilityViewIsModal = YES;
    [window addSubview:menu];
    gActiveAccountPopupMenu = menu;
    [menu buildCard];
    [menu positionCard];
    [menu animateIn];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(backgroundTapped:)];
    // Without this the background dismiss gesture cancels the row's touch
    // tracking, so selecting an item did nothing.
    tap.cancelsTouchesInView = NO;
    [self addGestureRecognizer:tap];
    return self;
}

- (void)buildCard {
    ThemeManager *theme = ThemeManager.shared;
    CGFloat width = 224.0;
    CGFloat rowHeight = 42.0;
    CGFloat padding = 6.0;
    NSUInteger separatorCount = 0;
    for (NSDictionary *item in self.actions) {
        if ([item[@"separator"] boolValue]) separatorCount++;
    }
    CGFloat height = padding * 2.0 + rowHeight * (self.actions.count - separatorCount) + separatorCount * 0.5;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, height)];
    card.backgroundColor = theme.cardBackgroundColor;
    card.layer.cornerRadius = 14;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = theme.separatorColor.CGColor;
    card.layer.shadowColor = UIColor.blackColor.CGColor;
    card.layer.shadowOpacity = theme.isDarkMode ? 0.32 : 0.16;
    card.layer.shadowRadius = 16;
    card.layer.shadowOffset = CGSizeMake(0, 8);
    card.layer.masksToBounds = NO;
    [self addSubview:card];
    self.cardView = card;

    __block CGFloat y = padding;
    [self.actions enumerateObjectsUsingBlock:^(NSDictionary *item, NSUInteger index, BOOL *stop) {
        if ([item[@"separator"] boolValue]) {
            UIView *separator = [[UIView alloc] initWithFrame:CGRectMake(36, y, width - 44, 0.5)];
            separator.backgroundColor = theme.separatorColor;
            [card addSubview:separator];
            y += 0.5;
            return;
        }
        BOOL destructive = [item[@"destructive"] boolValue];
        AccountPopupRow *row = [[AccountPopupRow alloc] initWithFrame:CGRectMake(4, y, width - 8, rowHeight)];
        row.tag = index;
        row.accessibilityLabel = item[@"title"];
        row.accessibilityTraits = UIAccessibilityTraitButton;
        row.highlightView.backgroundColor = [theme.primaryTextColor colorWithAlphaComponent:0.07];
        [row addTarget:self action:@selector(rowTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(12, (rowHeight - 15.0) / 2.0, 15, 15)];
        icon.image = [UIImage systemImageNamed:item[@"icon"]];
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.tintColor = destructive ? UIColor.systemRedColor : theme.secondaryTextColor;
        [row addSubview:icon];

        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(37, 0, width - 49, rowHeight)];
        label.text = item[@"title"];
        label.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
        label.textColor = destructive ? UIColor.systemRedColor : theme.primaryTextColor;
        label.numberOfLines = 1;
        [row addSubview:label];

        [card addSubview:row];
        y += rowHeight;
    }];
}

- (void)positionCard {
    UIView *anchor = self.anchorView;
    if (!self.cardView || !anchor || !anchor.window) return;
    CGRect anchorRect = [anchor convertRect:anchor.bounds toView:self];
    CGFloat width = CGRectGetWidth(self.cardView.frame);
    CGFloat height = CGRectGetHeight(self.cardView.frame);
    CGFloat margin = 8.0;
    CGFloat x = CGRectGetMaxX(anchorRect) - width;
    x = MIN(MAX(margin, x), CGRectGetWidth(self.bounds) - width - margin);
    CGFloat safeTop = self.safeAreaInsets.top + margin;
    CGFloat safeBottom = CGRectGetHeight(self.bounds) - self.safeAreaInsets.bottom - margin;
    CGFloat y = CGRectGetMaxY(anchorRect) + 6.0;
    if (y + height > safeBottom) y = CGRectGetMinY(anchorRect) - height - 6.0;
    if (y < safeTop) y = safeTop;
    self.cardView.frame = CGRectMake(round(x), round(y), width, height);
    self.cardView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.cardView.bounds cornerRadius:14].CGPath;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.cardView && !self.dismissing) [self positionCard];
}

- (void)animateIn {
    self.cardView.alpha = 0.0;
    self.cardView.transform = CGAffineTransformMakeScale(0.96, 0.96);
    [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.cardView.alpha = 1.0;
        self.cardView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)backgroundTapped:(UITapGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self];
    if (self.cardView && CGRectContainsPoint(self.cardView.frame, point)) return;
    [self dismissAnimated:YES completion:nil];
}

- (void)rowTapped:(AccountPopupRow *)sender {
    if (sender.tag >= self.actions.count) return;
    NSString *action = self.actions[sender.tag][@"action"];
    if (action.length == 0) return;
    [self dismissAnimated:YES completion:^{
        if (self.onSelect) self.onSelect(action);
    }];
}

- (void)dismissAnimated:(BOOL)animated completion:(void (^ _Nullable)(void))completion {
    if (self.dismissing) return;
    self.dismissing = YES;
    void (^finish)(void) = ^{
        [self removeFromSuperview];
        if (gActiveAccountPopupMenu == self) gActiveAccountPopupMenu = nil;
        if (completion) completion();
    };
    if (!animated || !self.cardView) {
        finish();
        return;
    }
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.alpha = 0.0;
        self.cardView.transform = CGAffineTransformMakeScale(0.97, 0.97);
    } completion:^(BOOL finished) {
        finish();
    }];
}

@end

#pragma mark - Account row

@interface AccountRowView : UIControl
@property (nonatomic, strong) NSDictionary *account;
@property (nonatomic, copy, nullable) void (^onUse)(NSDictionary *account);
@property (nonatomic, copy, nullable) void (^onAction)(NSString *action, NSDictionary *account);
@property (nonatomic, assign, getter=isActive) BOOL active;

@property (nonatomic, strong) UIView *activeBar;
@property (nonatomic, strong) UIView *headWrap;
@property (nonatomic, strong) UIImageView *headView;
@property (nonatomic, strong) UIStackView *nameLine;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIView *chipContainer;
@property (nonatomic, strong) UILabel *chipLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIView *typeContainer;
@property (nonatomic, strong) UIView *typeDot;
@property (nonatomic, strong) UILabel *typeLabel;
@property (nonatomic, strong) UIView *actionsContainer;
@property (nonatomic, strong) UIStackView *actionsStack;
@property (nonatomic, strong) UIButton *useButton;
@property (nonatomic, strong) UIButton *kebabButton;
@property (nonatomic, strong) UIView *separatorView;
@property (nonatomic, strong) NSLayoutConstraint *typeWidthConstraint;
@property (nonatomic, strong) NSArray<NSLayoutConstraint *> *typeContentConstraints;

- (instancetype)initWithAccount:(NSDictionary *)account;
- (void)setTypeColumnVisible:(BOOL)visible;
- (void)refreshTheme;
@end

@implementation AccountRowView

- (instancetype)initWithAccount:(NSDictionary *)account {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.clipsToBounds = YES;
    _account = account;

    _activeBar = [[UIView alloc] init];
    _activeBar.translatesAutoresizingMaskIntoConstraints = NO;
    _activeBar.hidden = YES;
    [self addSubview:_activeBar];

    _headWrap = [[UIView alloc] init];
    _headWrap.translatesAutoresizingMaskIntoConstraints = NO;
    _headWrap.layer.cornerRadius = 7;
    _headWrap.clipsToBounds = YES;
    [self addSubview:_headWrap];

    _headView = [[UIImageView alloc] init];
    _headView.translatesAutoresizingMaskIntoConstraints = NO;
    _headView.contentMode = UIViewContentModeScaleAspectFill;
    _headView.clipsToBounds = YES;
    _headView.layer.cornerRadius = 7;
    _headView.layer.borderWidth = 0.5;
    _headView.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.10];
    [_headWrap addSubview:_headView];

    _nameLabel = [[UILabel alloc] init];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    _nameLabel.numberOfLines = 1;
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _nameLabel.text = account[@"username"] ?: @"";
    [_nameLabel setContentCompressionResistancePriority:250 forAxis:UILayoutConstraintAxisHorizontal];
    [_nameLabel setContentHuggingPriority:250 forAxis:UILayoutConstraintAxisHorizontal];

    _chipContainer = [[UIView alloc] init];
    _chipContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _chipContainer.layer.cornerRadius = 4;
    _chipContainer.clipsToBounds = YES;
    _chipContainer.hidden = YES;
    [_chipContainer setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _chipLabel = [[UILabel alloc] init];
    _chipLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _chipLabel.text = localize(@"account.active", nil);
    _chipLabel.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightBold];
    _chipLabel.numberOfLines = 1;
    [_chipContainer addSubview:_chipLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_chipContainer.heightAnchor constraintEqualToConstant:16],
        [_chipLabel.leadingAnchor constraintEqualToAnchor:_chipContainer.leadingAnchor constant:5],
        [_chipLabel.trailingAnchor constraintEqualToAnchor:_chipContainer.trailingAnchor constant:-5],
        [_chipLabel.centerYAnchor constraintEqualToAnchor:_chipContainer.centerYAnchor],
    ]];

    _nameLine = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _chipContainer]];
    _nameLine.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLine.axis = UILayoutConstraintAxisHorizontal;
    _nameLine.alignment = UIStackViewAlignmentCenter;
    _nameLine.spacing = 6;
    [self addSubview:_nameLine];

    _subtitleLabel = [[UILabel alloc] init];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular];
    _subtitleLabel.numberOfLines = 1;
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_subtitleLabel];

    _typeContainer = [[UIView alloc] init];
    _typeContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_typeContainer];

    _typeDot = [[UIView alloc] init];
    _typeDot.translatesAutoresizingMaskIntoConstraints = NO;
    _typeDot.layer.cornerRadius = 3.5;
    [_typeContainer addSubview:_typeDot];

    _typeLabel = [[UILabel alloc] init];
    _typeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _typeLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    _typeLabel.numberOfLines = 1;
    _typeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_typeContainer addSubview:_typeLabel];

    _typeContentConstraints = @[
        [_typeDot.leadingAnchor constraintEqualToAnchor:_typeContainer.leadingAnchor],
        [_typeDot.centerYAnchor constraintEqualToAnchor:_typeContainer.centerYAnchor],
        [_typeDot.widthAnchor constraintEqualToConstant:7],
        [_typeDot.heightAnchor constraintEqualToConstant:7],
        [_typeLabel.leadingAnchor constraintEqualToAnchor:_typeDot.trailingAnchor constant:7],
        [_typeLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_typeContainer.trailingAnchor],
        [_typeLabel.centerYAnchor constraintEqualToAnchor:_typeContainer.centerYAnchor],
    ];
    _typeContainer.hidden = YES;
    _typeDot.hidden = YES;
    _typeLabel.hidden = YES;

    _actionsContainer = [[UIView alloc] init];
    _actionsContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_actionsContainer];

    _useButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _useButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_useButton setTitle:localize(@"account.action.use", nil) forState:UIControlStateNormal];
    _useButton.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
    _useButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _useButton.titleLabel.minimumScaleFactor = 0.75;
    _useButton.layer.cornerRadius = 6;
    _useButton.layer.borderWidth = 0.5;
    _useButton.accessibilityLabel = localize(@"account.action.use", nil);
    [_useButton addTarget:self action:@selector(useTapped) forControlEvents:UIControlEventTouchUpInside];

    _kebabButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _kebabButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_kebabButton setImage:[UIImage systemImageNamed:@"ellipsis"] forState:UIControlStateNormal];
    _kebabButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _kebabButton.accessibilityLabel = localize(@"account.action.more", nil);

    _actionsStack = [[UIStackView alloc] initWithArrangedSubviews:@[_useButton, _kebabButton]];
    _actionsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _actionsStack.axis = UILayoutConstraintAxisHorizontal;
    _actionsStack.alignment = UIStackViewAlignmentCenter;
    _actionsStack.spacing = 4;
    [_actionsContainer addSubview:_actionsStack];

    _separatorView = [[UIView alloc] init];
    _separatorView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_separatorView];

    _typeWidthConstraint = [_typeContainer.widthAnchor constraintEqualToConstant:0];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:58],

        [_activeBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_activeBar.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_activeBar.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_activeBar.widthAnchor constraintEqualToConstant:2.5],

        [_headWrap.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [_headWrap.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_headWrap.widthAnchor constraintEqualToConstant:28],
        [_headWrap.heightAnchor constraintEqualToConstant:28],

        [_headView.leadingAnchor constraintEqualToAnchor:_headWrap.leadingAnchor],
        [_headView.trailingAnchor constraintEqualToAnchor:_headWrap.trailingAnchor],
        [_headView.topAnchor constraintEqualToAnchor:_headWrap.topAnchor],
        [_headView.bottomAnchor constraintEqualToAnchor:_headWrap.bottomAnchor],

        [_nameLine.leadingAnchor constraintEqualToAnchor:_headWrap.trailingAnchor constant:10],
        [_nameLine.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
        [_nameLine.trailingAnchor constraintLessThanOrEqualToAnchor:_typeContainer.leadingAnchor constant:-10],

        [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_nameLine.leadingAnchor],
        [_subtitleLabel.topAnchor constraintEqualToAnchor:_nameLine.bottomAnchor constant:1],
        [_subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_typeContainer.leadingAnchor constant:-10],

        _typeWidthConstraint,
        [_typeContainer.trailingAnchor constraintEqualToAnchor:_actionsContainer.leadingAnchor constant:-12],
        [_typeContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [_actionsContainer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [_actionsContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_actionsContainer.widthAnchor constraintEqualToConstant:108],
        [_actionsContainer.heightAnchor constraintEqualToConstant:30],

        [_actionsStack.trailingAnchor constraintEqualToAnchor:_actionsContainer.trailingAnchor],
        [_actionsStack.centerYAnchor constraintEqualToAnchor:_actionsContainer.centerYAnchor],
        [_actionsStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:_actionsContainer.leadingAnchor],

        [_useButton.widthAnchor constraintEqualToConstant:50],
        [_useButton.heightAnchor constraintEqualToConstant:26],
        [_kebabButton.widthAnchor constraintEqualToConstant:28],
        [_kebabButton.heightAnchor constraintEqualToConstant:28],

        [_separatorView.leadingAnchor constraintEqualToAnchor:_headWrap.leadingAnchor],
        [_separatorView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
        [_separatorView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_separatorView.heightAnchor constraintEqualToConstant:0.5],
    ]];

    [_kebabButton addTarget:self action:@selector(kebabTapped) forControlEvents:UIControlEventTouchUpInside];
    [self updateSubtitle];

    NSString *username = account[@"username"] ?: @"";
    _headView.image = [SkinTextureManager localHeadForUsername:username size:28];
    if (!AccountIsLocal(account) && !AccountIsDemo(account)) {
        __weak typeof(self) weakSelf = self;
        [[SkinTextureManager shared] headImageForAccount:account size:28 completion:^(UIImage * _Nullable head) {
            if (!head || !weakSelf) return;
            if (![weakSelf.account[@"username"] isEqual:username]) return;
            weakSelf.headView.image = head;
        }];
    }

    [self setActive:NO];
    [self refreshTheme];
    return self;
}

- (NSArray<NSDictionary *> *)menuActions {
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    [items addObject:@{
        @"action": @"copy-name",
        @"title": localize(@"account.action.copy_name", nil),
        @"icon": @"doc.on.doc",
    }];
    if (AccountHasUUID(self.account)) {
        [items addObject:@{
            @"action": @"copy-uuid",
            @"title": localize(@"account.screen.copy_uuid", nil),
            @"icon": @"number",
        }];
    }
    if (!AccountIsEly(self.account)) {
        if (!AccountIsDemo(self.account)) {
            [items addObject:@{
                @"action": @"rename",
                @"title": localize(@"account.action.rename", nil),
                @"icon": @"pencil",
            }];
        }
        if (AccountIsDemo(self.account) || AccountIsPremium(self.account)) {
            [items addObject:@{
                @"action": @"skin",
                @"title": localize(@"account.action.skin", nil),
                @"icon": @"paintbrush.pointed.fill",
            }];
        }
        if (AccountIsPremium(self.account) && !AccountIsDemo(self.account)) {
            [items addObject:@{
                @"action": @"cape",
                @"title": localize(@"account.action.cape", nil),
                @"icon": @"sparkles",
            }];
        }
    }
    [items addObject:@{@"separator": @YES}];
    [items addObject:@{
        @"action": @"delete",
        @"title": localize(@"account.action.delete", nil),
        @"icon": @"trash",
        @"destructive": @YES,
    }];
    return items;
}

- (void)kebabTapped {
    __weak typeof(self) weakSelf = self;
    [AccountPopupMenu showFromView:_kebabButton actions:[self menuActions] onSelect:^(NSString *action) {
        [weakSelf emitAction:action];
    }];
}

- (void)emitAction:(NSString *)action {
    if (self.onAction) self.onAction(action, self.account);
}

- (void)useTapped {
    if (self.onUse) self.onUse(self.account);
}

- (void)setActive:(BOOL)active {
    _active = active;
    _activeBar.hidden = !active;
    _chipContainer.hidden = !active;
    _useButton.hidden = active;
    [self refreshTheme];
    [self updateAccessibility];
}

- (void)setTypeColumnVisible:(BOOL)visible {
    _typeContainer.hidden = !visible;
    _typeDot.hidden = !visible;
    _typeLabel.hidden = !visible;
    _typeWidthConstraint.constant = visible ? 150 : 0;
    if (visible) {
        [NSLayoutConstraint activateConstraints:_typeContentConstraints];
    } else {
        [NSLayoutConstraint deactivateConstraints:_typeContentConstraints];
    }
}

- (void)updateSubtitle {
    NSString *kind = AccountKindText(self.account);
    NSString *shortID = AccountShortID(self.account);
    UIColor *color = ThemeManager.shared.secondaryTextColor;

    if (AccountIsDemo(self.account)) {
        _subtitleLabel.attributedText = [[NSAttributedString alloc] initWithString:localize(@"account.subtitle.demo", nil)
                                                                         attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular],
            NSForegroundColorAttributeName: color,
        }];
        return;
    }
    if (AccountIsLocal(self.account)) {
        _subtitleLabel.attributedText = [[NSAttributedString alloc] initWithString:localize(@"account.subtitle.local", nil)
                                                                         attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular],
            NSForegroundColorAttributeName: color,
        }];
        return;
    }

    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:kind attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: color,
    }];
    if (shortID.length > 0) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@" · %@", shortID] attributes:@{
            NSFontAttributeName: [UIFont monospacedSystemFontOfSize:9.5 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: AccountFaintColor(),
        }]];
    }
    _subtitleLabel.attributedText = text;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (highlighted) {
        self.backgroundColor = [ThemeManager.shared.primaryTextColor colorWithAlphaComponent:0.05];
    } else {
        [self refreshTheme];
    }
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    _nameLabel.textColor = theme.primaryTextColor;
    _typeLabel.textColor = theme.secondaryTextColor;
    _typeDot.backgroundColor = AccountKindColor(self.account);
    _separatorView.backgroundColor = theme.separatorColor;
    _headView.layer.borderColor = theme.separatorColor.CGColor;
    _kebabButton.tintColor = theme.secondaryTextColor;
    _kebabButton.backgroundColor = [theme.primaryTextColor colorWithAlphaComponent:0.06];
    _kebabButton.layer.cornerRadius = 6;

    UIColor *accent = theme.accentColor;
    UIColor *accentInk = AccountAccentInk(accent);
    _activeBar.backgroundColor = accent;
    _chipContainer.backgroundColor = AccountAccentSoft(accent);
    _chipLabel.textColor = accentInk;
    _useButton.tintColor = accentInk;
    [_useButton setTitleColor:accentInk forState:UIControlStateNormal];
    _useButton.backgroundColor = theme.cardBackgroundColor;
    _useButton.layer.borderColor = theme.separatorColor.CGColor;
    self.backgroundColor = self.isActive ? AccountAccentRow(accent) : UIColor.clearColor;

    [self updateSubtitle];
    [self updateAccessibility];
}

- (void)updateAccessibility {
    NSString *name = self.account[@"username"] ?: @"";
    NSString *kind = AccountKindText(self.account);
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = self.isActive
        ? [NSString stringWithFormat:@"%@, %@, %@", name, kind, localize(@"account.active", nil)]
        : [NSString stringWithFormat:@"%@, %@", name, kind];
    self.accessibilityTraits = UIAccessibilityTraitButton | (self.isActive ? UIAccessibilityTraitSelected : 0);
}

- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

- (nullable NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions {
    if (self.isActive) return @[];
    __weak typeof(self) weakSelf = self;
    UIAccessibilityCustomAction *use = [[UIAccessibilityCustomAction alloc] initWithName:localize(@"account.action.use", nil)
                                                                           actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        if (weakSelf.onUse) weakSelf.onUse(weakSelf.account);
        return YES;
    }];
    return @[use];
}

@end

#pragma mark - Detail action tile

@interface AccountActionTile : UIControl
@property (nonatomic, copy) NSString *actionKey;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *textLabel;
@property (nonatomic, assign) BOOL destructive;
- (instancetype)initWithKey:(NSString *)key icon:(NSString *)icon title:(NSString *)title destructive:(BOOL)destructive;
- (void)refreshTheme;
@end

@implementation AccountActionTile

- (instancetype)initWithKey:(NSString *)key icon:(NSString *)icon title:(NSString *)title destructive:(BOOL)destructive {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = title;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    _actionKey = [key copy];
    _destructive = destructive;
    self.layer.cornerRadius = 10;
    self.layer.borderWidth = 0;
    self.clipsToBounds = YES;

    _iconView = [[UIImageView alloc] init];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.image = [UIImage systemImageNamed:icon];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _iconView.userInteractionEnabled = NO;
    [self addSubview:_iconView];

    _textLabel = [[UILabel alloc] init];
    _textLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _textLabel.text = title;
    _textLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    _textLabel.numberOfLines = 1;
    _textLabel.adjustsFontSizeToFitWidth = YES;
    _textLabel.minimumScaleFactor = 0.72;
    _textLabel.userInteractionEnabled = NO;
    [self addSubview:_textLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:38],
        [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
        [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:13],
        [_iconView.heightAnchor constraintEqualToConstant:13],
        [_textLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:7],
        [_textLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-8],
        [_textLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];

    [self refreshTheme];
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.82 : 1.0;
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    if (self.destructive) {
        _iconView.tintColor = theme.errorColor;
        _textLabel.textColor = theme.errorColor;
        self.backgroundColor = AccountDangerSoft(theme.errorColor);
    } else {
        UIColor *ink = AccountAccentInk(theme.accentColor);
        _iconView.tintColor = ink;
        _textLabel.textColor = ink;
        self.backgroundColor = AccountAccentSoft(theme.accentColor);
    }
}

- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

@end

#pragma mark - Account list panel

@interface AccountListPanel : UIView <UITextFieldDelegate>
@property (nonatomic, copy, nullable) void (^onSelect)(NSDictionary *account);
@property (nonatomic, copy, nullable) void (^onUse)(NSDictionary *account);
@property (nonatomic, copy, nullable) void (^onAction)(NSString *action, NSDictionary *account);
@property (nonatomic, strong) UITextField *searchField;

@property (nonatomic, strong) UIView *searchContainer;
@property (nonatomic, strong) UIImageView *searchIcon;
@property (nonatomic, strong) UIStackView *controlsStack;
@property (nonatomic, strong) UIScrollView *tabsScroll;
@property (nonatomic, strong) UIStackView *tabsStack;
@property (nonatomic, strong) NSArray<AccountFilterTab *> *filterTabs;
@property (nonatomic, strong, nullable) NSString *selectedFilterKey;
@property (nonatomic, strong) NSLayoutConstraint *searchWidthConstraint;
@property (nonatomic, assign) BOOL stackedControls;

@property (nonatomic, strong) UIView *headerBar;
@property (nonatomic, strong) UILabel *headerNameLabel;
@property (nonatomic, strong) UILabel *headerTypeLabel;
@property (nonatomic, strong) UIView *headerSeparator;

@property (nonatomic, strong) UIScrollView *rowsScroll;
@property (nonatomic, strong) UIStackView *rowsStack;
@property (nonatomic, strong) UILabel *noResultsLabel;
@property (nonatomic, strong) NSMutableArray<AccountRowView *> *rows;
@property (nonatomic, strong) NSLayoutConstraint *rowsHeightEqual;
@property (nonatomic, strong) NSLayoutConstraint *rowsHeightMax;

@property (nonatomic, strong) UIView *footer;
@property (nonatomic, strong) UIView *footerSeparator;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) UIStackView *activeStack;
@property (nonatomic, strong) UIView *activeDot;
@property (nonatomic, strong) UILabel *activeLabel;

@property (nonatomic, strong) NSArray<NSDictionary *> *accounts;
@property (nonatomic, copy, nullable) NSString *activeUsername;
@property (nonatomic, copy, nullable) NSString *selectedUsername;
@property (nonatomic, assign) NSUInteger visibleCount;
@property (nonatomic, assign) BOOL typeColumnVisible;
@property (nonatomic, assign) BOOL compactMode;

- (void)setAccounts:(NSArray<NSDictionary *> *)accounts
     activeUsername:(nullable NSString *)active
   selectedUsername:(nullable NSString *)selected;
- (void)setActiveUsername:(nullable NSString *)active;
- (void)setSelectedUsername:(nullable NSString *)selected;
- (void)setCompactMode:(BOOL)compact;
- (void)updateTypeColumnVisibility;
- (void)refreshTheme;
@end

@implementation AccountListPanel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.cornerRadius = 14;
    self.layer.borderWidth = 1;
    self.clipsToBounds = YES;
    _accounts = @[];
    _rows = [NSMutableArray array];
    _typeColumnVisible = NO;
    _compactMode = YES;

    _searchContainer = [[UIView alloc] init];
    _searchContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _searchContainer.layer.cornerRadius = 9;
    _searchContainer.layer.borderWidth = 1;
    [_searchContainer.heightAnchor constraintEqualToConstant:36].active = YES;

    _searchIcon = [[UIImageView alloc] init];
    _searchIcon.translatesAutoresizingMaskIntoConstraints = NO;
    _searchIcon.image = [UIImage systemImageNamed:@"magnifyingglass"];
    _searchIcon.contentMode = UIViewContentModeScaleAspectFit;
    [_searchContainer addSubview:_searchIcon];

    _searchField = [[UITextField alloc] init];
    _searchField.translatesAutoresizingMaskIntoConstraints = NO;
    _searchField.borderStyle = UITextBorderStyleNone;
    _searchField.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.returnKeyType = UIReturnKeySearch;
    _searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    _searchField.delegate = self;
    [_searchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    [_searchContainer addSubview:_searchField];

    [NSLayoutConstraint activateConstraints:@[
        [_searchIcon.leadingAnchor constraintEqualToAnchor:_searchContainer.leadingAnchor constant:10],
        [_searchIcon.centerYAnchor constraintEqualToAnchor:_searchContainer.centerYAnchor],
        [_searchIcon.widthAnchor constraintEqualToConstant:14],
        [_searchIcon.heightAnchor constraintEqualToConstant:14],
        [_searchField.leadingAnchor constraintEqualToAnchor:_searchIcon.trailingAnchor constant:7],
        [_searchField.trailingAnchor constraintEqualToAnchor:_searchContainer.trailingAnchor constant:-8],
        [_searchField.topAnchor constraintEqualToAnchor:_searchContainer.topAnchor],
        [_searchField.bottomAnchor constraintEqualToAnchor:_searchContainer.bottomAnchor],
    ]];

    _tabsScroll = [[UIScrollView alloc] init];
    _tabsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _tabsScroll.showsHorizontalScrollIndicator = NO;
    _tabsScroll.showsVerticalScrollIndicator = NO;
    _tabsScroll.alwaysBounceHorizontal = NO;
    _tabsScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [_tabsScroll.heightAnchor constraintEqualToConstant:38].active = YES;

    _tabsStack = [[UIStackView alloc] init];
    _tabsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _tabsStack.axis = UILayoutConstraintAxisHorizontal;
    _tabsStack.alignment = UIStackViewAlignmentFill;
    _tabsStack.spacing = 6;
    [_tabsScroll addSubview:_tabsStack];
    [NSLayoutConstraint activateConstraints:@[
        [_tabsStack.topAnchor constraintEqualToAnchor:_tabsScroll.contentLayoutGuide.topAnchor],
        [_tabsStack.leadingAnchor constraintEqualToAnchor:_tabsScroll.contentLayoutGuide.leadingAnchor],
        [_tabsStack.trailingAnchor constraintEqualToAnchor:_tabsScroll.contentLayoutGuide.trailingAnchor],
        [_tabsStack.bottomAnchor constraintEqualToAnchor:_tabsScroll.contentLayoutGuide.bottomAnchor],
        [_tabsStack.heightAnchor constraintEqualToAnchor:_tabsScroll.frameLayoutGuide.heightAnchor],
    ]];

    NSMutableArray<AccountFilterTab *> *tabs = [NSMutableArray array];
    NSArray<NSArray<NSString *> *> *specs = @[
        @[@"all", localize(@"All", nil)],
        @[@"premium", localize(@"account.type.premium", nil)],
        @[@"ely", localize(@"account.type.ely", nil)],
        @[@"local", localize(@"account.type.local", nil)],
        @[@"demo", localize(@"account.type.demo", nil)],
    ];
    for (NSArray<NSString *> *spec in specs) {
        AccountFilterTab *tab = [[AccountFilterTab alloc] initWithKey:spec[0] title:spec[1]];
        [tab addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_tabsStack addArrangedSubview:tab];
        [tabs addObject:tab];
    }
    _filterTabs = tabs;
    [self updateTabsActive];

    _controlsStack = [[UIStackView alloc] initWithArrangedSubviews:@[_searchContainer, _tabsScroll]];
    _controlsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _controlsStack.axis = UILayoutConstraintAxisHorizontal;
    _controlsStack.alignment = UIStackViewAlignmentCenter;
    _controlsStack.spacing = 10;
    [self addSubview:_controlsStack];

    _searchWidthConstraint = [_searchContainer.widthAnchor constraintEqualToConstant:250];

    _headerBar = [[UIView alloc] init];
    _headerBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_headerBar];

    _headerNameLabel = [[UILabel alloc] init];
    _headerNameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _headerNameLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
    _headerNameLabel.numberOfLines = 1;
    [_headerBar addSubview:_headerNameLabel];

    _headerTypeLabel = [[UILabel alloc] init];
    _headerTypeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _headerTypeLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
    _headerTypeLabel.numberOfLines = 1;
    _headerTypeLabel.hidden = YES;
    [_headerBar addSubview:_headerTypeLabel];

    _headerSeparator = [[UIView alloc] init];
    _headerSeparator.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerBar addSubview:_headerSeparator];

    _footer = [[UIView alloc] init];
    _footer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_footer];

    _footerSeparator = [[UIView alloc] init];
    _footerSeparator.translatesAutoresizingMaskIntoConstraints = NO;
    [_footer addSubview:_footerSeparator];

    _countLabel = [[UILabel alloc] init];
    _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _countLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular];
    _countLabel.numberOfLines = 1;
    [_countLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_footer addSubview:_countLabel];

    _activeDot = [[UIView alloc] init];
    _activeDot.translatesAutoresizingMaskIntoConstraints = NO;
    _activeDot.layer.cornerRadius = 3;
    _activeDot.hidden = YES;
    [_activeDot.widthAnchor constraintEqualToConstant:6].active = YES;
    [_activeDot.heightAnchor constraintEqualToConstant:6].active = YES;

    _activeLabel = [[UILabel alloc] init];
    _activeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _activeLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    _activeLabel.numberOfLines = 1;
    _activeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_activeLabel setContentCompressionResistancePriority:250 forAxis:UILayoutConstraintAxisHorizontal];

    _activeStack = [[UIStackView alloc] initWithArrangedSubviews:@[_activeDot, _activeLabel]];
    _activeStack.translatesAutoresizingMaskIntoConstraints = NO;
    _activeStack.axis = UILayoutConstraintAxisHorizontal;
    _activeStack.alignment = UIStackViewAlignmentCenter;
    _activeStack.spacing = 6;
    [_footer addSubview:_activeStack];

    _rowsScroll = [[UIScrollView alloc] init];
    _rowsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _rowsScroll.showsVerticalScrollIndicator = NO;
    _rowsScroll.showsHorizontalScrollIndicator = NO;
    _rowsScroll.alwaysBounceVertical = YES;
    _rowsScroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    _rowsScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self addSubview:_rowsScroll];

    _rowsStack = [[UIStackView alloc] init];
    _rowsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _rowsStack.axis = UILayoutConstraintAxisVertical;
    _rowsStack.alignment = UIStackViewAlignmentFill;
    _rowsStack.spacing = 0;
    [_rowsScroll addSubview:_rowsStack];

    _noResultsLabel = [[UILabel alloc] init];
    _noResultsLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _noResultsLabel.text = localize(@"account.no_results", nil);
    _noResultsLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    _noResultsLabel.textAlignment = NSTextAlignmentCenter;
    _noResultsLabel.numberOfLines = 1;
    _noResultsLabel.hidden = YES;
    [_noResultsLabel.heightAnchor constraintEqualToConstant:56].active = YES;

    [NSLayoutConstraint activateConstraints:@[
        [_controlsStack.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [_controlsStack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [_controlsStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
        _searchWidthConstraint,

        [_headerBar.topAnchor constraintEqualToAnchor:_controlsStack.bottomAnchor constant:10],
        [_headerBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_headerBar.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_headerBar.heightAnchor constraintEqualToConstant:34],

        [_headerNameLabel.leadingAnchor constraintEqualToAnchor:_headerBar.leadingAnchor constant:12],
        [_headerNameLabel.centerYAnchor constraintEqualToAnchor:_headerBar.centerYAnchor],
        [_headerTypeLabel.leadingAnchor constraintEqualToAnchor:_headerBar.trailingAnchor constant:-280],
        [_headerTypeLabel.centerYAnchor constraintEqualToAnchor:_headerBar.centerYAnchor],
        [_headerTypeLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_headerBar.trailingAnchor constant:-12],

        [_headerSeparator.leadingAnchor constraintEqualToAnchor:_headerBar.leadingAnchor],
        [_headerSeparator.trailingAnchor constraintEqualToAnchor:_headerBar.trailingAnchor],
        [_headerSeparator.bottomAnchor constraintEqualToAnchor:_headerBar.bottomAnchor],
        [_headerSeparator.heightAnchor constraintEqualToConstant:0.5],

        [_footer.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_footer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_footer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_footer.heightAnchor constraintEqualToConstant:44],

        [_footerSeparator.leadingAnchor constraintEqualToAnchor:_footer.leadingAnchor],
        [_footerSeparator.trailingAnchor constraintEqualToAnchor:_footer.trailingAnchor],
        [_footerSeparator.topAnchor constraintEqualToAnchor:_footer.topAnchor],
        [_footerSeparator.heightAnchor constraintEqualToConstant:0.5],

        [_countLabel.leadingAnchor constraintEqualToAnchor:_footer.leadingAnchor constant:12],
        [_countLabel.centerYAnchor constraintEqualToAnchor:_footer.centerYAnchor],

        [_activeStack.trailingAnchor constraintEqualToAnchor:_footer.trailingAnchor constant:-12],
        [_activeStack.centerYAnchor constraintEqualToAnchor:_footer.centerYAnchor],
        [_activeStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:_countLabel.trailingAnchor constant:12],

        [_rowsScroll.topAnchor constraintEqualToAnchor:_headerBar.bottomAnchor],
        [_rowsScroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_rowsScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_rowsScroll.bottomAnchor constraintEqualToAnchor:_footer.topAnchor],

        [_rowsStack.topAnchor constraintEqualToAnchor:_rowsScroll.contentLayoutGuide.topAnchor],
        [_rowsStack.leadingAnchor constraintEqualToAnchor:_rowsScroll.contentLayoutGuide.leadingAnchor],
        [_rowsStack.trailingAnchor constraintEqualToAnchor:_rowsScroll.contentLayoutGuide.trailingAnchor],
        [_rowsStack.bottomAnchor constraintEqualToAnchor:_rowsScroll.contentLayoutGuide.bottomAnchor],
        [_rowsStack.widthAnchor constraintEqualToAnchor:_rowsScroll.frameLayoutGuide.widthAnchor],
    ]];

    _rowsHeightEqual = [_rowsScroll.heightAnchor constraintEqualToAnchor:_rowsStack.heightAnchor];
    _rowsHeightEqual.priority = 999;
    _rowsHeightMax = [_rowsScroll.heightAnchor constraintLessThanOrEqualToConstant:520];
    _rowsHeightEqual.active = YES;
    _rowsHeightMax.active = YES;

    [self refreshTheme];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateControlsLayout];
    [self updateTypeColumnVisibility];
}

- (void)updateControlsLayout {
    CGFloat width = self.bounds.size.width;
    if (width <= 0) return;
    BOOL stacked = width < 560;
    if (stacked == _stackedControls) return;
    _stackedControls = stacked;
    _controlsStack.axis = stacked ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _controlsStack.alignment = stacked ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    _searchWidthConstraint.active = !stacked;
}

- (void)updateTypeColumnVisibility {
    CGFloat width = self.bounds.size.width;
    if (width <= 0) return;
    BOOL visible = width >= 430;
    if (visible == _typeColumnVisible) return;
    _typeColumnVisible = visible;
    _headerTypeLabel.hidden = !visible;
    for (AccountRowView *row in _rows) {
        [row setTypeColumnVisible:visible];
    }
}

- (void)setCompactMode:(BOOL)compact {
    _compactMode = compact;
    _rowsHeightEqual.active = compact;
    _rowsHeightMax.active = compact;
}

- (void)setAccounts:(NSArray<NSDictionary *> *)accounts
     activeUsername:(nullable NSString *)active
   selectedUsername:(nullable NSString *)selected {
    _accounts = accounts ?: @[];
    _activeUsername = [active copy];
    _selectedUsername = [selected copy];
    [self updateCounts];
    [self reloadRows];
}

- (void)setActiveUsername:(nullable NSString *)active {
    _activeUsername = [active copy];
    for (AccountRowView *row in _rows) {
        [row setActive:[row.account[@"username"] isEqual:_activeUsername]];
    }
    [self updateFooter];
}

- (void)setSelectedUsername:(nullable NSString *)selected {
    _selectedUsername = [selected copy];
}

- (void)updateCounts {
    NSUInteger all = _accounts.count;
    NSUInteger premium = 0, ely = 0, local = 0, demo = 0;
    for (NSDictionary *account in _accounts) {
        if (AccountIsEly(account)) ely++;
        else if (AccountIsDemo(account)) demo++;
        else if (AccountIsPremium(account)) premium++;
        else local++;
    }
    for (AccountFilterTab *tab in _filterTabs) {
        NSString *key = tab.filterKey;
        if ([key isEqualToString:@"all"]) tab.count = all;
        else if ([key isEqualToString:@"premium"]) tab.count = premium;
        else if ([key isEqualToString:@"ely"]) tab.count = ely;
        else if ([key isEqualToString:@"local"]) tab.count = local;
        else if ([key isEqualToString:@"demo"]) tab.count = demo;
    }
}

- (NSArray<NSDictionary *> *)filteredAccounts {
    NSString *query = _searchField.text.lowercaseString ?: @"";
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSDictionary *account in _accounts) {
        if (![self account:account matchesFilter:_selectedFilterKey]) continue;
        if (query.length > 0) {
            NSString *name = account[@"username"] ?: @"";
            if (![name.lowercaseString containsString:query]) continue;
        }
        [out addObject:account];
    }
    return out;
}

- (BOOL)account:(NSDictionary *)account matchesFilter:(nullable NSString *)key {
    if (key.length == 0 || [key isEqualToString:@"all"]) return YES;
    if ([key isEqualToString:@"premium"]) return AccountIsPremium(account) && !AccountIsDemo(account);
    if ([key isEqualToString:@"ely"]) return AccountIsEly(account);
    if ([key isEqualToString:@"local"]) return AccountIsLocal(account);
    if ([key isEqualToString:@"demo"]) return AccountIsDemo(account);
    return YES;
}

- (void)reloadRows {
    for (AccountRowView *row in _rows) {
        [row removeFromSuperview];
    }
    [_rows removeAllObjects];
    if (_noResultsLabel.superview) {
        [_noResultsLabel removeFromSuperview];
    }

    NSArray<NSDictionary *> *filtered = [self filteredAccounts];
    __weak typeof(self) weakSelf = self;
    for (NSDictionary *account in filtered) {
        AccountRowView *row = [[AccountRowView alloc] initWithAccount:account];
        row.onUse = ^(NSDictionary *acc) {
            if (weakSelf.onUse) weakSelf.onUse(acc);
        };
        row.onAction = ^(NSString *action, NSDictionary *acc) {
            if (weakSelf.onAction) weakSelf.onAction(action, acc);
        };
        [row addTarget:self action:@selector(rowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row setTypeColumnVisible:_typeColumnVisible];
        [row setActive:[account[@"username"] isEqual:_activeUsername]];
        [_rowsStack addArrangedSubview:row];
        [_rows addObject:row];
    }

    _visibleCount = filtered.count;
    _noResultsLabel.hidden = filtered.count > 0;
    [_rowsStack addArrangedSubview:_noResultsLabel];
    [self updateFooter];
}

- (void)rowTapped:(AccountRowView *)sender {
    if (self.onSelect) self.onSelect(sender.account);
}

- (void)tabTapped:(AccountFilterTab *)sender {
    _selectedFilterKey = [sender.filterKey isEqualToString:@"all"] ? nil : sender.filterKey;
    [self updateTabsActive];
    [self reloadRows];
    [HapticManager.shared play:HapticTypeSelection];
}

- (void)updateTabsActive {
    NSString *activeKey = _selectedFilterKey ?: @"all";
    for (AccountFilterTab *tab in _filterTabs) {
        tab.active = [tab.filterKey isEqualToString:activeKey];
    }
}

- (void)searchChanged:(UITextField *)sender {
    [self reloadRows];
}

- (BOOL)textFieldShouldClear:(UITextField *)textField {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadRows];
    });
    return YES;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    [self updateSearchAppearance];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    [self updateSearchAppearance];
}

- (void)updateSearchAppearance {
    ThemeManager *theme = ThemeManager.shared;
    _searchContainer.backgroundColor = theme.cardBackgroundColor;
    _searchContainer.layer.borderColor = (_searchField.isFirstResponder ? theme.accentColor : theme.separatorColor).CGColor;
    _searchIcon.tintColor = theme.secondaryTextColor;
    _searchField.textColor = theme.primaryTextColor;
    _searchField.tintColor = theme.accentColor;
    _searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:localize(@"account.search.placeholder", nil)
                                                                         attributes:@{
        NSForegroundColorAttributeName: theme.secondaryTextColor,
    }];
}

- (void)updateFooter {
    ThemeManager *theme = ThemeManager.shared;
    _countLabel.text = [NSString stringWithFormat:localize(@"account.footer.count", nil), (unsigned long)_visibleCount];
    _countLabel.textColor = theme.secondaryTextColor;
    _activeDot.backgroundColor = theme.accentColor;
    _activeDot.hidden = _activeUsername.length == 0;

    if (_activeUsername.length == 0) {
        _activeLabel.attributedText = nil;
        _activeLabel.text = @"";
        return;
    }

    NSString *prefix = [localize(@"account.active", nil) stringByAppendingString:@": "];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:prefix attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: theme.secondaryTextColor,
    }];
    [text appendAttributedString:[[NSAttributedString alloc] initWithString:_activeUsername attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: theme.primaryTextColor,
    }]];
    _activeLabel.attributedText = text;
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.backgroundColor = theme.cardBackgroundColor;
    self.layer.borderColor = theme.separatorColor.CGColor;

    [self updateSearchAppearance];
    _headerNameLabel.text = [localize(@"account.list.title", nil) uppercaseString];
    _headerNameLabel.attributedText = [[NSAttributedString alloc] initWithString:_headerNameLabel.text ?: @"" attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: theme.secondaryTextColor,
        NSKernAttributeName: @0.7,
    }];
    _headerTypeLabel.attributedText = [[NSAttributedString alloc] initWithString:[localize(@"account.col.type", nil) uppercaseString] attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: theme.secondaryTextColor,
        NSKernAttributeName: @0.7,
    }];
    _headerSeparator.backgroundColor = theme.separatorColor;
    _footerSeparator.backgroundColor = theme.separatorColor;
    _noResultsLabel.textColor = theme.secondaryTextColor;
    for (AccountFilterTab *tab in _filterTabs) {
        [tab refreshTheme];
    }
    for (AccountRowView *row in _rows) {
        [row refreshTheme];
    }
    [self updateFooter];
}

@end

#pragma mark - Account detail panel

@interface AccountDetailPanel : UIView
@property (nonatomic, copy, nullable) void (^onAction)(NSString *action, NSDictionary *account);
@property (nonatomic, copy, nullable) void (^onCopyName)(NSDictionary *account);
@property (nonatomic, copy, nullable) void (^onCopyUUID)(NSDictionary *account);

@property (nonatomic, strong, nullable) NSDictionary *account;
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL compactMode;
@property (nonatomic, assign) BOOL lowLandscape;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *contentView;
@property (nonatomic, strong) UIView *stageView;
@property (nonatomic, strong) Skin3DView *skin3D;
@property (nonatomic, strong) UIStackView *topRow;
@property (nonatomic, strong) UIStackView *leftStack;
@property (nonatomic, strong) UIView *controlRow;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *rotateButton;

@property (nonatomic, strong) UIStackView *bodyStack;
@property (nonatomic, strong) UIStackView *nameLine;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIButton *nameCopyButton;
@property (nonatomic, strong) UILabel *kindLabel;
@property (nonatomic, strong) UIView *uuidChip;
@property (nonatomic, strong) UILabel *uuidLabel;
@property (nonatomic, strong) UIButton *uuidCopyButton;
@property (nonatomic, strong) UIStackView *actionsGrid;
@property (nonatomic, strong) NSArray<AccountActionTile *> *actionTiles;
@property (nonatomic, strong) UIView *sizeContainer;
@property (nonatomic, strong) UIView *sizeSeparator;
@property (nonatomic, strong) UILabel *sizeTitleLabel;
@property (nonatomic, strong) UISlider *sizeSlider;
@property (nonatomic, strong) UILabel *sizeValueLabel;

@property (nonatomic, strong) NSLayoutConstraint *scrollHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *stageHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *stageWidthConstraint;

- (void)updateWithAccount:(nullable NSDictionary *)account active:(BOOL)active;
- (void)reloadSkinPreview;
- (void)setCompactMode:(BOOL)compact;
- (void)setLowLandscape:(BOOL)low;
- (void)refreshTheme;
@end

@implementation AccountDetailPanel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.cornerRadius = 14;
    self.layer.borderWidth = 1;
    self.clipsToBounds = YES;
    _compactMode = YES;
    _lowLandscape = NO;
    _actionTiles = @[];

    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.showsVerticalScrollIndicator = NO;
    _scrollView.showsHorizontalScrollIndicator = NO;
    _scrollView.alwaysBounceVertical = NO;
    _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self addSubview:_scrollView];

    _contentView = [[UIView alloc] init];
    _contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:_contentView];

    _topRow = [[UIStackView alloc] init];
    _topRow.translatesAutoresizingMaskIntoConstraints = NO;
    _topRow.axis = UILayoutConstraintAxisHorizontal;
    _topRow.alignment = UIStackViewAlignmentTop;
    _topRow.spacing = 12;
    [_contentView addSubview:_topRow];

    _leftStack = [[UIStackView alloc] init];
    _leftStack.translatesAutoresizingMaskIntoConstraints = NO;
    _leftStack.axis = UILayoutConstraintAxisVertical;
    _leftStack.alignment = UIStackViewAlignmentFill;
    _leftStack.spacing = 8;
    [_topRow addArrangedSubview:_leftStack];

    _stageView = [[UIView alloc] init];
    _stageView.translatesAutoresizingMaskIntoConstraints = NO;
    _stageView.layer.cornerRadius = 12;
    _stageView.clipsToBounds = YES;
    [_topRow addArrangedSubview:_stageView];

    _skin3D = [[Skin3DView alloc] init];
    _skin3D.translatesAutoresizingMaskIntoConstraints = NO;
    [_stageView addSubview:_skin3D];

    _bodyStack = [[UIStackView alloc] init];
    _bodyStack.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyStack.axis = UILayoutConstraintAxisVertical;
    _bodyStack.alignment = UIStackViewAlignmentFill;
    _bodyStack.spacing = 12;
    [_contentView addSubview:_bodyStack];

    _nameLabel = [[UILabel alloc] init];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    _nameLabel.numberOfLines = 1;
    _nameLabel.adjustsFontSizeToFitWidth = YES;
    _nameLabel.minimumScaleFactor = 0.65;
    [_nameLabel setContentCompressionResistancePriority:250 forAxis:UILayoutConstraintAxisHorizontal];

    _nameCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _nameCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_nameCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    _nameCopyButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _nameCopyButton.accessibilityLabel = localize(@"account.action.copy_name", nil);
    [_nameCopyButton addTarget:self action:@selector(copyNameTapped) forControlEvents:UIControlEventTouchUpInside];
    [_nameCopyButton.widthAnchor constraintEqualToConstant:26].active = YES;
    [_nameCopyButton.heightAnchor constraintEqualToConstant:26].active = YES;

    _nameLine = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _nameCopyButton]];
    _nameLine.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLine.axis = UILayoutConstraintAxisHorizontal;
    _nameLine.alignment = UIStackViewAlignmentCenter;
    _nameLine.spacing = 6;
    [_leftStack addArrangedSubview:_nameLine];

    _kindLabel = [[UILabel alloc] init];
    _kindLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _kindLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _kindLabel.numberOfLines = 1;
    _kindLabel.adjustsFontSizeToFitWidth = YES;
    _kindLabel.minimumScaleFactor = 0.8;
    [_leftStack addArrangedSubview:_kindLabel];

    _controlRow = [[UIView alloc] init];
    _controlRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_leftStack addArrangedSubview:_controlRow];

    _playButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _playButton.translatesAutoresizingMaskIntoConstraints = NO;
    _playButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _playButton.layer.cornerRadius = 16;
    _playButton.clipsToBounds = YES;
    _playButton.adjustsImageWhenHighlighted = NO;
    _playButton.showsTouchWhenHighlighted = NO;
    _playButton.accessibilityLabel = localize(@"account.play_animation", nil);
    [_playButton addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    [_controlRow addSubview:_playButton];

    _rotateButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _rotateButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_rotateButton setImage:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] forState:UIControlStateNormal];
    _rotateButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _rotateButton.layer.cornerRadius = 16;
    _rotateButton.clipsToBounds = YES;
    _rotateButton.adjustsImageWhenHighlighted = NO;
    _rotateButton.showsTouchWhenHighlighted = NO;
    _rotateButton.accessibilityLabel = localize(@"account.auto_rotate", nil);
    [_rotateButton addTarget:self action:@selector(rotateTapped) forControlEvents:UIControlEventTouchUpInside];
    [_controlRow addSubview:_rotateButton];

    _uuidChip = [[UIView alloc] init];
    _uuidChip.translatesAutoresizingMaskIntoConstraints = NO;
    _uuidChip.layer.cornerRadius = 8;
    _uuidChip.layer.borderWidth = 0.5;
    [_bodyStack addArrangedSubview:_uuidChip];

    _uuidLabel = [[UILabel alloc] init];
    _uuidLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _uuidLabel.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightMedium];
    _uuidLabel.numberOfLines = 1;
    _uuidLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_uuidChip addSubview:_uuidLabel];

    _uuidCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _uuidCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_uuidCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    _uuidCopyButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _uuidCopyButton.accessibilityLabel = localize(@"account.screen.copy_uuid", nil);
    [_uuidCopyButton addTarget:self action:@selector(copyUUIDTapped) forControlEvents:UIControlEventTouchUpInside];
    [_uuidChip addSubview:_uuidCopyButton];

    [NSLayoutConstraint activateConstraints:@[
        [_uuidChip.heightAnchor constraintEqualToConstant:30],
        [_uuidLabel.leadingAnchor constraintEqualToAnchor:_uuidChip.leadingAnchor constant:10],
        [_uuidLabel.centerYAnchor constraintEqualToAnchor:_uuidChip.centerYAnchor],
        [_uuidLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_uuidCopyButton.leadingAnchor constant:-2],
        [_uuidCopyButton.trailingAnchor constraintEqualToAnchor:_uuidChip.trailingAnchor constant:-2],
        [_uuidCopyButton.centerYAnchor constraintEqualToAnchor:_uuidChip.centerYAnchor],
        [_uuidCopyButton.widthAnchor constraintEqualToConstant:26],
        [_uuidCopyButton.heightAnchor constraintEqualToConstant:26],
    ]];

    _actionsGrid = [[UIStackView alloc] init];
    _actionsGrid.translatesAutoresizingMaskIntoConstraints = NO;
    _actionsGrid.axis = UILayoutConstraintAxisVertical;
    _actionsGrid.alignment = UIStackViewAlignmentFill;
    _actionsGrid.spacing = 8;
    [_leftStack addArrangedSubview:_actionsGrid];

    _sizeContainer = [[UIView alloc] init];
    _sizeContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [_bodyStack addArrangedSubview:_sizeContainer];

    _sizeSeparator = [[UIView alloc] init];
    _sizeSeparator.translatesAutoresizingMaskIntoConstraints = NO;
    [_sizeContainer addSubview:_sizeSeparator];

    _sizeTitleLabel = [[UILabel alloc] init];
    _sizeTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _sizeTitleLabel.text = localize(@"account.render_size", nil);
    _sizeTitleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    _sizeTitleLabel.numberOfLines = 1;
    [_sizeTitleLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _sizeSlider = [[AmethystSlider alloc] init];
    _sizeSlider.translatesAutoresizingMaskIntoConstraints = NO;
    _sizeSlider.minimumValue = 64.0;
    _sizeSlider.maximumValue = 200.0;
    _sizeSlider.value = 96.0;
    _sizeSlider.continuous = YES;
    [_sizeSlider addTarget:self action:@selector(sizeSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_sizeSlider.heightAnchor constraintEqualToConstant:20].active = YES;

    _sizeValueLabel = [[UILabel alloc] init];
    _sizeValueLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _sizeValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightMedium];
    _sizeValueLabel.textAlignment = NSTextAlignmentRight;
    [_sizeValueLabel.widthAnchor constraintEqualToConstant:30].active = YES;

    UIStackView *sizeRow = [[UIStackView alloc] initWithArrangedSubviews:@[_sizeTitleLabel, _sizeSlider, _sizeValueLabel]];
    sizeRow.translatesAutoresizingMaskIntoConstraints = NO;
    sizeRow.axis = UILayoutConstraintAxisHorizontal;
    sizeRow.alignment = UIStackViewAlignmentCenter;
    sizeRow.spacing = 8;
    [_sizeContainer addSubview:sizeRow];

    [NSLayoutConstraint activateConstraints:@[
        [_sizeSeparator.topAnchor constraintEqualToAnchor:_sizeContainer.topAnchor],
        [_sizeSeparator.leadingAnchor constraintEqualToAnchor:_sizeContainer.leadingAnchor],
        [_sizeSeparator.trailingAnchor constraintEqualToAnchor:_sizeContainer.trailingAnchor],
        [_sizeSeparator.heightAnchor constraintEqualToConstant:0.5],
        [sizeRow.topAnchor constraintEqualToAnchor:_sizeSeparator.bottomAnchor constant:9],
        [sizeRow.leadingAnchor constraintEqualToAnchor:_sizeContainer.leadingAnchor],
        [sizeRow.trailingAnchor constraintEqualToAnchor:_sizeContainer.trailingAnchor],
        [sizeRow.bottomAnchor constraintEqualToAnchor:_sizeContainer.bottomAnchor constant:-4],
    ]];

    [_leftStack setCustomSpacing:2 afterView:_nameLine];
    [_leftStack setCustomSpacing:6 afterView:_kindLabel];
    [_leftStack setCustomSpacing:10 afterView:_controlRow];

    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [_contentView.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
        [_contentView.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [_contentView.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [_contentView.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
        [_contentView.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],

        [_topRow.topAnchor constraintEqualToAnchor:_contentView.topAnchor constant:12],
        [_topRow.leadingAnchor constraintEqualToAnchor:_contentView.leadingAnchor constant:12],
        [_topRow.trailingAnchor constraintEqualToAnchor:_contentView.trailingAnchor constant:-12],

        [_skin3D.leadingAnchor constraintEqualToAnchor:_stageView.leadingAnchor],
        [_skin3D.trailingAnchor constraintEqualToAnchor:_stageView.trailingAnchor],
        [_skin3D.topAnchor constraintEqualToAnchor:_stageView.topAnchor],
        [_skin3D.bottomAnchor constraintEqualToAnchor:_stageView.bottomAnchor],

        [_playButton.leadingAnchor constraintEqualToAnchor:_controlRow.leadingAnchor],
        [_playButton.centerYAnchor constraintEqualToAnchor:_controlRow.centerYAnchor],
        [_playButton.widthAnchor constraintEqualToConstant:32],
        [_playButton.heightAnchor constraintEqualToConstant:32],

        [_rotateButton.leadingAnchor constraintEqualToAnchor:_playButton.trailingAnchor constant:8],
        [_rotateButton.centerYAnchor constraintEqualToAnchor:_controlRow.centerYAnchor],
        [_rotateButton.widthAnchor constraintEqualToConstant:32],
        [_rotateButton.heightAnchor constraintEqualToConstant:32],
        [_controlRow.heightAnchor constraintEqualToConstant:32],

        [_bodyStack.topAnchor constraintEqualToAnchor:_topRow.bottomAnchor constant:12],
        [_bodyStack.leadingAnchor constraintEqualToAnchor:_contentView.leadingAnchor constant:18],
        [_bodyStack.trailingAnchor constraintEqualToAnchor:_contentView.trailingAnchor constant:-18],
        [_bodyStack.bottomAnchor constraintEqualToAnchor:_contentView.bottomAnchor constant:-12],
    ]];

    _stageWidthConstraint = [_stageView.widthAnchor constraintEqualToConstant:160];
    _stageWidthConstraint.active = YES;
    _stageHeightConstraint = [_stageView.heightAnchor constraintEqualToConstant:238];
    _stageHeightConstraint.active = YES;

    _scrollHeightConstraint = [_scrollView.heightAnchor constraintEqualToAnchor:_contentView.heightAnchor];
    _scrollHeightConstraint.active = YES;

    [self refreshTheme];
    return self;
}

- (void)setCompactMode:(BOOL)compact {
    _compactMode = compact;
    _scrollHeightConstraint.active = compact;
    _nameLabel.font = [UIFont systemFontOfSize:(compact ? 16.0 : 18.0) weight:UIFontWeightBold];
}

- (void)setLowLandscape:(BOOL)low {
    _lowLandscape = low;
    [self updateStageMetrics];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateStageMetrics];
}

// The preview is a portrait card on the right of the top row; the account
// name, kind, play/rotate and action buttons stack on the left. Size it from
// the panel width so it stays a vertical rectangle instead of a banner.
- (void)updateStageMetrics {
    if (!_stageWidthConstraint || !_stageHeightConstraint) return;
    CGFloat width = self.bounds.size.width;
    if (width <= 0) return;
    CGFloat stageWidth = round(MAX(132.0, width * 0.44));
    CGFloat stageHeight = round(stageWidth * (_lowLandscape ? 1.45 : 1.48));
    CGFloat minHeight = _lowLandscape ? 180.0 : 200.0;
    stageHeight = round(MAX(minHeight, stageHeight));
    if (fabs(_stageWidthConstraint.constant - stageWidth) < 0.5 &&
        fabs(_stageHeightConstraint.constant - stageHeight) < 0.5) {
        return;
    }
    _stageWidthConstraint.constant = stageWidth;
    _stageHeightConstraint.constant = stageHeight;
}

- (CGFloat)preferredRenderWidth {
    CGFloat width = [[NSUserDefaults standardUserDefaults] doubleForKey:@"account.render_width"];
    if (width < 64.0 || width > 200.0) width = 96.0;
    return round(width);
}

- (void)updateWithAccount:(nullable NSDictionary *)account active:(BOOL)active {
    _account = account;
    _active = active;
    BOOL has = account != nil;

    _skin3D.hidden = !has;
    _playButton.enabled = has;
    _rotateButton.enabled = has;
    _nameLabel.text = account[@"username"] ?: @"";
    _nameCopyButton.hidden = !has;

    _kindLabel.hidden = !has;
    if (!has) {
        _kindLabel.text = @"";
    } else if (active) {
        _kindLabel.text = [NSString stringWithFormat:@"%@ · %@", AccountKindText(account), localize(@"account.active", nil)];
    } else {
        _kindLabel.text = AccountKindText(account);
    }

    BOOL showUUID = has && AccountHasUUID(account) && !AccountIsLocal(account) && !AccountIsDemo(account);
    _uuidChip.hidden = !showUUID;
    _uuidLabel.text = showUUID ? [NSString stringWithFormat:@"UUID  %@", AccountShortID(account)] : @"";
    _sizeContainer.hidden = !has;

    [self rebuildActions];

    BOOL autoRotate = has && [[NSUserDefaults standardUserDefaults] boolForKey:@"account.auto_rotate"];
    _rotateButton.selected = autoRotate;
    _skin3D.autoRotate = autoRotate;
    _skin3D.animation = Skin3DAnimationIdle;
    _playButton.selected = NO;

    CGFloat width = [self preferredRenderWidth];
    _sizeSlider.value = width;
    _sizeValueLabel.text = [NSString stringWithFormat:@"%d", (int)width];
    _skin3D.previewSize = width;

    [self updatePlayButton];
    [self refreshTheme];
    if (has) {
        [self reloadSkinPreview];
    }
}

- (void)rebuildActions {
    for (UIView *view in _actionsGrid.arrangedSubviews) {
        [view removeFromSuperview];
    }
    _actionTiles = @[];
    if (!_account) {
        _actionsGrid.hidden = YES;
        return;
    }

    NSMutableArray<NSDictionary *> *specs = [NSMutableArray array];
    if (!AccountIsEly(_account)) {
        if (!AccountIsDemo(_account)) {
            [specs addObject:@{@"key": @"rename", @"icon": @"pencil", @"title": localize(@"account.action.rename", nil)}];
        }
        if (AccountIsDemo(_account) || AccountIsPremium(_account)) {
            [specs addObject:@{@"key": @"skin", @"icon": @"paintbrush.pointed.fill", @"title": localize(@"account.action.skin", nil)}];
        }
        if (AccountIsPremium(_account) && !AccountIsDemo(_account)) {
            [specs addObject:@{@"key": @"cape", @"icon": @"sparkles", @"title": localize(@"account.action.cape", nil)}];
        }
    }
    // Copying lives on the name line (and in the kebab menu); the bottom grid
    // only keeps the real actions so delete can sit where copy-name used to.
    [specs addObject:@{@"key": @"delete", @"icon": @"trash", @"title": localize(@"account.action.delete", nil), @"destructive": @YES}];

    NSMutableArray<AccountActionTile *> *tiles = [NSMutableArray array];
    for (NSDictionary *spec in specs) {
        AccountActionTile *tile = [self tileForSpec:spec];
        [_actionsGrid addArrangedSubview:tile];
        [tiles addObject:tile];
    }
    _actionsGrid.hidden = tiles.count == 0;
    _actionTiles = tiles;
}

- (AccountActionTile *)tileForSpec:(NSDictionary *)spec {
    AccountActionTile *tile = [[AccountActionTile alloc] initWithKey:spec[@"key"]
                                                                icon:spec[@"icon"]
                                                               title:spec[@"title"]
                                                         destructive:[spec[@"destructive"] boolValue]];
    [tile addTarget:self action:@selector(actionTileTapped:) forControlEvents:UIControlEventTouchUpInside];
    return tile;
}

- (void)actionTileTapped:(AccountActionTile *)sender {
    if (self.onAction && _account) self.onAction(sender.actionKey, _account);
}

- (void)copyNameTapped {
    if (self.onCopyName && _account) self.onCopyName(_account);
}

- (void)copyUUIDTapped {
    if (self.onCopyUUID && _account) self.onCopyUUID(_account);
}

- (void)reloadSkinPreview {
    NSDictionary *account = _account;
    if (!account) return;
    NSString *username = account[@"username"] ?: @"";
    BOOL useLocalModel = AccountIsLocal(account) || AccountIsDemo(account);
    Skin3DModel model = useLocalModel
        ? ([SkinTextureManager localPrefersSlimForUsername:username] ? Skin3DModelSlim : Skin3DModelClassic)
        : Skin3DModelAuto;

    __weak typeof(self) weakSelf = self;
    [[SkinTextureManager shared] skinImageForAccount:account completion:^(UIImage * _Nullable image) {
        if (!weakSelf) return;
        if (![weakSelf.account[@"username"] isEqual:username]) return;
        [weakSelf.skin3D setSkinImage:image model:model];
    }];

    if (!AccountIsPremium(account) || AccountIsDemo(account)) {
        [_skin3D setCapeImage:nil];
        return;
    }
    [[SkinTextureManager shared] capeImageForAccount:account completion:^(UIImage * _Nullable image) {
        if (!weakSelf) return;
        if (![weakSelf.account[@"username"] isEqual:username]) return;
        [weakSelf.skin3D setCapeImage:image];
    }];
}

- (void)playTapped {
    if (!_account) return;
    _playButton.selected = !_playButton.selected;
    _skin3D.animation = _playButton.selected ? Skin3DAnimationWalk : Skin3DAnimationIdle;
    [self updatePlayButton];
    [HapticManager.shared play:HapticTypeSelection];
}

- (void)rotateTapped {
    BOOL on = !_rotateButton.selected;
    _rotateButton.selected = on;
    _skin3D.autoRotate = on;
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"account.auto_rotate"];
    [self updateRotateButton];
    [HapticManager.shared play:HapticTypeSelection];
}

- (void)sizeSliderChanged:(UISlider *)sender {
    CGFloat width = round(sender.value);
    _sizeValueLabel.text = [NSString stringWithFormat:@"%d", (int)width];
    [[NSUserDefaults standardUserDefaults] setDouble:width forKey:@"account.render_width"];
    _skin3D.previewSize = width;
}

- (void)updatePlayButton {
    UIImage *image = [UIImage systemImageNamed:_playButton.selected ? @"pause.fill" : @"play.fill"];
    [_playButton setImage:image forState:UIControlStateNormal];
    _playButton.accessibilityLabel = localize(@"account.play_animation", nil);
    _playButton.accessibilityTraits = UIAccessibilityTraitButton | (_playButton.selected ? UIAccessibilityTraitSelected : 0);
}

- (void)updateRotateButton {
    ThemeManager *theme = ThemeManager.shared;
    BOOL on = _rotateButton.selected;
    _rotateButton.tintColor = on ? AccountAccentInk(theme.accentColor) : theme.primaryTextColor;
    _rotateButton.backgroundColor = on
        ? AccountAccentSoft(theme.accentColor)
        : [theme.primaryTextColor colorWithAlphaComponent:0.14];
    _rotateButton.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
}

- (void)refreshTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.backgroundColor = theme.cardBackgroundColor;
    self.layer.borderColor = theme.separatorColor.CGColor;

    _stageView.backgroundColor = AccountAccentSoft(theme.accentColor);
    _stageView.layer.borderWidth = 0.5;
    _stageView.layer.borderColor = theme.separatorColor.CGColor;
    _nameLabel.textColor = theme.primaryTextColor;
    _nameCopyButton.tintColor = theme.secondaryTextColor;
    _kindLabel.textColor = theme.secondaryTextColor;
    _uuidChip.backgroundColor = AccountBlendColor(theme.primaryTextColor, theme.cardBackgroundColor, 0.05);
    _uuidChip.layer.borderColor = theme.separatorColor.CGColor;
    _uuidLabel.textColor = theme.secondaryTextColor;
    _uuidCopyButton.tintColor = theme.accentColor;

    _playButton.tintColor = theme.primaryTextColor;
    _playButton.backgroundColor = [theme.primaryTextColor colorWithAlphaComponent:0.14];
    [self updatePlayButton];
    [self updateRotateButton];

    _sizeTitleLabel.textColor = theme.secondaryTextColor;
    _sizeValueLabel.textColor = theme.secondaryTextColor;
    _sizeSlider.minimumTrackTintColor = theme.accentColor;
    _sizeSlider.maximumTrackTintColor = theme.separatorColor;
    _sizeSlider.thumbTintColor = theme.accentColor;
    _sizeSeparator.backgroundColor = theme.separatorColor;

    for (AccountActionTile *tile in _actionTiles) {
        [tile refreshTheme];
    }
}

@end

#pragma mark - AccountViewController

@interface AccountViewController () <WKNavigationDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, strong, nullable) NSArray<NSDictionary *> *accounts;
@property (nonatomic, strong, nullable) NSDictionary *activeAccount;
@property (nonatomic, strong, nullable) NSDictionary *selectedAccount;

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *addButton;

@property (nonatomic, strong) UIScrollView *pageScroll;
@property (nonatomic, strong) UIView *contentView;
@property (nonatomic, strong) UIStackView *rootStack;
@property (nonatomic, strong) UIStackView *panelsStack;
@property (nonatomic, strong) AccountListPanel *listPanel;
@property (nonatomic, strong) AccountDetailPanel *detailPanel;

@property (nonatomic, strong) UIView *emptyView;
@property (nonatomic, strong) UILabel *emptyTitleLabel;

@property (nonatomic, strong, nullable) NSLayoutConstraint *contentHeightWideConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *detailWidthConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *headerLeadingConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *headerTrailingConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *headerTopConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *backWidthConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *backHeightConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *addHeightConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *pageTopConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *addCenterYConstraint;
@property (nonatomic, strong, nullable) NSLayoutConstraint *titleTrailingToAddConstraint;

@property (nonatomic, assign) BOOL wideLayout;
@property (nonatomic, assign) BOOL compactAddButton;
@property (nonatomic, assign) BOOL lowLandscape;
@property (nonatomic, assign) BOOL layoutInitialized;
@property (nonatomic, assign) CGFloat layoutMargin;

@property (nonatomic, strong, nullable) NSString *pendingSkinVariant;
@property (nonatomic, strong, nullable) NSDictionary *pendingSkinAccount;
@property (nonatomic, strong, nullable) UIView *loginOverlay;
@property (nonatomic, strong, nullable) WKWebView *loginWebView;
@property (nonatomic, assign) BOOL elyOAuthFlowActive;
@end

@implementation AccountViewController

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ThemeManager.shared.contentBackgroundColor;
    [AmethystBlurView installInView:self.view];

    [self buildHeader];
    [self buildContent];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyTheme) name:ThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChangeFrame:) name:UIKeyboardWillChangeFrameNotification object:nil];

    [self reloadContent];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateLayoutMode];
}

#pragma mark - Layout

- (void)buildHeader {
    _headerView = [[UIView alloc] init];
    _headerView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_headerView];

    _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _backButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    _backButton.layer.cornerRadius = 18;
    _backButton.accessibilityLabel = localize(@"Back", nil);
    [_backButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_backButton];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.text = localize(@"account.screen.title", nil);
    _titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightSemibold];
    _titleLabel.numberOfLines = 1;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.adjustsFontSizeToFitWidth = YES;
    _titleLabel.minimumScaleFactor = 0.8;

    UIStackView *titleStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel]];
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    titleStack.axis = UILayoutConstraintAxisVertical;
    titleStack.alignment = UIStackViewAlignmentLeading;
    titleStack.spacing = 0;
    [_headerView addSubview:titleStack];

    _addButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _addButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_addButton setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
    [_addButton setTitle:localize(@"account.add", nil) forState:UIControlStateNormal];
    _addButton.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    _addButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _addButton.titleLabel.minimumScaleFactor = 0.85;
    _addButton.layer.cornerRadius = 8;
    _addButton.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    _addButton.imageEdgeInsets = UIEdgeInsetsMake(0, -4, 0, 4);
    _addButton.titleEdgeInsets = UIEdgeInsetsMake(0, 4, 0, -4);
    _addButton.accessibilityLabel = localize(@"account.add", nil);
    [_addButton addTarget:self action:@selector(addAccountTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_addButton];

    _headerLeadingConstraint = [_headerView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24];
    _headerLeadingConstraint.priority = 999;
    _headerTrailingConstraint = [_headerView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24];
    _headerTrailingConstraint.priority = 999;

    _headerTopConstraint = [_headerView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8];
    _backWidthConstraint = [_backButton.widthAnchor constraintEqualToConstant:36];
    _backHeightConstraint = [_backButton.heightAnchor constraintEqualToConstant:36];
    _addHeightConstraint = [_addButton.heightAnchor constraintEqualToConstant:36];

    _addCenterYConstraint = [_addButton.centerYAnchor constraintEqualToAnchor:titleStack.centerYAnchor];
    _titleTrailingToAddConstraint = [titleStack.trailingAnchor constraintLessThanOrEqualToAnchor:_addButton.leadingAnchor constant:-12];

    NSLayoutConstraint *headerBottomTitle = [_headerView.bottomAnchor constraintEqualToAnchor:titleStack.bottomAnchor];
    headerBottomTitle.priority = 750;

    [NSLayoutConstraint activateConstraints:@[
        _headerTopConstraint,
        [_headerView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        _headerLeadingConstraint,
        _headerTrailingConstraint,

        [_backButton.leadingAnchor constraintEqualToAnchor:_headerView.leadingAnchor],
        [_backButton.centerYAnchor constraintEqualToAnchor:titleStack.centerYAnchor],
        _backWidthConstraint,
        _backHeightConstraint,

        [titleStack.topAnchor constraintEqualToAnchor:_headerView.topAnchor],
        [titleStack.leadingAnchor constraintEqualToAnchor:_backButton.trailingAnchor constant:10],
        [titleStack.trailingAnchor constraintLessThanOrEqualToAnchor:_headerView.trailingAnchor],
        _titleTrailingToAddConstraint,

        [_addButton.trailingAnchor constraintEqualToAnchor:_headerView.trailingAnchor],
        _addHeightConstraint,
        [_addButton.widthAnchor constraintGreaterThanOrEqualToConstant:36],
        _addCenterYConstraint,

        [_headerView.bottomAnchor constraintGreaterThanOrEqualToAnchor:titleStack.bottomAnchor],
        [_headerView.bottomAnchor constraintGreaterThanOrEqualToAnchor:_addButton.bottomAnchor],
        [_headerView.bottomAnchor constraintGreaterThanOrEqualToAnchor:_backButton.bottomAnchor],
        headerBottomTitle,
    ]];
}

- (void)buildContent {
    _pageScroll = [[UIScrollView alloc] init];
    _pageScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _pageScroll.alwaysBounceVertical = NO;
    _pageScroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    _pageScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:_pageScroll];

    _contentView = [[UIView alloc] init];
    _contentView.translatesAutoresizingMaskIntoConstraints = NO;
    [_pageScroll addSubview:_contentView];

    _rootStack = [[UIStackView alloc] init];
    _rootStack.translatesAutoresizingMaskIntoConstraints = NO;
    _rootStack.axis = UILayoutConstraintAxisVertical;
    _rootStack.alignment = UIStackViewAlignmentFill;
    _rootStack.spacing = 0;
    [_contentView addSubview:_rootStack];

    _contentHeightWideConstraint = [_contentView.heightAnchor constraintEqualToAnchor:_pageScroll.frameLayoutGuide.heightAnchor];
    _pageTopConstraint = [_pageScroll.topAnchor constraintEqualToAnchor:_headerView.bottomAnchor constant:16];

    [NSLayoutConstraint activateConstraints:@[
        _pageTopConstraint,
        [_pageScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_pageScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_pageScroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],

        [_contentView.topAnchor constraintEqualToAnchor:_pageScroll.contentLayoutGuide.topAnchor],
        [_contentView.leadingAnchor constraintEqualToAnchor:_pageScroll.contentLayoutGuide.leadingAnchor],
        [_contentView.trailingAnchor constraintEqualToAnchor:_pageScroll.contentLayoutGuide.trailingAnchor],
        [_contentView.bottomAnchor constraintEqualToAnchor:_pageScroll.contentLayoutGuide.bottomAnchor],
        [_contentView.widthAnchor constraintEqualToAnchor:_pageScroll.frameLayoutGuide.widthAnchor],

        [_rootStack.topAnchor constraintEqualToAnchor:_contentView.topAnchor],
        [_rootStack.leadingAnchor constraintEqualToAnchor:_contentView.leadingAnchor],
        [_rootStack.trailingAnchor constraintEqualToAnchor:_contentView.trailingAnchor],
        [_rootStack.bottomAnchor constraintEqualToAnchor:_contentView.bottomAnchor constant:-16],
    ]];

    _panelsStack = [[UIStackView alloc] init];
    _panelsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _panelsStack.axis = UILayoutConstraintAxisVertical;
    _panelsStack.alignment = UIStackViewAlignmentFill;
    _panelsStack.spacing = 16;
    _panelsStack.hidden = YES;
    [_rootStack addArrangedSubview:_panelsStack];

    _listPanel = [[AccountListPanel alloc] initWithFrame:CGRectZero];
    __weak typeof(self) weakSelf = self;
    _listPanel.onSelect = ^(NSDictionary *account) {
        [weakSelf selectAccount:account];
    };
    _listPanel.onUse = ^(NSDictionary *account) {
        [weakSelf activateAccount:account];
    };
    _listPanel.onAction = ^(NSString *action, NSDictionary *account) {
        [weakSelf handleAccountAction:action account:account];
    };
    [_panelsStack addArrangedSubview:_listPanel];

    _detailPanel = [[AccountDetailPanel alloc] initWithFrame:CGRectZero];
    _detailPanel.onAction = ^(NSString *action, NSDictionary *account) {
        [weakSelf handleAccountAction:action account:account];
    };
    _detailPanel.onCopyName = ^(NSDictionary *account) {
        [weakSelf copyNameForAccount:account];
    };
    _detailPanel.onCopyUUID = ^(NSDictionary *account) {
        [weakSelf copyUUIDForAccount:account];
    };
    [_panelsStack addArrangedSubview:_detailPanel];

    // Give the list side a little more room while both panels keep stretching
    // with the viewport; subtracting half the stack spacing keeps the gap exact.
    _detailWidthConstraint = [_detailPanel.widthAnchor constraintEqualToAnchor:_panelsStack.widthAnchor
                                                                    multiplier:0.48
                                                                      constant:-8.0];
    _detailWidthConstraint.active = NO;

    [_listPanel setCompactMode:YES];
    [_detailPanel setCompactMode:YES];
    [_detailPanel setLowLandscape:NO];

    [self buildEmptyView];
    [_rootStack addArrangedSubview:_emptyView];
    _emptyView.hidden = YES;
}

- (void)buildEmptyView {
    _emptyView = [[UIView alloc] init];
    _emptyView.translatesAutoresizingMaskIntoConstraints = NO;

    _emptyTitleLabel = [[UILabel alloc] init];
    _emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyTitleLabel.text = localize(@"account.empty_title", nil);
    _emptyTitleLabel.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    _emptyTitleLabel.textAlignment = NSTextAlignmentCenter;
    _emptyTitleLabel.numberOfLines = 0;

    UIStackView *inner = [[UIStackView alloc] initWithArrangedSubviews:@[_emptyTitleLabel]];
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    inner.axis = UILayoutConstraintAxisVertical;
    inner.alignment = UIStackViewAlignmentFill;
    inner.spacing = 0;
    [_emptyView addSubview:inner];

    NSLayoutConstraint *innerWidth = [inner.widthAnchor constraintEqualToAnchor:_emptyView.widthAnchor constant:-32];
    innerWidth.priority = 999;
    NSLayoutConstraint *innerBottom = [inner.bottomAnchor constraintEqualToAnchor:_emptyView.bottomAnchor constant:-24];
    innerBottom.priority = 750;

    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:_emptyView.topAnchor constant:24],
        [inner.centerXAnchor constraintEqualToAnchor:_emptyView.centerXAnchor],
        [inner.leadingAnchor constraintGreaterThanOrEqualToAnchor:_emptyView.leadingAnchor constant:16],
        [inner.trailingAnchor constraintLessThanOrEqualToAnchor:_emptyView.trailingAnchor constant:-16],
        [inner.widthAnchor constraintLessThanOrEqualToConstant:520],
        innerWidth,
        [inner.bottomAnchor constraintLessThanOrEqualToAnchor:_emptyView.bottomAnchor constant:-24],
        innerBottom,
    ]];
}

- (void)updateLayoutMode {
    if (!self.isViewLoaded) return;
    CGFloat width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;
    if (width <= 0 || height <= 0) return;

    BOOL low = width >= 700 && height <= 640 && width > height;
    BOOL wide = width >= 900 || low;
    CGFloat margin = low ? 12.0 : MAX(12.0, MIN(24.0, width * 0.022));
    BOOL compactAdd = width < 360;

    BOOL modeChanged = !_layoutInitialized || wide != _wideLayout;
    BOOL lowChanged = !_layoutInitialized || low != _lowLandscape;
    BOOL addChanged = !_layoutInitialized || compactAdd != _compactAddButton;
    _layoutInitialized = YES;
    _wideLayout = wide;
    _lowLandscape = low;
    _compactAddButton = compactAdd;
    _layoutMargin = margin;

    _headerLeadingConstraint.constant = margin;
    _headerTrailingConstraint.constant = -margin;
    _panelsStack.spacing = low ? 12 : 16;
    _detailWidthConstraint.constant = -(_panelsStack.spacing * 0.5);

    // Compact, nav-bar-sized header on phones; the old fixed 22pt title plus
    // 36pt controls read as an oversized top bar on small screens.
    BOOL phone = width < 700;
    CGFloat headerControl = low ? 30.0 : (phone ? 32.0 : 34.0);
    _headerTopConstraint.constant = low ? 2.0 : (phone ? 4.0 : 8.0);
    _pageTopConstraint.constant = low ? 12.0 : (phone ? 14.0 : 22.0);
    _backWidthConstraint.constant = headerControl;
    _backHeightConstraint.constant = headerControl;
    _addHeightConstraint.constant = headerControl;
    _backButton.layer.cornerRadius = headerControl / 2.0;
    _titleLabel.font = [UIFont systemFontOfSize:(low ? 17.0 : (phone ? 19.0 : 21.0)) weight:UIFontWeightSemibold];
    _addButton.titleLabel.font = [UIFont systemFontOfSize:(phone ? 12.0 : 13.0) weight:UIFontWeightSemibold];
    _addButton.layer.cornerRadius = phone ? 8.0 : 9.0;

    if (modeChanged) {
        _panelsStack.axis = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
        _detailWidthConstraint.active = wide;
        [_listPanel setCompactMode:!wide];
        [_detailPanel setCompactMode:!wide];
        _pageScroll.scrollEnabled = !wide;
        _pageScroll.showsVerticalScrollIndicator = !wide;
    }
    // Only stretch the page to the viewport when there is a two-column panel
    // to fill; the empty state stays compact right under the header instead
    // of floating in a huge blank area.
    _contentHeightWideConstraint.active = wide && _accounts.count > 0;
    if (addChanged) {
        [_addButton setTitle:(compactAdd ? @"" : localize(@"account.add", nil)) forState:UIControlStateNormal];
        _addButton.contentEdgeInsets = compactAdd ? UIEdgeInsetsZero : UIEdgeInsetsMake(0, 12, 0, 12);
        _addButton.imageEdgeInsets = compactAdd ? UIEdgeInsetsZero : UIEdgeInsetsMake(0, -4, 0, 4);
        _addButton.titleEdgeInsets = compactAdd ? UIEdgeInsetsZero : UIEdgeInsetsMake(0, 4, 0, -4);
    }
    [_detailPanel setLowLandscape:low];
}

- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    if (!_listPanel || _panelsStack.hidden || _wideLayout) return;
    CGRect rect = [_pageScroll convertRect:_listPanel.searchField.bounds fromView:_listPanel.searchField];
    [_pageScroll scrollRectToVisible:CGRectInset(rect, 0, -12) animated:YES];
}

#pragma mark - Accounts

- (NSArray<NSDictionary *> *)allAccounts {
    NSMutableArray<NSDictionary *> *accounts = [NSMutableArray array];
    NSString *dir = amethyst_hidden_dir(@"accounts");
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *file in files) {
        if (![file hasSuffix:@".json"]) continue;
        NSMutableDictionary *data = parseJSONFromFile([dir stringByAppendingPathComponent:file]);
        if (![data isKindOfClass:NSMutableDictionary.class] || data[@"NSErrorObject"] != nil) continue;
        NSString *username = data[@"username"];
        if (![username isKindOfClass:NSString.class] || !AccountFileNameIsValid(username)) continue;
        [accounts addObject:data];
    }
    [accounts sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [(a[@"username"] ?: @"") localizedCaseInsensitiveCompare:(b[@"username"] ?: @"")];
    }];
    return accounts;
}

- (nullable NSDictionary *)loadActiveAccount {
    NSArray<NSDictionary *> *accounts = [self allAccounts];
    id raw = getPrefObject(@"internal.selected_account");
    NSString *selected = [raw isKindOfClass:NSString.class] ? (NSString *)raw : nil;

    if ([raw isKindOfClass:NSString.class]) {
        if (selected.length == 0) return nil;
        for (NSDictionary *account in accounts) {
            if ([account[@"username"] isEqualToString:selected]) return account;
        }
    }

    if (accounts.count == 0) return nil;
    NSDictionary *fallback = accounts.firstObject;
    NSString *name = fallback[@"username"];
    if (name.length == 0) return nil;
    [BaseAuthenticator loadSavedName:name];
    setPrefObject(@"internal.selected_account", name);
    return fallback;
}

- (void)reloadContent {
    _accounts = [self allAccounts];
    _activeAccount = [self loadActiveAccount];
    _selectedAccount = _activeAccount ?: _accounts.firstObject;
    [self refreshPanels];
}

- (void)reloadContentPreservingSelection:(nullable NSString *)preferred {
    NSString *keep = preferred.length > 0 ? preferred : _selectedAccount[@"username"];
    _accounts = [self allAccounts];
    _activeAccount = [self loadActiveAccount];

    NSDictionary *match = nil;
    if (keep.length > 0) {
        for (NSDictionary *account in _accounts) {
            if ([account[@"username"] isEqualToString:keep]) {
                match = account;
                break;
            }
        }
    }
    if (!match) match = _activeAccount ?: _accounts.firstObject;
    _selectedAccount = match;
    [self refreshPanels];
}

- (void)refreshPanels {
    BOOL hasAccounts = _accounts.count > 0;
    _panelsStack.hidden = !hasAccounts;
    _emptyView.hidden = hasAccounts;

    if (hasAccounts) {
        [_listPanel setAccounts:_accounts
                 activeUsername:_activeAccount[@"username"]
               selectedUsername:_selectedAccount[@"username"]];
        [_detailPanel updateWithAccount:_selectedAccount active:[self isAccountActive:_selectedAccount]];
    } else {
        _selectedAccount = nil;
        [_detailPanel updateWithAccount:nil active:NO];
    }
    [self applyTheme];
    [self updateLayoutMode];
}

- (BOOL)isAccountActive:(nullable NSDictionary *)account {
    if (!_activeAccount || !account) return NO;
    return [_activeAccount[@"username"] isEqual:account[@"username"]];
}

- (void)selectAccount:(nullable NSDictionary *)account {
    if (!account) return;
    NSString *username = account[@"username"];
    if (![username isKindOfClass:NSString.class] || username.length == 0) return;
    if (_selectedAccount && [_selectedAccount[@"username"] isEqual:username]) return;

    [self.view endEditing:YES];
    _selectedAccount = account;
    [_listPanel setSelectedUsername:username];
    [_detailPanel updateWithAccount:account active:[self isAccountActive:account]];
    [HapticManager.shared play:HapticTypeSelection];
}

- (void)activateAccount:(nullable NSDictionary *)account {
    if (!account) return;
    NSString *username = account[@"username"];
    if (![username isKindOfClass:NSString.class] || username.length == 0) return;
    if ([self isAccountActive:account]) return;

    id auth = [BaseAuthenticator loadSavedName:username];
    if (!auth) {
        showDialog(localize(@"Error", nil), @"Could not load the account file.");
        return;
    }

    setPrefObject(@"internal.selected_account", username);
    _activeAccount = account;
    _selectedAccount = account;
    [_listPanel setActiveUsername:username];
    [_listPanel setSelectedUsername:username];
    [_detailPanel updateWithAccount:account active:YES];
    [HapticManager.shared play:HapticTypeSuccess];
    [ErrorPresenter showToast:[NSString stringWithFormat:localize(@"account.selected_toast", nil), username] success:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
}

- (void)handleAccountAction:(NSString *)action account:(NSDictionary *)account {
    if (!account) return;
    if ([action isEqualToString:@"copy-name"]) {
        [self copyNameForAccount:account];
        return;
    }
    if ([action isEqualToString:@"copy-uuid"]) {
        [self copyUUIDForAccount:account];
        return;
    }

    if ([action isEqualToString:@"rename"]) {
        [self renameAccount:account];
    } else if ([action isEqualToString:@"skin"]) {
        [self changeSkinForAccount:account];
    } else if ([action isEqualToString:@"cape"]) {
        [self changeCapeForAccount:account];
    } else if ([action isEqualToString:@"delete"]) {
        [self confirmDeleteAccount:account];
    }
}

- (void)copyNameForAccount:(NSDictionary *)account {
    NSString *name = account[@"username"] ?: @"";
    if (name.length == 0) return;
    [UIPasteboard generalPasteboard].string = name;
    [HapticManager.shared play:HapticTypeSuccess];
    [ErrorPresenter showToast:localize(@"account.name_copied", nil) success:YES];
}

- (void)copyUUIDForAccount:(NSDictionary *)account {
    if (!AccountHasUUID(account)) return;
    [UIPasteboard generalPasteboard].string = account[@"profileId"];
    [HapticManager.shared play:HapticTypeSuccess];
    [ErrorPresenter showToast:localize(@"account.screen.uuid_copied", nil) success:YES];
}

#pragma mark - Theme

- (void)applyTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.contentBackgroundColor;
    _pageScroll.backgroundColor = theme.contentBackgroundColor;
    _contentView.backgroundColor = theme.contentBackgroundColor;
    _titleLabel.textColor = theme.primaryTextColor;
    _backButton.tintColor = theme.primaryTextColor;
    _backButton.backgroundColor = [theme.primaryTextColor colorWithAlphaComponent:0.10];

    UIColor *contrast = [theme contrastTextColorForBackground:theme.accentColor];
    _addButton.backgroundColor = theme.accentColor;
    _addButton.tintColor = contrast;
    [_addButton setTitleColor:contrast forState:UIControlStateNormal];

    _emptyTitleLabel.textColor = theme.primaryTextColor;

    [_listPanel refreshTheme];
    [_detailPanel refreshTheme];
}

#pragma mark - Helpers

- (UIView *)cardContainer {
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    card.layer.cornerRadius = 14;
    card.layer.borderWidth = 1;
    card.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
    card.clipsToBounds = YES;
    return card;
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Account actions

- (void)addAccountTapped {
    [AppSheet showOptionsWithTitle:localize(@"account.add", nil)
                           message:nil
                           options:@[
        @{@"title": localize(@"account.login.ms", nil), @"subtitle": localize(@"account.login.ms_desc", nil), @"icon": @"gamecontroller.fill"},
        @{@"title": localize(@"account.login.ely", nil), @"subtitle": localize(@"account.login.ely_desc", nil), @"icon": @"globe"},
        @{@"title": localize(@"account.login.offline", nil), @"subtitle": localize(@"account.login.offline_desc", nil), @"icon": @"person.fill"},
    ]
                     selectedIndex:NSNotFound
                         selection:^(NSInteger idx) {
        if (idx == 0) {
            [self startMicrosoftLogin];
        } else if (idx == 1) {
            [self startElyLogin];
        } else {
            [self startOfflineLogin];
        }
    }];
}

- (void)confirmDeleteAccount:(NSDictionary *)account {
    if (!account) return;
    NSString *username = account[@"username"] ?: @"";
    [AppSheet showConfirmWithTitle:localize(@"account.delete_title", nil)
                           message:[NSString stringWithFormat:localize(@"account.remove_confirm", nil), username]
                     confirmTitle:localize(@"Delete", nil)
                      destructive:YES
                        onConfirm:^{
        [self removeAccount:account];
    }];
}

- (void)renameAccount:(NSDictionary *)account {
    if (!account) return;
    NSString *oldName = account[@"username"] ?: @"";
    BOOL wasSelected = [_selectedAccount[@"username"] isEqual:oldName];
    [AppSheet showPromptWithTitle:localize(@"Edit", nil)
                          message:localize(@"account.screen.profile", nil)
                      placeholder:localize(@"account.username.placeholder", nil)
                      initialText:oldName
                        onConfirm:^(NSString *text) {
        NSString *name = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length == 0) {
            showDialog(localize(@"Error", nil), @"Name cannot be empty.");
            return;
        }
        if (!AccountFileNameIsValid(name)) {
            showDialog(localize(@"Error", nil), localize(@"account.invalid_file_name", nil));
            return;
        }
        if ([name isEqualToString:oldName]) return;
        NSString *oldPath = amethyst_hidden_path([NSString stringWithFormat:@"accounts/%@.json", oldName]);
        NSString *newPath = amethyst_hidden_path([NSString stringWithFormat:@"accounts/%@.json", name]);
        if ([[NSFileManager defaultManager] fileExistsAtPath:newPath]) {
            showDialog(localize(@"Error", nil), @"An account with that name already exists.");
            return;
        }
        NSMutableDictionary *data = parseJSONFromFile(oldPath);
        if (![data isKindOfClass:NSMutableDictionary.class] || data[@"NSErrorObject"] != nil) {
            showDialog(localize(@"Error", nil), @"Could not read the account file.");
            return;
        }
        data[@"username"] = name;
        NSError *saveError = saveJSONToFile(data, newPath);
        if (saveError) {
            showDialog(localize(@"Error", nil), saveError.localizedDescription ?: @"Could not save the account.");
            return;
        }
        [[NSFileManager defaultManager] removeItemAtPath:oldPath error:nil];
        id selectedRaw = getPrefObject(@"internal.selected_account");
        if ([selectedRaw isKindOfClass:NSString.class] && [selectedRaw isEqualToString:oldName]) {
            setPrefObject(@"internal.selected_account", name);
            [BaseAuthenticator loadSavedName:name];
        }
        NSString *oldModelKey = [NSString stringWithFormat:@"account.local_skin_model.%@", oldName.lowercaseString];
        NSString *newModelKey = [NSString stringWithFormat:@"account.local_skin_model.%@", name.lowercaseString];
        NSString *model = [[NSUserDefaults standardUserDefaults] stringForKey:oldModelKey];
        if (model.length > 0 && ![oldModelKey isEqualToString:newModelKey]) {
            [[NSUserDefaults standardUserDefaults] setObject:model forKey:newModelKey];
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:oldModelKey];
        }
        [self reloadContentPreservingSelection:(wasSelected ? name : nil)];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
        showDialog(localize(@"Success", nil), localize(@"account.name_updated", nil));
    }];
}

- (void)changeSkinForAccount:(NSDictionary *)account {
    if (!account) return;
    if (AccountIsLocal(account)) {
        showDialog(localize(@"account.action.skin", nil), @"Local accounts use the default skin.");
        return;
    }
    if (AccountIsDemo(account)) {
        NSString *username = account[@"username"] ?: @"";
        NSInteger current = [SkinTextureManager localPrefersSlimForUsername:username] ? 1 : 0;
        [AppSheet showOptionsWithTitle:localize(@"account.local_model_title", nil)
                               message:nil
                               options:@[
            @{@"title": @"Steve", @"icon": @"person"},
            @{@"title": @"Alex", @"icon": @"person.fill"},
        ]
                         selectedIndex:current
                             selection:^(NSInteger idx) {
            NSString *value = (idx == 1) ? @"alex" : @"steve";
            [[NSUserDefaults standardUserDefaults] setObject:value
                                                      forKey:[NSString stringWithFormat:@"account.local_skin_model.%@", username.lowercaseString]];
            if ([self.selectedAccount[@"username"] isEqual:username]) {
                [self.detailPanel reloadSkinPreview];
            }
            [HapticManager.shared play:HapticTypeSelection];
            [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
        }];
        return;
    }
    if (AccountIsEly(account) || !AccountIsPremium(account)) return;

    [AppSheet showOptionsWithTitle:localize(@"skin.model_title", nil)
                           message:localize(@"skin.choose_model_hint", nil)
                           options:@[
        @{@"title": localize(@"skin.model_classic", nil), @"icon": @"person"},
        @{@"title": localize(@"skin.model_slim", nil), @"icon": @"person.fill"},
    ]
                     selectedIndex:NSNotFound
                         selection:^(NSInteger idx) {
        self.pendingSkinVariant = (idx == 0) ? @"classic" : @"slim";
        self.pendingSkinAccount = account;
        [self presentSkinPicker];
    }];
}

- (void)changeCapeForAccount:(NSDictionary *)account {
    if (!account) return;
    if (AccountIsEly(account)) {
        showDialog(localize(@"cape.change", nil),
            @"Ely.by manages capes centrally: players cannot equip, upload or change capes themselves. Capes are granted automatically by the Ely.by system and show up on your character automatically.");
        return;
    }
    if (!AccountIsPremium(account) || AccountIsDemo(account)) return;

    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showInView:self.view title:localize(@"progress.loading_capes", nil)];
    __weak typeof(self) weakSelf = self;
    [self ensureFreshMSTokenForAccount:account completion:^(NSString *accessToken) {
        if (accessToken.length == 0) {
            [overlay dismiss];
            showDialog(localize(@"Error", nil), @"Failed to retrieve access token. Please re-login.");
            return;
        }
        NSDictionary *headers = @{ @"Authorization": [NSString stringWithFormat:@"Bearer %@", accessToken] };
        [[AFHTTPSessionManager manager] GET:@"https://api.minecraftservices.com/minecraft/profile" parameters:nil headers:headers progress:nil success:^(NSURLSessionDataTask *task, NSDictionary *response) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [overlay dismiss];
                if (!weakSelf) return;
                [weakSelf presentCapePickerWithProfile:response account:account accessToken:accessToken];
            });
        } failure:^(NSURLSessionDataTask *task, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [overlay dismiss];
                showDialog(localize(@"Error", nil), error.localizedDescription ?: @"Failed to fetch profile.");
            });
        }];
    }];
}

- (void)removeAccount:(NSDictionary *)account {
    NSString *username = account[@"username"];
    if (!AccountFileNameIsValid(username)) return;
    NSString *path = amethyst_hidden_path([NSString stringWithFormat:@"accounts/%@.json", username]);
    NSError *removeError = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:path error:&removeError] && removeError.code != NSFileNoSuchFileError) {
        showDialog(localize(@"Error", nil), removeError.localizedDescription ?: @"Could not remove the account file.");
        return;
    }

    id selectedRaw = getPrefObject(@"internal.selected_account");
    if ([selectedRaw isKindOfClass:NSString.class] && [selectedRaw isEqualToString:username]) {
        BaseAuthenticator.current = nil;
        setPrefObject(@"internal.selected_account", @"");
    }
    NSString *xuid = account[@"xuid"];
    if (xuid) [MicrosoftAuthenticator clearTokenDataOfProfile:xuid];
    if (AccountIsEly(account)) {
        [ElyAuthenticator invalidateAccessToken:account[@"accessToken"] clientToken:account[@"clientToken"]];
        NSString *elyProfileId = account[@"profileId"];
        if (elyProfileId.length > 0) [ElyAuthenticator clearTokenDataOfProfile:elyProfileId];
    }
    [[SkinTextureManager shared] evictCachedSkinForAccount:account];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:[NSString stringWithFormat:@"account.local_skin_model.%@", username.lowercaseString]];
    [HapticManager.shared play:HapticTypeSuccess];
    [self reloadContentPreservingSelection:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
}

#pragma mark - Login

- (void)startMicrosoftLogin {
    _elyOAuthFlowActive = NO;
    NSString *authURL = @"https://login.live.com/oauth20_authorize.srf?client_id=00000000402b5328&response_type=code&redirect_uri=https://login.live.com/oauth20_desktop.srf&scope=service::user.auth.xboxlive.com::MBI_SSL";
    [self presentLoginOverlayWithURL:[NSURL URLWithString:authURL] title:@"Microsoft Login"];
}

- (void)startElyLogin {
    [AppSheet showOptionsWithTitle:localize(@"account.login.ely", nil)
                           message:localize(@"account.login.ely_choose", nil)
                           options:@[
                               @{@"title": localize(@"account.login.ely_browser", nil), @"icon": @"safari"},
                               @{@"title": localize(@"account.login.ely_password", nil), @"icon": @"key.fill"},
                           ]
                     selectedIndex:NSNotFound
                         selection:^(NSInteger idx) {
                             if (idx == 0) {
                                 [self startElyBrowserLogin];
                             } else {
                                 [self startElyPasswordLogin];
                             }
                         }];
}

- (void)startElyBrowserLogin {
    NSURL *url = [ElyAuthenticator oauthAuthorizeURL];
    if (!url) {
        showDialog(@"Ely.by OAuth2 Not Configured",
            @"Register an application at https://account.ely.by/dev/applications/new, then set WITCH_ELY_OAUTH_CLIENT_ID and WITCH_ELY_OAUTH_CLIENT_SECRET in Natives/Config/WitchConfig.h.");
        return;
    }
    _elyOAuthFlowActive = YES;
    [self presentLoginOverlayWithURL:url title:@"Ely.by Login"];
}

- (void)startElyPasswordLogin {
    [AppSheet showPrompt2WithTitle:localize(@"account.login.ely", nil)
                           message:localize(@"account.login.ely_password", nil)
                      placeholder1:localize(@"account.ely.placeholder", nil)
                      placeholder2:localize(@"account.password.placeholder", nil)
                      secureSecond:YES
                         onConfirm:^(NSString *login, NSString *password) {
                             NSString *trimmed = [login stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                             if (trimmed.length == 0 || password.length == 0) {
                                 showDialog(localize(@"Error", nil), @"Please enter your Ely.by email/username and password.");
                                 return;
                             }
                             [self elyLoginWithLogin:trimmed password:password totp:nil];
                         }];
}

- (void)elyLoginWithLogin:(NSString *)login password:(NSString *)password totp:(nullable NSString *)totp {
    ElyAuthenticator *auth = [[ElyAuthenticator alloc] initWithCredentials:login password:password totp:totp];
    [auth loginWithCallback:^(id status, BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([status isKindOfClass:NSString.class] && [status isEqualToString:@"TOTP_REQUIRED"]) {
                [self promptElyTOTPWithLogin:login password:password];
                return;
            }
            if (!success) {
                showDialog(localize(@"Error", nil), [self messageFromStatus:status]);
                return;
            }
            [self completeLoginWithAuthenticator:auth message:[NSString stringWithFormat:localize(@"account.login_success", nil), auth.authData[@"username"] ?: @"Unknown"]];
        });
    }];
}

- (void)promptElyTOTPWithLogin:(NSString *)login password:(NSString *)password {
    [AppSheet showPromptWithTitle:localize(@"account.2fa_title", nil)
                          message:localize(@"account.2fa_message", nil)
                      placeholder:@"123456"
                      initialText:@""
                        onConfirm:^(NSString *code) {
        NSString *trimmed = [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        [self elyLoginWithLogin:login password:password totp:trimmed];
    }];
}

- (void)startOfflineLogin {
    [AppSheet showPromptWithTitle:localize(@"account.login.offline", nil)
                          message:localize(@"account.offline_hint", nil)
                      placeholder:localize(@"account.username.placeholder", nil)
                      initialText:@"Player"
                        onConfirm:^(NSString *text) {
                            NSString *name = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                            if (![self isValidOfflineName:name]) {
                                showDialog(localize(@"Error", nil), localize(@"account.invalid_name", nil));
                                return;
                            }
                            if ([[NSFileManager defaultManager] fileExistsAtPath:amethyst_hidden_path([NSString stringWithFormat:@"accounts/%@.json", name])]) {
                                showDialog(localize(@"Error", nil), @"An account with that name already exists.");
                                return;
                            }
                            LocalAuthenticator *auth = [[LocalAuthenticator alloc] initWithInput:name];
                            [auth loginWithCallback:^(id status, BOOL success) {
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    if (!success) {
                                        showDialog(localize(@"Error", nil), [self messageFromStatus:status]);
                                        return;
                                    }
                                    [self completeLoginWithAuthenticator:auth message:[NSString stringWithFormat:localize(@"account.login_success", nil), name]];
                                });
                            }];
                        }];
}

- (BOOL)isValidOfflineName:(NSString *)name {
    if (name.length < 3 || name.length > 16) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"];
    return [name rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

- (NSString *)messageFromStatus:(id)status {
    if ([status isKindOfClass:NSError.class]) return [(NSError *)status localizedDescription];
    if ([status isKindOfClass:NSString.class] && [status length] > 0) return status;
    return @"Login failed.";
}

- (void)completeLoginWithAuthenticator:(BaseAuthenticator *)auth message:(NSString *)message {
    NSString *username = auth.authData[@"username"] ?: @"";
    if (username.length == 0) {
        showDialog(localize(@"Error", nil), @"Login succeeded but the account has no username.");
        return;
    }
    if (!AccountFileNameIsValid(username)) {
        showDialog(localize(@"Error", nil), localize(@"account.invalid_file_name", nil));
        return;
    }
    BaseAuthenticator.current = auth;
    setPrefObject(@"internal.selected_account", username);
    [HapticManager.shared play:HapticTypeSuccess];
    [self reloadContent];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
    showDialog(localize(@"Success", nil), message);
}

#pragma mark - Login web view

- (void)presentLoginOverlayWithURL:(NSURL *)url title:(NSString *)title {
    [self dismissLoginOverlay];
    if (!url) return;

    UIView *overlay = [[UIView alloc] init];
    overlay.translatesAutoresizingMaskIntoConstraints = NO;
    overlay.backgroundColor = ThemeManager.shared.contentBackgroundColor;
    [AmethystBlurView installInView:overlay];
    [self.view addSubview:overlay];
    _loginOverlay = overlay;

    UIView *topBar = [[UIView alloc] init];
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    topBar.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    [overlay addSubview:topBar];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [close setTitle:localize(@"Cancel", nil) forState:UIControlStateNormal];
    close.tintColor = ThemeManager.shared.accentColor;
    [close addTarget:self action:@selector(dismissLoginOverlay) forControlEvents:UIControlEventTouchUpInside];
    [topBar addSubview:close];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = title;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.textColor = ThemeManager.shared.primaryTextColor;
    titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [topBar addSubview:titleLabel];

    WKWebView *webView = [[WKWebView alloc] init];
    webView.translatesAutoresizingMaskIntoConstraints = NO;
    webView.navigationDelegate = self;
    webView.opaque = NO;
    webView.backgroundColor = UIColor.clearColor;
    [overlay addSubview:webView];
    _loginWebView = webView;

    [NSLayoutConstraint activateConstraints:@[
        [overlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [overlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [overlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [overlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [topBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:overlay.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:overlay.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:48],

        [close.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor constant:12],
        [close.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [close.heightAnchor constraintEqualToConstant:40],

        [titleLabel.centerXAnchor constraintEqualToAnchor:topBar.centerXAnchor],
        [titleLabel.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [titleLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:close.trailingAnchor constant:8],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:topBar.trailingAnchor constant:-12],

        [webView.topAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [webView.leadingAnchor constraintEqualToAnchor:overlay.leadingAnchor],
        [webView.trailingAnchor constraintEqualToAnchor:overlay.trailingAnchor],
        [webView.bottomAnchor constraintEqualToAnchor:overlay.bottomAnchor],
    ]];

    [webView loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)dismissLoginOverlay {
    if (!_loginOverlay) return;
    NSDictionary *selected = _selectedAccount;
    BOOL refreshEly = selected && AccountIsEly(selected);
    [_loginOverlay removeFromSuperview];
    _loginOverlay = nil;
    _loginWebView = nil;
    if (refreshEly) {
        [[SkinTextureManager shared] evictCachedSkinForAccount:selected];
        [self.detailPanel reloadSkinPreview];
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = navigationAction.request.URL;
    NSString *urlStr = url.absoluteString;
    NSString *redirectPrefix = self.elyOAuthFlowActive ? ELY_OAUTH_REDIRECT_URI : @"https://login.live.com/oauth20_desktop.srf";
    if (redirectPrefix.length == 0) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    if (![urlStr hasPrefix:redirectPrefix]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    BOOL elyFlow = self.elyOAuthFlowActive;
    [self dismissLoginOverlay];
    self.elyOAuthFlowActive = NO;

    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    for (NSString *pair in [url.query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *key = [pair substringToIndex:eq.location];
        NSString *value = [pair substringFromIndex:eq.location + 1];
        NSString *decoded = [value stringByRemovingPercentEncoding] ?: value;
        params[key] = decoded;
    }

    if (elyFlow) {
        if (params[@"code"]) {
            ElyAuthenticator *auth = [[ElyAuthenticator alloc] initWithOAuthCode:params[@"code"]];
            [auth loginWithCallback:^(id status, BOOL success) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!success) {
                        showDialog(localize(@"Error", nil), [self messageFromStatus:status]);
                        return;
                    }
                    [self completeLoginWithAuthenticator:auth message:[NSString stringWithFormat:localize(@"account.login_success", nil), auth.authData[@"username"] ?: @"Unknown"]];
                });
            }];
        } else if (params[@"error_message"] || params[@"error_description"] || params[@"error"]) {
            showDialog(localize(@"Error", nil), params[@"error_message"] ?: params[@"error_description"] ?: params[@"error"]);
        }
    } else if (params[@"code"]) {
        MicrosoftAuthenticator *auth = [[MicrosoftAuthenticator alloc] initWithInput:params[@"code"]];
        __block BOOL completed = NO;
        [auth loginWithCallback:^(id status, BOOL success) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completed) return;
                if (!success) {
                    completed = YES;
                    showDialog(localize(@"Error", nil), [self messageFromStatus:status]);
                    return;
                }
                if (status == nil || [status isEqualToString:@"Done"]) {
                    completed = YES;
                    [self completeLoginWithAuthenticator:auth message:[NSString stringWithFormat:localize(@"account.login_success", nil), auth.authData[@"username"] ?: @"Unknown"]];
                } else if ([status isEqualToString:@"DEMO"]) {
                    completed = YES;
                    [self completeLoginWithAuthenticator:auth message:@"Your Microsoft account has not purchased Minecraft. You will not be able to play the full game."];
                }
            });
        }];
    } else if (params[@"error"]) {
        showDialog(localize(@"Error", nil), params[@"error"]);
    }
    decisionHandler(WKNavigationActionPolicyCancel);
}

#pragma mark - Skin picker

- (void)presentSkinPicker {
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.delegate = self;
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.allowsEditing = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    self.pendingSkinVariant = nil;
    self.pendingSkinAccount = nil;
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    [picker dismissViewControllerAnimated:YES completion:nil];
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    NSDictionary *account = self.pendingSkinAccount ?: self.selectedAccount;
    self.pendingSkinAccount = nil;
    if (!image || !account) {
        self.pendingSkinVariant = nil;
        return;
    }

    CGImageRef cg = image.CGImage;
    size_t width = cg ? CGImageGetWidth(cg) : (size_t)image.size.width;
    size_t height = cg ? CGImageGetHeight(cg) : (size_t)image.size.height;
    if (!((width == 64 && height == 64) || (width == 64 && height == 32))) {
        self.pendingSkinVariant = nil;
        showDialog(@"Invalid Skin", @"The skin must be a standard 64x64 (modern) or 64x32 (legacy) PNG file.");
        return;
    }
    if (!AccountIsPremium(account) || AccountIsDemo(account)) {
        self.pendingSkinVariant = nil;
        return;
    }

    NSString *username = account[@"username"];
    NSString *xuid = account[@"xuid"];
    if (username.length == 0 || xuid.length == 0) {
        self.pendingSkinVariant = nil;
        showDialog(localize(@"Error", nil), @"Missing account profile information.");
        return;
    }
    NSString *variant = self.pendingSkinVariant ?: @"classic";
    self.pendingSkinVariant = nil;
    NSData *imageData = UIImagePNGRepresentation(image);
    if (!imageData) {
        showDialog(localize(@"Error", nil), @"Failed to process image.");
        return;
    }

    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showInView:self.view title:localize(@"progress.uploading_skin", nil)];
    [overlay updateProgress:0 message:localize(@"progress.msg.refreshing", nil)];
    __weak typeof(self) weakSelf = self;
    NSString *capturedVariant = variant;
    [self ensureFreshMSTokenForAccount:account completion:^(NSString *accessToken) {
        if (accessToken.length == 0) {
            [overlay dismiss];
            showDialog(localize(@"Error", nil), @"Failed to retrieve access token. Please re-login and try again.");
            return;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile/skins"]];
        request.HTTPMethod = @"POST";
        [request setValue:[NSString stringWithFormat:@"Bearer %@", accessToken] forHTTPHeaderField:@"Authorization"];
        NSString *boundary = [NSString stringWithFormat:@"Boundary-%@", [[NSUUID UUID] UUIDString]];
        [request setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary] forHTTPHeaderField:@"Content-Type"];
        NSMutableData *body = [NSMutableData data];
        [body appendData:[[NSString stringWithFormat:@"--%@\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:[@"Content-Disposition: form-data; name=\"variant\"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:[[NSString stringWithFormat:@"%@\r\n", capturedVariant] dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:[[NSString stringWithFormat:@"--%@\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:[@"Content-Disposition: form-data; name=\"file\"; filename=\"skin.png\"\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:[@"Content-Type: image/png\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:imageData];
        [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        request.HTTPBody = body;
        [overlay updateProgress:0.5 message:localize(@"progress.msg.uploading", nil)];
        [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!weakSelf) return;
                if (error) {
                    [overlay dismiss];
                    showDialog(@"Upload Failed", error.localizedDescription);
                    return;
                }
                NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
                if (httpResp.statusCode == 200 || httpResp.statusCode == 204) {
                    [overlay finishWithMessage:localize(@"skin.updated", nil)];
                    [[SkinTextureManager shared] evictCachedSkinForAccount:account];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                        [overlay dismiss];
                        showDialog(localize(@"Success", nil), localize(@"account.screen.skin_uploaded_desc", nil));
                        [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
                        if ([weakSelf.selectedAccount[@"username"] isEqual:username]) {
                            [weakSelf.detailPanel reloadSkinPreview];
                        }
                    });
                } else {
                    [overlay dismiss];
                    NSString *errMsg = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"Unknown error";
                    if (httpResp.statusCode == 401) errMsg = @"Session expired and could not be refreshed. Please re-login.";
                    showDialog(@"Upload Failed", [NSString stringWithFormat:@"HTTP %ld: %@", (long)httpResp.statusCode, errMsg]);
                }
            });
        }] resume];
    }];
}

#pragma mark - Cape

- (void)ensureFreshMSTokenForAccount:(NSDictionary *)account completion:(void (^)(NSString * _Nullable accessToken))completion {
    NSString *username = account[@"username"];
    NSString *xuid = account[@"xuid"];
    if (username.length == 0 || xuid.length == 0) {
        completion(nil);
        return;
    }

    id selectedRaw = getPrefObject(@"internal.selected_account");
    NSString *selectedName = [selectedRaw isKindOfClass:NSString.class] ? (NSString *)selectedRaw : nil;
    MicrosoftAuthenticator *auth = (MicrosoftAuthenticator *)[BaseAuthenticator loadSavedName:username];
    if (![auth isKindOfClass:MicrosoftAuthenticator.class]) {
        completion(nil);
        return;
    }

    [auth refreshTokenWithCallback:^(id status, BOOL success) {
        if (success && status != nil) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![selectedName isEqualToString:username] && selectedName.length > 0) {
                [BaseAuthenticator loadSavedName:selectedName];
            }
            NSDictionary *tokenData = success ? [MicrosoftAuthenticator tokenDataOfProfile:xuid] : nil;
            completion(tokenData[@"accessToken"]);
        });
    }];
}

- (void)presentCapePickerWithProfile:(NSDictionary *)profile account:(NSDictionary *)account accessToken:(NSString *)accessToken {
    NSArray *capes = profile[@"capes"] ?: @[];
    if (capes.count == 0) {
        showDialog(@"No Capes", @"This account does not own any capes. Capes can only be equipped if they were obtained through official Minecraft events or the Marketplace.");
        return;
    }

    NSMutableArray *opts = [NSMutableArray array];
    NSMutableArray *ids = [NSMutableArray array];
    NSMutableArray *actives = [NSMutableArray array];
    NSInteger sel = NSNotFound;
    for (NSDictionary *cape in capes) {
        NSString *capeId = cape[@"id"];
        BOOL isActive = [cape[@"state"] isEqualToString:@"ACTIVE"];
        [opts addObject:@{@"title": cape[@"alias"] ?: capeId ?: @""}];
        [ids addObject:capeId ?: @""];
        [actives addObject:@(isActive)];
        if (isActive) sel = ids.count - 1;
    }
    __weak typeof(self) weakSelf = self;
    [AppSheet showOptionsWithTitle:localize(@"cape.change", nil)
                           message:localize(@"cape.select_hint", nil)
                           options:opts
                     selectedIndex:sel
                         selection:^(NSInteger idx) {
        [weakSelf equipCapeWithId:ids[idx] isActive:[actives[idx] boolValue] accessToken:accessToken account:account];
    }];
}

- (void)equipCapeWithId:(NSString *)capeId isActive:(BOOL)isActive accessToken:(NSString *)accessToken account:(NSDictionary *)account {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.minecraftservices.com/minecraft/profile/capes/active"]];
    if (isActive) {
        request.HTTPMethod = @"DELETE";
    } else {
        request.HTTPMethod = @"PUT";
        NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"capeId": capeId ?: @""} options:0 error:nil];
        request.HTTPBody = body;
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    [request setValue:[NSString stringWithFormat:@"Bearer %@", accessToken] forHTTPHeaderField:@"Authorization"];

    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showInView:self.view title:localize(@"progress.changing_cape", nil)];
    __weak typeof(self) weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            if (!error && (httpResp.statusCode == 200 || httpResp.statusCode == 204)) {
                [[SkinTextureManager shared] evictCachedCapeForAccount:account];
                [[NSNotificationCenter defaultCenter] postNotificationName:@"AccountDidChangeNotification" object:nil];
                if ([weakSelf.selectedAccount[@"username"] isEqual:account[@"username"]]) {
                    [weakSelf.detailPanel reloadSkinPreview];
                }
                [overlay finishWithMessage:isActive ? localize(@"account.cape_removed", nil) : localize(@"account.cape_equipped", nil)];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    [overlay dismiss];
                });
            } else {
                [overlay dismiss];
                NSString *errMsg = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: (error.localizedDescription ?: @"Unknown error");
                showDialog(@"Cape Change Failed", [NSString stringWithFormat:@"HTTP %ld: %@", (long)httpResp.statusCode, errMsg]);
            }
        });
    }] resume];
}

- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier {
    if ([identifier isEqualToString:@"account.add"]) return _addButton;
    if ([identifier isEqualToString:@"account.list"]) return (_panelsStack.hidden || _listPanel.hidden) ? nil : _listPanel;
    return nil;
}

@end

NS_ASSUME_NONNULL_END

#import "WitchGuideViewController.h"
#import "WitchRootHost.h"
#import "MainCoordinator.h"
#import "SidebarViewController.h"
#import "ThemeManager.h"
#import "HapticManager.h"
#import "LauncherPreferences.h"
#import "utils.h"
#import <QuartzCore/QuartzCore.h>

static const NSTimeInterval kWitchGuideTourMoveDuration = 0.62;
static const NSTimeInterval kWitchGuideSelectionMoveDuration = 0.62;
static const CFTimeInterval kWitchGuideHoldDuration = 2.0;

static UICubicTimingParameters *WitchGuideEaseInOutTiming(void) {
    return [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.83, 0.0)
                                                   controlPoint2:CGPointMake(0.17, 1.0)];
}

static CGFloat WitchGuideClamp(CGFloat value, CGFloat lower, CGFloat upper) {
    if (upper < lower) return lower;
    return MIN(MAX(value, lower), upper);
}

static UIColor *WitchGuideAccentOnWhite(UIColor *accent) {
    if (!accent) return [UIColor colorWithRed:0.18 green:0.36 blue:0.95 alpha:1.0];
    UIColor *resolved = accent;
    if (@available(iOS 13.0, *)) {
        resolved = [accent resolvedColorWithTraitCollection:UITraitCollection.currentTraitCollection];
    }
    CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
    if (![resolved getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0.0;
        if ([resolved getWhite:&w alpha:&a]) {
            r = g = b = w;
        } else {
            return accent;
        }
    }
    CGFloat luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    if (luminance > 0.68) return [UIColor colorWithWhite:0.10 alpha:1.0];
    return resolved;
}

static CGFloat WitchGuideTextHeight(NSString *text, UIFont *font, CGFloat width) {
    if (text.length == 0 || width <= 0.0) return 0.0;
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.lineBreakMode = NSLineBreakByWordWrapping;
    paragraph.lineSpacing = 3.0;
    NSDictionary *attributes = @{
        NSFontAttributeName: font,
        NSParagraphStyleAttributeName: paragraph,
    };
    CGRect rect = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                  attributes:attributes
                                     context:nil];
    return ceil(rect.size.height);
}

typedef NS_ENUM(NSInteger, WitchGuidePhase) {
    WitchGuidePhaseNone = 0,
    WitchGuidePhasePrompt,
    WitchGuidePhaseTour,
    WitchGuidePhaseComprehension,
    WitchGuidePhaseParts,
};

typedef NS_ENUM(NSInteger, WitchGuideScene) {
    WitchGuideSceneRoot = 0,
    WitchGuideSceneAccount,
    WitchGuideSceneVersions,
    WitchGuideSceneMod,
};

typedef NS_ENUM(NSInteger, WitchGuideChoiceAction) {
    WitchGuideChoiceActionStartTour = 0,
    WitchGuideChoiceActionSkipGuide,
    WitchGuideChoiceActionRestartTour,
    WitchGuideChoiceActionShowParts,
    WitchGuideChoiceActionFinishGuide,
    WitchGuideChoiceActionReplayPart,
};

@interface WitchGuideStep : NSObject
@property (nonatomic, copy) NSString *targetIdentifier;
@property (nonatomic, copy) NSString *titleKey;
@property (nonatomic, copy) NSString *bodyKey;
@property (nonatomic, copy, nullable) NSString *noteKey;
@property (nonatomic) NSInteger partIndex;
@property (nonatomic) NSTimeInterval autoAdvanceDelay;
@end

@implementation WitchGuideStep
@end

@interface WitchGuidePart : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *iconName;
@property (nonatomic, copy) NSString *titleKey;
@property (nonatomic, copy) NSString *subtitleKey;
@property (nonatomic, copy) NSArray<WitchGuideStep *> *steps;
@end

@implementation WitchGuidePart
@end

@interface WitchGuideChoice : NSObject
@property (nonatomic, copy) NSString *titleKey;
@property (nonatomic, copy) NSString *subtitleKey;
@property (nonatomic, copy) NSString *iconName;
@property (nonatomic, copy, nullable) NSString *noteKey;
@property (nonatomic) WitchGuideChoiceAction action;
@property (nonatomic) NSInteger partIndex;
@end

@implementation WitchGuideChoice
@end

@interface WitchGuideHoldBar : UIView
@property (nonatomic) CGFloat progress;
@property (nonatomic) CGFloat guideProgress;
@property (nonatomic, strong) UIColor *trackColor;
@property (nonatomic, strong) UIColor *guideColor;
@property (nonatomic, strong) UIColor *fillColor;
@end

@implementation WitchGuideHoldBar {
    UIView *_trackView;
    UIView *_guideFillView;
    UIView *_fillView;
    BOOL _guideFadingOut;
    BOOL _fillFadingOut;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    _trackView = [[UIView alloc] init];
    _guideFillView = [[UIView alloc] init];
    _fillView = [[UIView alloc] init];
    _guideFillView.hidden = YES;
    _guideFillView.alpha = 0.0;
    _fillView.hidden = YES;
    _fillView.alpha = 0.0;
    [self addSubview:_trackView];
    [self addSubview:_guideFillView];
    [self addSubview:_fillView];
    return self;
}

- (void)setProgress:(CGFloat)progress {
    _progress = WitchGuideClamp(progress, 0.0, 1.0);
    if (_progress > 0.0001) {
        _fillFadingOut = NO;
        [_fillView.layer removeAllAnimations];
        if (_fillView.hidden) {
            _fillView.hidden = NO;
            _fillView.alpha = 0.0;
        }
        if (_fillView.alpha < 0.999) {
            [UIView animateWithDuration:0.12
                                  delay:0.0
                                options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                _fillView.alpha = 1.0;
            } completion:nil];
        }
        [self setNeedsLayout];
        return;
    }
    if (!_fillView.hidden && !_fillFadingOut) {
        _fillFadingOut = YES;
        [_fillView.layer removeAllAnimations];
        CGRect frame = _fillView.frame;
        frame.size.width = 0.0;
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            _fillView.alpha = 0.0;
            _fillView.frame = frame;
        } completion:^(BOOL finished) {
            if (_progress <= 0.0001 && _fillFadingOut) {
                _fillView.hidden = YES;
                _fillFadingOut = NO;
            }
        }];
    }
}

- (void)setGuideProgress:(CGFloat)guideProgress {
    _guideProgress = WitchGuideClamp(guideProgress, 0.0, 1.0);
    if (_guideProgress > 0.0001) {
        _guideFadingOut = NO;
        [_guideFillView.layer removeAllAnimations];
        if (_guideFillView.hidden) {
            _guideFillView.hidden = NO;
            _guideFillView.alpha = 0.0;
        }
        if (_guideFillView.alpha < 0.999) {
            [UIView animateWithDuration:0.22
                                  delay:0.0
                                options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                _guideFillView.alpha = 1.0;
            } completion:nil];
        }
        [self setNeedsLayout];
        return;
    }
    if (!_guideFillView.hidden && !_guideFadingOut) {
        _guideFadingOut = YES;
        [_guideFillView.layer removeAllAnimations];
        CGRect frame = _guideFillView.frame;
        frame.size.width = 0.0;
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            _guideFillView.alpha = 0.0;
            _guideFillView.frame = frame;
        } completion:^(BOOL finished) {
            if (_guideProgress <= 0.0001 && _guideFadingOut) {
                _guideFillView.hidden = YES;
                _guideFadingOut = NO;
            }
        }];
    }
}

- (void)setTrackColor:(UIColor *)trackColor {
    _trackColor = trackColor;
    _trackView.backgroundColor = trackColor;
}

- (void)setGuideColor:(UIColor *)guideColor {
    _guideColor = guideColor;
    _guideFillView.backgroundColor = guideColor;
}

- (void)setFillColor:(UIColor *)fillColor {
    _fillColor = fillColor;
    _fillView.backgroundColor = fillColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = CGRectGetHeight(self.bounds) / 2.0;
    _trackView.frame = self.bounds;
    _trackView.layer.cornerRadius = radius;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (!(_guideFadingOut && _guideProgress <= 0.0001)) {
        CGFloat guideWidth = width * self.guideProgress;
        _guideFillView.frame = CGRectMake(0.0, 0.0, guideWidth, height);
        _guideFillView.layer.cornerRadius = radius;
    }
    if (!(_fillFadingOut && _progress <= 0.0001)) {
        CGFloat fillWidth = width * self.progress;
        _fillView.frame = CGRectMake(0.0, 0.0, fillWidth, height);
        _fillView.layer.cornerRadius = radius;
    }
}

@end

@interface WitchGuideAnswerCardView : UIControl
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy) NSString *subtitleText;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;

- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor
              accentTextColor:(UIColor *)accentTextColor;
- (void)applyAccentColor:(UIColor *)accentColor accentTextColor:(UIColor *)accentTextColor;
- (CGSize)preferredSizeForWidth:(CGFloat)width;
@end

@implementation WitchGuideAnswerCardView

- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor
              accentTextColor:(UIColor *)accentTextColor {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;

    _titleText = [title copy] ?: @"";
    _subtitleText = [subtitle copy] ?: @"";

    self.backgroundColor = UIColor.whiteColor;
    self.layer.cornerRadius = 18.0;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithWhite:0.0 alpha:0.06].CGColor;
    self.clipsToBounds = YES;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = _titleText;
    self.accessibilityHint = _subtitleText;

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    _titleLabel.textColor = [UIColor colorWithWhite:0.08 alpha:1.0];
    _titleLabel.numberOfLines = 0;
    _titleLabel.text = _titleText;
    _titleLabel.userInteractionEnabled = NO;

    _subtitleLabel = [[UILabel alloc] init];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = [UIColor colorWithWhite:0.40 alpha:1.0];
    _subtitleLabel.numberOfLines = 0;
    _subtitleLabel.text = _subtitleText;
    _subtitleLabel.hidden = (_subtitleText.length == 0);
    _subtitleLabel.userInteractionEnabled = NO;

    UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 4.0;
    textStack.alignment = UIStackViewAlignmentFill;
    textStack.userInteractionEnabled = NO;
    [self addSubview:textStack];

    [NSLayoutConstraint activateConstraints:@[
        [textStack.topAnchor constraintEqualToAnchor:self.topAnchor constant:15.0],
        [textStack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20.0],
        [textStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-20.0],
        [textStack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-15.0],
        [self.heightAnchor constraintGreaterThanOrEqualToConstant:64.0],
    ]];

    [self applyAccentColor:accentColor accentTextColor:accentTextColor];
    return self;
}

- (void)applyAccentColor:(UIColor *)accentColor accentTextColor:(UIColor *)accentTextColor {
    (void)accentColor;
    (void)accentTextColor;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted ? [UIColor colorWithWhite:0.95 alpha:1.0] : UIColor.whiteColor;
}

- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

- (CGSize)preferredSizeForWidth:(CGFloat)width {
    [self setNeedsLayout];
    [self layoutIfNeeded];
    CGSize fitting = [self systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                            withHorizontalFittingPriority:UILayoutPriorityRequired
                                  verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return CGSizeMake(width, MAX(64.0, ceil(fitting.height)));
}

@end

@interface WitchGuideTourCardView : UIView
@property (nonatomic, strong) UIView *badgeContainer;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *counterLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *bodyLabel;
@property (nonatomic, strong) UIView *noteContainer;
@property (nonatomic, strong) UILabel *noteLabel;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) WitchGuideHoldBar *holdBar;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, strong) UIColor *accentTextColor;

- (void)applyThemeWithAccentColor:(UIColor *)accentColor accentTextColor:(UIColor *)accentTextColor;
- (void)configureBadge:(NSString *)badge
               counter:(NSString *)counter
                 title:(NSString *)title
                  body:(NSString *)body
                  note:(NSString *)note
                  hint:(NSString *)hint;
- (CGSize)preferredSizeForWidth:(CGFloat)width;
- (void)setGuideProgress:(CGFloat)progress;
- (void)setHoldProgress:(CGFloat)progress;
@end

@implementation WitchGuideTourCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.backgroundColor = UIColor.whiteColor;
    self.layer.cornerRadius = 22.0;
    self.layer.borderWidth = 1.0;
    self.layer.borderColor = [UIColor colorWithWhite:0.0 alpha:0.07].CGColor;
    self.clipsToBounds = YES;
    self.isAccessibilityElement = NO;
    self.accessibilityIdentifier = @"tour.card";

    _badgeContainer = [[UIView alloc] init];
    _badgeContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _badgeContainer.layer.cornerRadius = 11.0;
    _badgeContainer.clipsToBounds = YES;
    [_badgeContainer setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_badgeContainer setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _badgeLabel = [[UILabel alloc] init];
    _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _badgeLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    _badgeLabel.numberOfLines = 1;
    _badgeLabel.textAlignment = NSTextAlignmentCenter;
    [_badgeContainer addSubview:_badgeLabel];

    _counterLabel = [[UILabel alloc] init];
    _counterLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _counterLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightMedium];
    _counterLabel.textColor = [UIColor colorWithWhite:0.42 alpha:1.0];
    _counterLabel.textAlignment = NSTextAlignmentRight;
    [_counterLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_counterLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *topSpacer = [[UIStackView alloc] init];
    [topSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[_badgeContainer, topSpacer, _counterLabel]];
    topRow.axis = UILayoutConstraintAxisHorizontal;
    topRow.spacing = 10.0;
    topRow.alignment = UIStackViewAlignmentCenter;

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightBold];
    _titleLabel.textColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    _titleLabel.numberOfLines = 0;
    _titleLabel.accessibilityIdentifier = @"tour.title";

    _bodyLabel = [[UILabel alloc] init];
    _bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _bodyLabel.numberOfLines = 0;
    _bodyLabel.textColor = [UIColor colorWithWhite:0.27 alpha:1.0];
    _bodyLabel.accessibilityIdentifier = @"tour.body";

    _noteContainer = [[UIView alloc] init];
    _noteContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _noteContainer.backgroundColor = [UIColor colorWithRed:1.0 green:0.96 blue:0.87 alpha:1.0];
    _noteContainer.layer.cornerRadius = 12.0;
    _noteContainer.layer.borderWidth = 1.0;
    _noteContainer.layer.borderColor = [UIColor colorWithRed:0.84 green:0.54 blue:0.10 alpha:0.30].CGColor;

    _noteLabel = [[UILabel alloc] init];
    _noteLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _noteLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _noteLabel.textColor = [UIColor colorWithRed:0.29 green:0.18 blue:0.02 alpha:1.0];
    _noteLabel.numberOfLines = 0;
    [_noteContainer addSubview:_noteLabel];

    UIImageView *handIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hand.tap.fill"]];
    handIcon.translatesAutoresizingMaskIntoConstraints = NO;
    handIcon.contentMode = UIViewContentModeScaleAspectFit;
    handIcon.tintColor = [UIColor colorWithWhite:0.46 alpha:1.0];
    [handIcon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    _hintLabel = [[UILabel alloc] init];
    _hintLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _hintLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    _hintLabel.textColor = [UIColor colorWithWhite:0.43 alpha:1.0];
    _hintLabel.numberOfLines = 0;
    UIStackView *hintRow = [[UIStackView alloc] initWithArrangedSubviews:@[handIcon, _hintLabel]];
    hintRow.axis = UILayoutConstraintAxisHorizontal;
    hintRow.spacing = 7.0;
    hintRow.alignment = UIStackViewAlignmentCenter;

    _holdBar = [[WitchGuideHoldBar alloc] initWithFrame:CGRectZero];
    _holdBar.translatesAutoresizingMaskIntoConstraints = NO;
    _holdBar.accessibilityIdentifier = @"tour.hold";

    _contentStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        topRow, _titleLabel, _bodyLabel, _noteContainer, hintRow, _holdBar
    ]];
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.spacing = 12.0;
    _contentStack.alignment = UIStackViewAlignmentFill;
    [_contentStack setCustomSpacing:10.0 afterView:topRow];
    [_contentStack setCustomSpacing:8.0 afterView:_titleLabel];
    [_contentStack setCustomSpacing:10.0 afterView:_noteContainer];
    [_contentStack setCustomSpacing:9.0 afterView:hintRow];
    [self addSubview:_contentStack];

    [NSLayoutConstraint activateConstraints:@[
        [_contentStack.topAnchor constraintEqualToAnchor:self.topAnchor constant:19.0],
        [_contentStack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:19.0],
        [_contentStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-19.0],
        [_contentStack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-17.0],

        [_badgeLabel.topAnchor constraintEqualToAnchor:_badgeContainer.topAnchor constant:5.0],
        [_badgeLabel.bottomAnchor constraintEqualToAnchor:_badgeContainer.bottomAnchor constant:-5.0],
        [_badgeLabel.leadingAnchor constraintEqualToAnchor:_badgeContainer.leadingAnchor constant:10.0],
        [_badgeLabel.trailingAnchor constraintEqualToAnchor:_badgeContainer.trailingAnchor constant:-10.0],

        [_noteLabel.topAnchor constraintEqualToAnchor:_noteContainer.topAnchor constant:10.0],
        [_noteLabel.bottomAnchor constraintEqualToAnchor:_noteContainer.bottomAnchor constant:-10.0],
        [_noteLabel.leadingAnchor constraintEqualToAnchor:_noteContainer.leadingAnchor constant:12.0],
        [_noteLabel.trailingAnchor constraintEqualToAnchor:_noteContainer.trailingAnchor constant:-12.0],

        [handIcon.widthAnchor constraintEqualToConstant:16.0],
        [handIcon.heightAnchor constraintEqualToConstant:16.0],
        [_holdBar.heightAnchor constraintEqualToConstant:5.0],
    ]];

    _noteContainer.hidden = YES;
    [self applyThemeWithAccentColor:[UIColor colorWithRed:0.18 green:0.36 blue:0.95 alpha:1.0]
                    accentTextColor:UIColor.whiteColor];
    return self;
}

- (void)applyThemeWithAccentColor:(UIColor *)accentColor accentTextColor:(UIColor *)accentTextColor {
    self.accentColor = accentColor;
    self.accentTextColor = accentTextColor;
    self.badgeContainer.backgroundColor = accentColor;
    self.badgeLabel.textColor = accentTextColor;
    self.holdBar.trackColor = [UIColor colorWithWhite:0.0 alpha:0.08];
    self.holdBar.guideColor = [accentColor colorWithAlphaComponent:0.28];
    self.holdBar.fillColor = accentColor;
}

- (void)configureBadge:(NSString *)badge
               counter:(NSString *)counter
                 title:(NSString *)title
                  body:(NSString *)body
                  note:(NSString *)note
                  hint:(NSString *)hint {
    BOOL canCrossfade = (!self.hidden && self.alpha > 0.01 && self.window != nil && self.contentStack.alpha > 0.99);
    void (^apply)(void) = ^{
        self.badgeLabel.text = badge ?: @"";
        self.counterLabel.text = counter ?: @"";
        self.titleLabel.text = title ?: @"";
        self.noteLabel.text = note ?: @"";
        self.noteContainer.hidden = (note.length == 0);
        self.hintLabel.text = hint ?: @"";

        NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
        paragraph.lineSpacing = 4.0;
        self.bodyLabel.attributedText = [[NSAttributedString alloc] initWithString:body ?: @"" attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.27 alpha:1.0],
            NSParagraphStyleAttributeName: paragraph,
        }];
        [self setNeedsLayout];
    };

    if (!canCrossfade) {
        self.contentStack.alpha = 1.0;
        apply();
        return;
    }

    [UIView transitionWithView:self.contentStack
                      duration:0.28
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:apply
                    completion:nil];
}

- (CGSize)preferredSizeForWidth:(CGFloat)width {
    [self setNeedsLayout];
    [self layoutIfNeeded];
    CGSize fitting = [self systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                            withHorizontalFittingPriority:UILayoutPriorityRequired
                                  verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return CGSizeMake(width, ceil(fitting.height));
}

- (void)setGuideProgress:(CGFloat)progress {
    self.holdBar.guideProgress = progress;
}

- (void)setHoldProgress:(CGFloat)progress {
    self.holdBar.progress = progress;
}

@end

@interface WitchGuideSpotlightView : UIView
@property (nonatomic, strong) CAShapeLayer *fillLayer;
@property (nonatomic, strong) CAShapeLayer *glowLayer;
@property (nonatomic, strong) CAShapeLayer *ringLayer;
@property (nonatomic) CGRect cutoutRect;
@property (nonatomic) CGFloat cornerRadius;

- (void)applyFillColor:(UIColor *)fillColor strokeColor:(UIColor *)strokeColor;
- (void)setCutoutRect:(CGRect)rect
         cornerRadius:(CGFloat)cornerRadius
             animated:(BOOL)animated
             duration:(NSTimeInterval)duration;
@end

@implementation WitchGuideSpotlightView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = UIColor.clearColor;
    _cutoutRect = CGRectNull;
    _cornerRadius = 16.0;

    _fillLayer = [CAShapeLayer layer];
    _fillLayer.fillRule = kCAFillRuleEvenOdd;
    _fillLayer.fillColor = [UIColor colorWithWhite:0.0 alpha:0.62].CGColor;
    _fillLayer.strokeColor = UIColor.clearColor.CGColor;
    _fillLayer.actions = @{@"path": [NSNull null], @"bounds": [NSNull null], @"position": [NSNull null]};

    _glowLayer = [CAShapeLayer layer];
    _glowLayer.fillColor = UIColor.clearColor.CGColor;
    _glowLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _glowLayer.lineWidth = 8.0;
    _glowLayer.actions = _fillLayer.actions;

    _ringLayer = [CAShapeLayer layer];
    _ringLayer.fillColor = UIColor.clearColor.CGColor;
    _ringLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.96].CGColor;
    _ringLayer.lineWidth = 2.0;
    _ringLayer.actions = _fillLayer.actions;

    [self.layer addSublayer:_fillLayer];
    [self.layer addSublayer:_glowLayer];
    [self.layer addSublayer:_ringLayer];
    return self;
}

- (void)applyFillColor:(UIColor *)fillColor strokeColor:(UIColor *)strokeColor {
    self.fillLayer.fillColor = fillColor.CGColor;
    self.ringLayer.strokeColor = strokeColor.CGColor;
    self.glowLayer.strokeColor = [strokeColor colorWithAlphaComponent:0.22].CGColor;
}

- (UIBezierPath *)pathForCutoutRect:(CGRect)rect cornerRadius:(CGFloat)cornerRadius {
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:self.bounds];
    if (!CGRectIsNull(rect) && !CGRectIsEmpty(rect)) {
        UIBezierPath *hole = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:cornerRadius];
        [path appendPath:hole];
    }
    return path;
}

- (void)syncLayerFrames {
    self.fillLayer.frame = self.bounds;
    self.glowLayer.frame = self.bounds;
    self.ringLayer.frame = self.bounds;
}

- (void)setCutoutRect:(CGRect)rect
         cornerRadius:(CGFloat)cornerRadius
             animated:(BOOL)animated
             duration:(NSTimeInterval)duration {
    _cutoutRect = rect;
    _cornerRadius = cornerRadius;
    [self syncLayerFrames];

    UIBezierPath *newPath = [self pathForCutoutRect:rect cornerRadius:cornerRadius];
    if (animated && duration > 0.0 && self.bounds.size.width > 0.0 && self.bounds.size.height > 0.0) {
        CAShapeLayer *presentation = (CAShapeLayer *)self.fillLayer.presentationLayer;
        CGPathRef oldPath = self.fillLayer.path;
        if (presentation && presentation.path != NULL) {
            oldPath = presentation.path;
        }
        if (oldPath != NULL) {
            CAMediaTimingFunction *timing = [CAMediaTimingFunction functionWithControlPoints:0.86 :0.0 :0.07 :1.0];
            for (CAShapeLayer *layer in @[self.fillLayer, self.glowLayer, self.ringLayer]) {
                layer.path = newPath.CGPath;
                CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"path"];
                animation.fromValue = (__bridge id)oldPath;
                animation.toValue = (__bridge id)newPath.CGPath;
                animation.duration = duration;
                animation.timingFunction = timing;
                animation.removedOnCompletion = YES;
                [layer addAnimation:animation forKey:@"cutout"];
            }
            return;
        }
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CAShapeLayer *layer in @[self.fillLayer, self.glowLayer, self.ringLayer]) {
        [layer removeAnimationForKey:@"cutout"];
        layer.path = newPath.CGPath;
    }
    [CATransaction commit];
}

@end

@protocol WitchGuideTargetProvider <NSObject>
- (nullable UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier;
@end

@interface WitchGuideViewController ()
@property (nonatomic, copy) NSArray<WitchGuidePart *> *parts;
@property (nonatomic) WitchGuidePhase phase;
@property (nonatomic) BOOL didStartInitialFlow;
@property (nonatomic, copy) NSArray<WitchGuideStep *> *activeSteps;
@property (nonatomic) NSInteger currentStepIndex;
@property (nonatomic) BOOL tourAnimating;
@property (nonatomic, strong, nullable) UIViewPropertyAnimator *tourAnimator;
@property (nonatomic) CGRect currentCutoutRect;

@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) WitchGuideSpotlightView *spotlightView;
@property (nonatomic, strong) WitchGuideTourCardView *tourCard;

@property (nonatomic, strong) UIView *stageView;
@property (nonatomic, strong) UIView *questionPanel;
@property (nonatomic, strong) UIStackView *questionStack;
@property (nonatomic, strong) UILabel *questionTitleLabel;
@property (nonatomic, strong) UILabel *questionSubtitleLabel;
@property (nonatomic, strong) UIButton *partsBackButton;
@property (nonatomic, strong) UIScrollView *answersScrollView;
@property (nonatomic, strong) UIView *answersStack;
@property (nonatomic, copy) NSArray<WitchGuideAnswerCardView *> *answerCards;
@property (nonatomic, copy) NSArray<WitchGuideChoice *> *currentChoices;
@property (nonatomic) BOOL revealAnimating;

@property (nonatomic, strong) UIView *selectionOverlay;
@property (nonatomic, strong) UIVisualEffectView *focusBackdrop;
@property (nonatomic, strong, nullable) WitchGuideAnswerCardView *selectionCard;
@property (nonatomic, strong, nullable) UIView *confirmContainer;
@property (nonatomic, strong, nullable) UILabel *confirmNoteLabel;
@property (nonatomic, strong, nullable) UIButton *confirmNoButton;
@property (nonatomic, strong, nullable) UIButton *confirmYesButton;
@property (nonatomic, strong, nullable) WitchGuideChoice *selectedChoice;
@property (nonatomic) CGRect selectionOriginRect;
@property (nonatomic) BOOL selectionActive;
@property (nonatomic) BOOL selectionDismissing;
@property (nonatomic, strong, nullable) UIViewPropertyAnimator *selectionAnimator;

@property (nonatomic, strong) UITapGestureRecognizer *tapGesture;
@property (nonatomic, strong) UILongPressGestureRecognizer *holdGesture;
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic) CFTimeInterval holdStartTime;
@property (nonatomic) BOOL holdEligible;

@property (nonatomic, strong) UIColor *accentOnWhite;
@property (nonatomic) CGSize lastLayoutSize;
@property (nonatomic) NSUInteger stageTransitionToken;
@property (nonatomic) BOOL closingGuide;

@property (nonatomic, weak, nullable) id<WitchRootHost> hostRoot;
@property (nonatomic, strong, nullable) UIWindow *guideWindow;
@property (nonatomic, weak, nullable) UIWindow *previousKeyWindow;
@property (nonatomic) BOOL usingOverlayWindow;
@property (nonatomic) WitchGuideScene currentScene;
@property (nonatomic) SidebarTab initialSidebarTab;
@property (nonatomic) BOOL capturedInitialHostState;
@property (nonatomic) BOOL tourPreparingScene;
@property (nonatomic) NSUInteger sceneTransitionToken;
@property (nonatomic, strong, nullable) NSTimer *autoAdvanceTimer;
@property (nonatomic) BOOL endingTour;

- (void)startInitialFlowIfNeeded;
- (void)captureInitialHostState;
- (WitchGuideScene)requiredSceneForStep:(WitchGuideStep *)step;
- (void)beginSceneTransitionToScene:(WitchGuideScene)scene stepIndex:(NSInteger)stepIndex animated:(BOOL)animated;
- (void)applyHostScene:(WitchGuideScene)scene token:(NSUInteger)token completion:(void (^)(void))completion;
- (void)restoreHostToRootAnimated:(BOOL)animated completion:(nullable void (^)(void))completion;
- (void)switchHostToTab:(SidebarTab)tab animated:(BOOL)animated completion:(nullable void (^)(void))completion;
- (void)revealTourChromeAnimated:(BOOL)animated;
- (void)scheduleAutoAdvanceForStep:(WitchGuideStep *)step;
- (void)cancelAutoAdvanceTimer;
- (void)tearDownGuidePresentation;
- (void)displayTourStepAtIndex:(NSInteger)index targetRect:(CGRect)targetRect animated:(BOOL)animated;
- (void)layoutTourWithTargetRect:(CGRect)targetRect animated:(BOOL)animated;
- (BOOL)targetRectForStep:(WitchGuideStep *)step rect:(CGRect *)outRect;
- (BOOL)advanceToNextAvailableTourStepFrom:(NSInteger)fromIndex animated:(BOOL)animated;
- (void)refreshTourForCurrentSize;
- (void)layoutAnswersInFrame:(CGRect)frame portrait:(BOOL)portrait compact:(BOOL)compact;
- (void)applyTheme;
@end

@implementation WitchGuideViewController

+ (BOOL)shouldShowGuide {
    return ![getPrefObject(@"witch.guide_seen") boolValue];
}

+ (void)markGuideSeen {
    setPrefObject(@"witch.guide_seen", @YES);
}

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalInPresentation = YES;
    }
    return self;
}

- (void)presentWithHostRoot:(id<WitchRootHost>)hostRoot {
    if (!hostRoot) return;
    self.hostRoot = hostRoot;
    if (@available(iOS 13.0, *)) {
        UIWindow *hostWindow = hostRoot.view.window;
        UIWindowScene *scene = hostWindow.windowScene;
        if (scene) {
            self.usingOverlayWindow = YES;
            for (UIWindow *window in scene.windows) {
                if (window.isKeyWindow) {
                    self.previousKeyWindow = window;
                    break;
                }
            }
            if (!self.previousKeyWindow) self.previousKeyWindow = hostWindow;

            UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
            window.frame = scene.coordinateSpace.bounds;
            window.windowLevel = UIWindowLevelAlert + 1.0;
            window.backgroundColor = UIColor.clearColor;
            window.opaque = NO;
            window.rootViewController = self;
            self.guideWindow = window;
            window.hidden = NO;
            [window makeKeyAndVisible];
            [ThemeManager.shared applyThemeToAllWindows];

            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf startInitialFlowIfNeeded];
            });
            return;
        }
    }
    self.usingOverlayWindow = NO;
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalInPresentation = YES;
    [hostRoot presentViewController:self animated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.clipsToBounds = YES;
    self.parts = [self buildParts];
    [self buildOverlay];
    [self applyTheme];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applyTheme)
                                                 name:ThemeDidChangeNotification
                                               object:nil];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self startInitialFlowIfNeeded];
}

- (void)startInitialFlowIfNeeded {
    if (self.didStartInitialFlow || self.closingGuide) return;
    self.didStartInitialFlow = YES;
    [self captureInitialHostState];
    if (self.startsTourImmediately) {
        [self beginTourForPartIndex:-1];
    } else {
        [self showPromptPhaseAnimated:YES];
    }
}

- (void)captureInitialHostState {
    if (self.capturedInitialHostState) return;
    self.capturedInitialHostState = YES;
    self.initialSidebarTab = SidebarTabGame;
    MainCoordinator *coordinator = self.hostRoot.coordinator;
    if ([coordinator respondsToSelector:@selector(currentSidebarTab)]) {
        self.initialSidebarTab = [coordinator currentSidebarTab];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopHoldTracking];
    if (self.tourAnimator.state == UIViewAnimatingStateActive) {
        [self.tourAnimator stopAnimation:YES];
    }
    if (self.selectionAnimator.state == UIViewAnimatingStateActive) {
        [self.selectionAnimator stopAnimation:YES];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_autoAdvanceTimer invalidate];
    [_displayLink invalidate];
}

#pragma mark - Model

- (WitchGuideStep *)stepWithTarget:(NSString *)target
                              body:(NSString *)bodyKey
                             title:(NSString *)titleKey
                              note:(nullable NSString *)noteKey {
    WitchGuideStep *step = [[WitchGuideStep alloc] init];
    step.targetIdentifier = target;
    step.titleKey = titleKey;
    step.bodyKey = bodyKey;
    step.noteKey = noteKey;
    return step;
}

- (WitchGuidePart *)partWithIdentifier:(NSString *)identifier
                              iconName:(NSString *)iconName
                              titleKey:(NSString *)titleKey
                           subtitleKey:(NSString *)subtitleKey
                                 steps:(NSArray<WitchGuideStep *> *)steps {
    WitchGuidePart *part = [[WitchGuidePart alloc] init];
    part.identifier = identifier;
    part.iconName = iconName;
    part.titleKey = titleKey;
    part.subtitleKey = subtitleKey;
    part.steps = steps;
    return part;
}

- (NSArray<WitchGuidePart *> *)buildParts {
    WitchGuidePart *topbar = [self partWithIdentifier:@"topbar"
                                             iconName:@"menubar.rectangle"
                                             titleKey:@"tour.part.topbar.title"
                                          subtitleKey:@"tour.part.topbar.subtitle"
                                                steps:@[
        [self stepWithTarget:@"topbar.fileManager" body:@"tour.step.file_manager.body" title:@"tour.step.file_manager.title" note:nil],
        [self stepWithTarget:@"topbar.downloadHub" body:@"tour.step.download_hub.body" title:@"tour.step.download_hub.title" note:nil],
        [self stepWithTarget:@"topbar.settings" body:@"tour.step.settings.body" title:@"tour.step.settings.title" note:nil],
    ]];

    WitchGuidePart *navigation = [self partWithIdentifier:@"navigation"
                                                 iconName:@"sidebar.left"
                                                 titleKey:@"tour.part.navigation.title"
                                              subtitleKey:@"tour.part.navigation.subtitle"
                                                    steps:@[
        [self stepWithTarget:@"sidebar.game" body:@"tour.step.game.body" title:@"tour.step.game.title" note:nil],
        [self stepWithTarget:@"sidebar.mod" body:@"tour.step.mod.body" title:@"tour.step.mod.title" note:nil],
        [self stepWithTarget:@"sidebar.modpack" body:@"tour.step.modpack.body" title:@"tour.step.modpack.title" note:nil],
        [self stepWithTarget:@"sidebar.shader" body:@"tour.step.shader.body" title:@"tour.step.shader.title" note:nil],
        [self stepWithTarget:@"sidebar.resourcepack" body:@"tour.step.resourcepack.body" title:@"tour.step.resourcepack.title" note:nil],
        [self stepWithTarget:@"sidebar.maps" body:@"tour.step.maps.body" title:@"tour.step.maps.title" note:nil],
    ]];

    WitchGuidePart *panel = [self partWithIdentifier:@"panel"
                                            iconName:@"slider.horizontal.3"
                                            titleKey:@"tour.part.panel.title"
                                         subtitleKey:@"tour.part.panel.subtitle"
                                               steps:@[
        [self stepWithTarget:@"panel.account" body:@"tour.step.account.body" title:@"tour.step.account.title" note:nil],
        [self stepWithTarget:@"panel.versions" body:@"tour.step.versions.body" title:@"tour.step.versions.title" note:nil],
        [self stepWithTarget:@"panel.backup" body:@"tour.step.backup.body" title:@"tour.step.backup.title" note:nil],
    ]];

    WitchGuidePart *account = [self partWithIdentifier:@"account"
                                              iconName:@"person.crop.circle"
                                              titleKey:@"tour.part.account.title"
                                           subtitleKey:@"tour.part.account.subtitle"
                                                 steps:@[
        [self stepWithTarget:@"account.add" body:@"tour.step.account_add.body" title:@"tour.step.account_add.title" note:nil],
        [self stepWithTarget:@"account.list" body:@"tour.step.account_list.body" title:@"tour.step.account_list.title" note:nil],
    ]];

    WitchGuideStep *addVersion = [self stepWithTarget:@"panel.addVersion"
                                                 body:@"tour.step.add_version.body"
                                                title:@"tour.step.add_version.title"
                                                 note:nil];
    addVersion.autoAdvanceDelay = 1.4;
    WitchGuidePart *versions = [self partWithIdentifier:@"versions"
                                               iconName:@"arrow.down.circle"
                                               titleKey:@"tour.part.versions.title"
                                            subtitleKey:@"tour.part.versions.subtitle"
                                                  steps:@[
        addVersion,
        [self stepWithTarget:@"versions.filter" body:@"tour.step.versions_filter.body" title:@"tour.step.versions_filter.title" note:nil],
        [self stepWithTarget:@"versions.loader" body:@"tour.step.versions_loader.body" title:@"tour.step.versions_loader.title" note:@"tour.step.mod_loader.note"],
        [self stepWithTarget:@"versions.list" body:@"tour.step.versions_list.body" title:@"tour.step.versions_list.title" note:nil],
        [self stepWithTarget:@"versions.import" body:@"tour.step.versions_import.body" title:@"tour.step.versions_import.title" note:nil],
    ]];

    WitchGuidePart *mod = [self partWithIdentifier:@"mod"
                                          iconName:@"puzzlepiece"
                                          titleKey:@"tour.part.mod.title"
                                       subtitleKey:@"tour.part.mod.subtitle"
                                             steps:@[
        [self stepWithTarget:@"mod.search" body:@"tour.step.mod_search.body" title:@"tour.step.mod_search.title" note:nil],
        [self stepWithTarget:@"mod.source" body:@"tour.step.mod_source.body" title:@"tour.step.mod_source.title" note:nil],
        [self stepWithTarget:@"mod.allMods" body:@"tour.step.mod_all_mods.body" title:@"tour.step.mod_all_mods.title" note:nil],
        [self stepWithTarget:@"mod.list" body:@"tour.step.mod_list.body" title:@"tour.step.mod_list.title" note:nil],
    ]];

    WitchGuidePart *launch = [self partWithIdentifier:@"launch"
                                             iconName:@"play.fill"
                                             titleKey:@"tour.part.launch.title"
                                          subtitleKey:@"tour.part.launch.subtitle"
                                                steps:@[
        [self stepWithTarget:@"launch" body:@"tour.step.launch.body" title:@"tour.step.launch.title" note:nil],
    ]];

    NSArray<WitchGuidePart *> *parts = @[topbar, navigation, panel, account, versions, mod, launch];
    for (NSInteger partIndex = 0; partIndex < (NSInteger)parts.count; partIndex++) {
        for (WitchGuideStep *step in parts[(NSUInteger)partIndex].steps) {
            step.partIndex = partIndex;
        }
    }
    return parts;
}

- (WitchGuideChoice *)choiceWithTitleKey:(NSString *)titleKey
                              subtitleKey:(NSString *)subtitleKey
                                 iconName:(NSString *)iconName
                                  noteKey:(nullable NSString *)noteKey
                                   action:(WitchGuideChoiceAction)action
                                partIndex:(NSInteger)partIndex {
    WitchGuideChoice *choice = [[WitchGuideChoice alloc] init];
    choice.titleKey = titleKey;
    choice.subtitleKey = subtitleKey;
    choice.iconName = iconName;
    choice.noteKey = noteKey;
    choice.action = action;
    choice.partIndex = partIndex;
    return choice;
}

- (NSArray<WitchGuideChoice *> *)promptChoices {
    return @[
        [self choiceWithTitleKey:@"tour.prompt.yes.title"
                    subtitleKey:@"tour.prompt.yes.subtitle"
                       iconName:@"play.circle.fill"
                        noteKey:nil
                         action:WitchGuideChoiceActionStartTour
                      partIndex:-1],
        [self choiceWithTitleKey:@"tour.prompt.no.title"
                    subtitleKey:@"tour.prompt.no.subtitle"
                       iconName:@"xmark.circle.fill"
                        noteKey:@"tour.skip.notice"
                         action:WitchGuideChoiceActionSkipGuide
                      partIndex:-1],
    ];
}

- (NSArray<WitchGuideChoice *> *)comprehensionChoices {
    return @[
        [self choiceWithTitleKey:@"tour.quiz.restart.title"
                    subtitleKey:@"tour.quiz.restart.subtitle"
                       iconName:@"arrow.counterclockwise"
                        noteKey:nil
                         action:WitchGuideChoiceActionRestartTour
                      partIndex:-1],
        [self choiceWithTitleKey:@"tour.quiz.parts.title"
                    subtitleKey:@"tour.quiz.parts.subtitle"
                       iconName:@"list.bullet.rectangle"
                        noteKey:nil
                         action:WitchGuideChoiceActionShowParts
                      partIndex:-1],
        [self choiceWithTitleKey:@"tour.quiz.done.title"
                    subtitleKey:@"tour.quiz.done.subtitle"
                       iconName:@"checkmark.circle.fill"
                        noteKey:nil
                         action:WitchGuideChoiceActionFinishGuide
                      partIndex:-1],
    ];
}

- (NSArray<WitchGuideChoice *> *)partChoices {
    NSMutableArray<WitchGuideChoice *> *choices = [NSMutableArray arrayWithCapacity:self.parts.count];
    for (NSInteger i = 0; i < (NSInteger)self.parts.count; i++) {
        WitchGuidePart *part = self.parts[(NSUInteger)i];
        [choices addObject:[self choiceWithTitleKey:part.titleKey
                                       subtitleKey:part.subtitleKey
                                          iconName:part.iconName
                                           noteKey:nil
                                            action:WitchGuideChoiceActionReplayPart
                                         partIndex:i]];
    }
    return choices;
}

- (UIColor *)contrastTextForAccent:(UIColor *)accent {
    return [ThemeManager.shared contrastTextColorForBackground:accent];
}

- (WitchGuideAnswerCardView *)answerCardForChoice:(WitchGuideChoice *)choice interactive:(BOOL)interactive {
    UIColor *accent = self.accentOnWhite;
    UIColor *accentText = [self contrastTextForAccent:accent];
    WitchGuideAnswerCardView *card = [[WitchGuideAnswerCardView alloc] initWithTitle:localize(choice.titleKey, nil)
                                                                           subtitle:localize(choice.subtitleKey, nil)
                                                                           iconName:choice.iconName
                                                                        accentColor:accent
                                                                    accentTextColor:accentText];
    card.userInteractionEnabled = interactive;
    return card;
}

#pragma mark - Overlay

- (void)buildOverlay {
    self.dimView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:1.0];
    self.dimView.alpha = 0.0;
    self.dimView.hidden = YES;
    self.dimView.userInteractionEnabled = NO;
    [self.view addSubview:self.dimView];

    self.spotlightView = [[WitchGuideSpotlightView alloc] initWithFrame:self.view.bounds];
    self.spotlightView.hidden = YES;
    [self.view addSubview:self.spotlightView];

    self.stageView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.stageView.backgroundColor = UIColor.clearColor;
    self.stageView.hidden = YES;
    [self.view addSubview:self.stageView];

    self.tourCard = [[WitchGuideTourCardView alloc] initWithFrame:CGRectZero];
    self.tourCard.hidden = YES;
    [self.view addSubview:self.tourCard];

    self.selectionOverlay = [[UIView alloc] initWithFrame:self.view.bounds];
    self.selectionOverlay.backgroundColor = UIColor.clearColor;
    self.selectionOverlay.hidden = YES;
    [self.view addSubview:self.selectionOverlay];

    self.focusBackdrop = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    self.focusBackdrop.frame = self.selectionOverlay.bounds;
    self.focusBackdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.focusBackdrop.userInteractionEnabled = NO;
    self.focusBackdrop.alpha = 0.0;
    self.focusBackdrop.hidden = YES;
    [self.selectionOverlay addSubview:self.focusBackdrop];

    self.tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTourTap:)];
    self.tapGesture.enabled = NO;
    self.tapGesture.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:self.tapGesture];

    self.holdGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHoldGesture:)];
    self.holdGesture.minimumPressDuration = 0.26;
    self.holdGesture.allowableMovement = 28.0;
    self.holdGesture.cancelsTouchesInView = NO;
    self.holdGesture.enabled = NO;
    [self.view addGestureRecognizer:self.holdGesture];
}

- (void)applyTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.accentOnWhite = WitchGuideAccentOnWhite(theme.accentColor);
    UIColor *accentText = [self contrastTextForAccent:self.accentOnWhite];

    self.dimView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.84];
    [self.spotlightView applyFillColor:[UIColor colorWithWhite:0.0 alpha:0.62] strokeColor:UIColor.whiteColor];
    [self.tourCard applyThemeWithAccentColor:self.accentOnWhite accentTextColor:accentText];

    for (WitchGuideAnswerCardView *card in self.answerCards) {
        [card applyAccentColor:self.accentOnWhite accentTextColor:accentText];
    }
    if (self.selectionCard) {
        [self.selectionCard applyAccentColor:self.accentOnWhite accentTextColor:accentText];
    }
    if (self.confirmNoButton) {
        self.confirmNoButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        self.confirmNoButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.36].CGColor;
        [self.confirmNoButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    }
    if (self.confirmYesButton) {
        self.confirmYesButton.backgroundColor = theme.accentColor;
        [self.confirmYesButton setTitleColor:theme.buttonTextColor forState:UIControlStateNormal];
    }
}

- (void)layoutOverlayFrames {
    CGRect bounds = self.view.bounds;
    self.dimView.frame = bounds;
    self.spotlightView.frame = bounds;
    self.stageView.frame = bounds;
    self.selectionOverlay.frame = bounds;
    self.focusBackdrop.frame = self.selectionOverlay.bounds;
}

#pragma mark - Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    if (CGSizeEqualToSize(size, self.lastLayoutSize)) return;
    self.lastLayoutSize = size;
    [self layoutOverlayFrames];

    if (self.selectionActive) {
        [self abortSelectionForLayoutChange];
    }
    if (self.phase == WitchGuidePhaseTour) {
        if (size.width > 0.0 && size.height > 0.0) {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf refreshTourForCurrentSize];
            });
        }
    } else if (self.phase != WitchGuidePhaseNone) {
        [self layoutStage];
    }
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (self.phase == WitchGuidePhaseTour) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf refreshTourForCurrentSize];
        });
    } else if (self.phase != WitchGuidePhaseNone && self.phase != WitchGuidePhaseTour && !self.selectionActive) {
        [self layoutStage];
    }
}

- (void)layoutStage {
    if (!self.questionPanel || !self.answersScrollView || !self.stageView) return;
    CGSize size = self.view.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) return;

    UIEdgeInsets safe = self.view.safeAreaInsets;
    BOOL landscape = size.width > size.height;
    BOOL compact = size.height < 420.0;
    self.questionTitleLabel.font = [UIFont systemFontOfSize:(compact ? 21.0 : 26.0) weight:UIFontWeightBold];
    self.questionSubtitleLabel.font = [UIFont systemFontOfSize:(compact ? 13.0 : 15.0) weight:UIFontWeightRegular];

    CGFloat qX = 0.0, qY = 0.0, qW = 0.0, qH = 0.0;
    CGFloat aX = 0.0, aY = 0.0, aW = 0.0, aH = 0.0;

    if (landscape) {
        CGFloat margin = compact ? 14.0 : 28.0;
        CGFloat gap = compact ? 18.0 : 32.0;
        CGFloat left = safe.left + margin;
        CGFloat right = size.width - safe.right - margin;
        CGFloat top = safe.top + margin;
        CGFloat bottom = size.height - safe.bottom - margin;
        CGFloat availableW = MAX(0.0, right - left);
        CGFloat availableH = MAX(0.0, bottom - top);
        qW = MIN(MAX(260.0, availableW * 0.34), 420.0);
        aW = MIN(MAX(280.0, availableW * 0.42), 500.0);
        CGFloat total = qW + gap + aW;
        if (total > availableW && total > 0.0) {
            CGFloat scale = availableW / total;
            qW *= scale;
            aW *= scale;
            gap *= scale;
            total = qW + gap + aW;
        }
        CGFloat groupX = left + MAX(0.0, (availableW - total) / 2.0);
        qX = groupX;
        qY = top;
        qW = floor(qW);
        qH = availableH;
        aX = qX + qW + gap;
        aY = top;
        aW = floor(MAX(0.0, groupX + total - aX));
        aH = availableH;
    } else {
        CGFloat margin = compact ? 14.0 : 20.0;
        CGFloat gap = compact ? 12.0 : 18.0;
        CGFloat left = safe.left + margin;
        CGFloat right = size.width - safe.right - margin;
        CGFloat top = safe.top + 16.0;
        CGFloat bottom = size.height - safe.bottom - 16.0;
        CGFloat availableW = MAX(0.0, right - left);
        CGFloat availableH = MAX(0.0, bottom - top);

        self.questionPanel.frame = CGRectMake(left, top, availableW, 1.0);
        [self.questionPanel layoutIfNeeded];
        CGSize fitting = [self.questionStack systemLayoutSizeFittingSize:CGSizeMake(MAX(0.0, availableW - 32.0), UILayoutFittingCompressedSize.height)
                                               withHorizontalFittingPriority:UILayoutPriorityRequired
                                                     verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
        CGFloat preferredQH = ceil(fitting.height);
        qW = availableW;
        qH = MIN(MAX(preferredQH, 44.0), MAX(80.0, availableH * 0.42));
        qX = left;
        qY = bottom - qH;
        aX = left;
        aY = top;
        aW = availableW;
        aH = MAX(0.0, qY - gap - top);
    }

    self.questionPanel.frame = CGRectMake(round(qX), round(qY), round(qW), round(qH));
    self.answersScrollView.frame = CGRectMake(round(aX), round(aY), round(aW), round(aH));
    [self.stageView layoutIfNeeded];
    [self layoutAnswersInFrame:self.answersScrollView.bounds portrait:!landscape compact:compact];
}

- (void)layoutAnswersInFrame:(CGRect)frame portrait:(BOOL)portrait compact:(BOOL)compact {
    if (!self.answersStack) return;
    NSArray<WitchGuideAnswerCardView *> *cards = self.answerCards;
    if (cards.count == 0 || frame.size.width <= 0.0 || frame.size.height <= 0.0) return;

    CGFloat horizontalInset = compact ? 12.0 : 16.0;
    CGFloat verticalPadding = compact ? 8.0 : 12.0;
    CGFloat spacing = compact ? 12.0 : 18.0;
    CGFloat availableWidth = MAX(0.0, frame.size.width - horizontalInset * 2.0);
    CGFloat cardWidth = floor(MIN(availableWidth, 520.0));
    CGFloat cardX = floor((frame.size.width - cardWidth) / 2.0);
    CGFloat viewportHeight = frame.size.height;

    NSMutableArray<NSValue *> *sizes = [NSMutableArray arrayWithCapacity:cards.count];
    CGFloat contentHeight = 0.0;
    for (WitchGuideAnswerCardView *card in cards) {
        CGSize cardSize = [card preferredSizeForWidth:cardWidth];
        [sizes addObject:[NSValue valueWithCGSize:cardSize]];
        contentHeight += cardSize.height;
    }
    contentHeight += spacing * (CGFloat)(cards.count - 1);
    CGFloat totalHeight = contentHeight + verticalPadding * 2.0;

    CGFloat startY = verticalPadding;
    if (totalHeight <= viewportHeight) {
        startY = portrait ? viewportHeight - verticalPadding - contentHeight : (viewportHeight - contentHeight) / 2.0;
    }

    self.answersStack.frame = CGRectMake(0.0, 0.0, frame.size.width, MAX(viewportHeight, totalHeight));
    CGFloat y = round(startY);
    for (NSUInteger i = 0; i < cards.count; i++) {
        CGSize cardSize = sizes[i].CGSizeValue;
        cards[i].frame = CGRectMake(cardX, y, cardWidth, cardSize.height);
        y += cardSize.height + spacing;
    }
    self.answersScrollView.contentSize = CGSizeMake(frame.size.width, MAX(viewportHeight, totalHeight));
    self.answersScrollView.alwaysBounceVertical = (totalHeight > viewportHeight + 0.5);
    if (!self.answersScrollView.dragging && !self.answersScrollView.decelerating) {
        self.answersScrollView.contentOffset = CGPointZero;
    }
}

- (void)layoutTourWithTargetRect:(CGRect)targetRect animated:(BOOL)animated {
    if (!self.tourCard || !self.spotlightView) return;
    CGSize size = self.view.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) return;

    CGRect cutout = CGRectInset(targetRect, -6.0, -6.0);
    CGRect limit = CGRectInset(self.view.bounds, 2.0, 2.0);
    cutout = CGRectIntersection(cutout, limit);
    if (CGRectIsNull(cutout) || CGRectIsEmpty(cutout)) {
        cutout = targetRect;
    }
    self.currentCutoutRect = cutout;

    CGFloat cardWidth = MIN(360.0, size.width - 32.0);
    if (size.width < 390.0 || size.height < 420.0) {
        cardWidth = MIN(cardWidth, 300.0);
    }
    cardWidth = MAX(220.0, cardWidth);
    CGSize cardSize = [self.tourCard preferredSizeForWidth:cardWidth];
    cardSize.height = MIN(cardSize.height, size.height - 28.0);

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat safeGap = 12.0;
    CGFloat linkGap = 14.0;
    CGFloat minX = safe.left + safeGap;
    CGFloat maxX = MAX(minX, size.width - safe.right - safeGap - cardWidth);
    CGFloat minY = safe.top + safeGap;
    CGFloat maxY = MAX(minY, size.height - safe.bottom - safeGap - cardSize.height);

    CGFloat alignedX = WitchGuideClamp(CGRectGetMidX(cutout) - cardWidth / 2.0, minX, maxX);
    CGFloat alignedY = WitchGuideClamp(CGRectGetMidY(cutout) - cardSize.height / 2.0, minY, maxY);
    CGFloat belowY = CGRectGetMaxY(cutout) + linkGap;
    CGFloat aboveY = CGRectGetMinY(cutout) - linkGap - cardSize.height;
    CGFloat rightX = CGRectGetMaxX(cutout) + linkGap;
    CGFloat leftX = CGRectGetMinX(cutout) - linkGap - cardWidth;

    NSArray<NSValue *> *below = @[[NSValue valueWithCGPoint:CGPointMake(alignedX, belowY)]];
    NSArray<NSValue *> *above = @[[NSValue valueWithCGPoint:CGPointMake(alignedX, aboveY)]];
    NSArray<NSValue *> *right = @[[NSValue valueWithCGPoint:CGPointMake(rightX, alignedY)]];
    NSArray<NSValue *> *left = @[[NSValue valueWithCGPoint:CGPointMake(leftX, alignedY)]];

    BOOL preferAbove = CGRectGetMidY(cutout) > size.height * 0.64;
    BOOL preferRight = CGRectGetMidX(cutout) < size.width * 0.30;
    BOOL preferLeft = CGRectGetMidX(cutout) > size.width * 0.70;
    NSMutableArray<NSValue *> *candidates = [NSMutableArray array];
    if (preferAbove) {
        [candidates addObjectsFromArray:above];
        [candidates addObjectsFromArray:below];
        [candidates addObjectsFromArray:left];
        [candidates addObjectsFromArray:right];
    } else if (preferRight) {
        [candidates addObjectsFromArray:right];
        [candidates addObjectsFromArray:below];
        [candidates addObjectsFromArray:above];
        [candidates addObjectsFromArray:left];
    } else if (preferLeft) {
        [candidates addObjectsFromArray:left];
        [candidates addObjectsFromArray:below];
        [candidates addObjectsFromArray:above];
        [candidates addObjectsFromArray:right];
    } else {
        [candidates addObjectsFromArray:below];
        [candidates addObjectsFromArray:above];
        [candidates addObjectsFromArray:right];
        [candidates addObjectsFromArray:left];
    }

    CGRect finalFrame = CGRectZero;
    BOOL found = NO;
    for (NSValue *value in candidates) {
        CGPoint point = value.CGPointValue;
        if (point.x >= minX - 0.5 && point.x <= maxX + 0.5 && point.y >= minY - 0.5 && point.y <= maxY + 0.5) {
            finalFrame = CGRectMake(round(point.x), round(point.y), round(cardWidth), round(cardSize.height));
            found = YES;
            break;
        }
    }
    if (!found) {
        CGFloat bestScore = CGFLOAT_MAX;
        for (NSValue *value in candidates) {
            CGPoint point = value.CGPointValue;
            CGFloat clampedX = WitchGuideClamp(point.x, minX, maxX);
            CGFloat clampedY = WitchGuideClamp(point.y, minY, maxY);
            CGFloat score = fabs(clampedX - point.x) + fabs(clampedY - point.y);
            if (score < bestScore) {
                bestScore = score;
                finalFrame = CGRectMake(round(clampedX), round(clampedY), round(cardWidth), round(cardSize.height));
            }
        }
    }

    if (!animated || !self.view.window) {
        if (self.tourAnimator.state == UIViewAnimatingStateActive) {
            [self.tourAnimator stopAnimation:YES];
        }
        self.tourAnimating = NO;
        self.tourCard.frame = finalFrame;
        self.tourCard.transform = CGAffineTransformIdentity;
        [self.spotlightView setCutoutRect:cutout cornerRadius:16.0 animated:NO duration:0.0];
        return;
    }

    self.tourAnimating = YES;
    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc]
        initWithDuration:kWitchGuideTourMoveDuration
        timingParameters:[[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(0.86, 0.0) controlPoint2:CGPointMake(0.07, 1.0)]];
    self.tourAnimator = animator;
    __weak typeof(self) weakSelf = self;
    [animator addAnimations:^{
        weakSelf.tourCard.frame = finalFrame;
    }];
    [animator addCompletion:^(UIViewAnimatingPosition finalPosition) {
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.tourAnimator == animator) {
            strongSelf.tourAnimating = NO;
        }
    }];
    [animator startAnimation];
    [self.spotlightView setCutoutRect:cutout cornerRadius:16.0 animated:YES duration:kWitchGuideTourMoveDuration];
}

#pragma mark - Stage building

- (void)removeStageContent {
    for (UIView *view in [self.stageView.subviews copy]) {
        [view removeFromSuperview];
    }
    self.questionPanel = nil;
    self.questionStack = nil;
    self.questionTitleLabel = nil;
    self.questionSubtitleLabel = nil;
    self.partsBackButton = nil;
    self.answersScrollView = nil;
    self.answersStack = nil;
    self.answerCards = @[];
    self.currentChoices = @[];
}

- (void)showStageWithPhase:(WitchGuidePhase)phase
              questionTitle:(NSString *)titleKey
          questionSubtitle:(nullable NSString *)subtitleKey
                   choices:(NSArray<WitchGuideChoice *> *)choices
                  showBack:(BOOL)showBack
                  animated:(BOOL)animated {
    self.stageTransitionToken += 1;
    NSUInteger token = self.stageTransitionToken;
    BOOL oldStageVisible = (self.phase != WitchGuidePhaseNone &&
                            self.phase != WitchGuidePhaseTour &&
                            self.stageView.hidden == NO &&
                            self.stageView.alpha > 0.01 &&
                            self.view.window != nil);
    if (animated && oldStageVisible) {
        self.stageView.userInteractionEnabled = NO;
        [self resetTourChrome];
        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:0.18
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            weakSelf.stageView.alpha = 0.0;
        } completion:^(BOOL finished) {
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || token != strongSelf.stageTransitionToken) return;
            [strongSelf buildStageWithPhase:phase
                              questionTitle:titleKey
                          questionSubtitle:subtitleKey
                                   choices:choices
                                  showBack:showBack
                                  animated:YES];
        }];
        return;
    }
    [self buildStageWithPhase:phase
                questionTitle:titleKey
            questionSubtitle:subtitleKey
                     choices:choices
                    showBack:showBack
                    animated:animated];
}

- (void)buildStageWithPhase:(WitchGuidePhase)phase
              questionTitle:(NSString *)titleKey
          questionSubtitle:(nullable NSString *)subtitleKey
                   choices:(NSArray<WitchGuideChoice *> *)choices
                  showBack:(BOOL)showBack
                  animated:(BOOL)animated {
    self.phase = phase;
    [self resetTourChrome];
    self.selectionActive = NO;
    self.selectionDismissing = NO;
    self.revealAnimating = NO;

    self.dimView.hidden = NO;
    self.stageView.hidden = NO;
    self.stageView.alpha = 1.0;
    self.stageView.userInteractionEnabled = YES;

    [self removeStageContent];
    self.currentChoices = choices;

    self.questionPanel = [[UIView alloc] initWithFrame:CGRectZero];
    self.questionPanel.backgroundColor = UIColor.clearColor;
    self.questionPanel.clipsToBounds = NO;
    self.questionPanel.accessibilityIdentifier = @"tour.question.panel";
    [self.stageView addSubview:self.questionPanel];

    self.questionTitleLabel = [[UILabel alloc] init];
    self.questionTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.questionTitleLabel.font = [UIFont systemFontOfSize:26.0 weight:UIFontWeightBold];
    self.questionTitleLabel.textColor = UIColor.whiteColor;
    self.questionTitleLabel.numberOfLines = 0;
    self.questionTitleLabel.text = localize(titleKey, nil);
    self.questionTitleLabel.accessibilityIdentifier = @"tour.question";

    self.questionSubtitleLabel = [[UILabel alloc] init];
    self.questionSubtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.questionSubtitleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    self.questionSubtitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.76];
    self.questionSubtitleLabel.numberOfLines = 0;
    self.questionSubtitleLabel.text = subtitleKey ? localize(subtitleKey, nil) : @"";
    self.questionSubtitleLabel.hidden = (subtitleKey.length == 0);

    self.partsBackButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.partsBackButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.partsBackButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.partsBackButton.backgroundColor = UIColor.clearColor;
    self.partsBackButton.contentEdgeInsets = UIEdgeInsetsMake(6.0, 0.0, 6.0, 0.0);
    self.partsBackButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [self.partsBackButton setTitle:localize(@"tour.parts.back", nil) forState:UIControlStateNormal];
    [self.partsBackButton setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.74] forState:UIControlStateNormal];
    [self.partsBackButton addTarget:self action:@selector(partsBackTapped) forControlEvents:UIControlEventTouchUpInside];
    self.partsBackButton.hidden = !showBack;
    self.partsBackButton.accessibilityIdentifier = @"tour.parts.back";

    self.questionStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.questionTitleLabel, self.questionSubtitleLabel, self.partsBackButton
    ]];
    self.questionStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.questionStack.axis = UILayoutConstraintAxisVertical;
    self.questionStack.spacing = 10.0;
    self.questionStack.alignment = UIStackViewAlignmentFill;
    [self.questionStack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [self.questionStack setCustomSpacing:6.0 afterView:self.questionTitleLabel];
    [self.questionStack setCustomSpacing:16.0 afterView:self.questionSubtitleLabel];
    [self.questionPanel addSubview:self.questionStack];

    [NSLayoutConstraint activateConstraints:@[
        [self.questionStack.centerYAnchor constraintEqualToAnchor:self.questionPanel.centerYAnchor],
        [self.questionStack.leadingAnchor constraintEqualToAnchor:self.questionPanel.leadingAnchor constant:16.0],
        [self.questionStack.trailingAnchor constraintEqualToAnchor:self.questionPanel.trailingAnchor constant:-16.0],
        [self.questionTitleLabel.widthAnchor constraintEqualToAnchor:self.questionStack.widthAnchor],
        [self.questionSubtitleLabel.widthAnchor constraintEqualToAnchor:self.questionStack.widthAnchor],
        [self.partsBackButton.heightAnchor constraintGreaterThanOrEqualToConstant:30.0],
        [self.partsBackButton.widthAnchor constraintEqualToAnchor:self.questionStack.widthAnchor],
    ]];

    self.answersScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.answersScrollView.backgroundColor = UIColor.clearColor;
    self.answersScrollView.alwaysBounceVertical = NO;
    self.answersScrollView.showsVerticalScrollIndicator = YES;
    self.answersScrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.answersScrollView.accessibilityIdentifier = @"tour.answers";
    [self.stageView addSubview:self.answersScrollView];

    self.answersStack = [[UIView alloc] initWithFrame:CGRectZero];
    self.answersStack.backgroundColor = UIColor.clearColor;
    [self.answersScrollView addSubview:self.answersStack];

    NSMutableArray<WitchGuideAnswerCardView *> *cards = [NSMutableArray arrayWithCapacity:choices.count];
    for (NSInteger i = 0; i < (NSInteger)choices.count; i++) {
        WitchGuideAnswerCardView *card = [self answerCardForChoice:choices[(NSUInteger)i] interactive:YES];
        card.tag = i;
        card.accessibilityIdentifier = [NSString stringWithFormat:@"tour.answer.%ld", (long)i];
        [card addTarget:self action:@selector(answerCardTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.answersStack addSubview:card];
        [cards addObject:card];
    }
    self.answerCards = cards;

    [self layoutStage];

    if (animated && self.view.window) {
        if (self.dimView.alpha < 0.01) {
            self.dimView.alpha = 0.0;
            [UIView animateWithDuration:0.30
                                  delay:0.0
                                options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                self.dimView.alpha = 1.0;
            } completion:nil];
        } else {
            self.dimView.alpha = 1.0;
        }
    } else {
        self.dimView.alpha = 1.0;
    }
    [self revealStageAnimated:animated];
}

- (void)revealStageAnimated:(BOOL)animated {
    if (!self.questionPanel || self.answerCards.count == 0) return;
    if (!animated || !self.view.window) {
        self.questionPanel.alpha = 1.0;
        self.questionPanel.transform = CGAffineTransformIdentity;
        for (WitchGuideAnswerCardView *card in self.answerCards) {
            card.alpha = 1.0;
            card.transform = CGAffineTransformIdentity;
        }
        self.revealAnimating = NO;
        return;
    }

    self.revealAnimating = YES;
    self.questionPanel.alpha = 0.0;
    self.questionPanel.transform = CGAffineTransformMakeTranslation(0.0, 16.0);
    for (WitchGuideAnswerCardView *card in self.answerCards) {
        card.alpha = 0.0;
        card.transform = CGAffineTransformMakeTranslation(0.0, -14.0);
    }

    [UIView animateWithDuration:0.36
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.questionPanel.alpha = 1.0;
        self.questionPanel.transform = CGAffineTransformIdentity;
    } completion:nil];

    __weak typeof(self) weakSelf = self;
    [self.answerCards enumerateObjectsUsingBlock:^(WitchGuideAnswerCardView *card, NSUInteger idx, BOOL *stop) {
        NSTimeInterval delay = 0.14 + 0.06 * (NSTimeInterval)idx;
        BOOL isLast = (idx == weakSelf.answerCards.count - 1);
        [UIView animateWithDuration:0.30
                              delay:delay
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            card.alpha = 1.0;
            card.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            if (isLast) {
                weakSelf.revealAnimating = NO;
            }
        }];
    }];
}

- (void)showPromptPhaseAnimated:(BOOL)animated {
    [self resetTourChrome];
    [self showStageWithPhase:WitchGuidePhasePrompt
              questionTitle:@"tour.prompt.question"
          questionSubtitle:nil
                   choices:[self promptChoices]
                  showBack:NO
                  animated:animated];
}

- (void)showComprehensionPhaseAnimated:(BOOL)animated {
    if (self.endingTour) return;
    if (self.phase == WitchGuidePhaseTour) {
        self.endingTour = YES;
        self.sceneTransitionToken += 1;
        [self cancelAutoAdvanceTimer];
        self.tapGesture.enabled = NO;
        self.holdGesture.enabled = NO;
        self.holdEligible = NO;
        __weak typeof(self) weakSelf = self;
        [self fadeOutTourChromeThen:^{
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.closingGuide) return;
            [strongSelf restoreHostToRootAnimated:YES completion:^{
                WitchGuideViewController *ss = weakSelf;
                if (!ss || ss.closingGuide) return;
                [ss buildComprehensionStageAnimated:animated];
            }];
        }];
        return;
    }
    [self buildComprehensionStageAnimated:animated];
}

- (void)buildComprehensionStageAnimated:(BOOL)animated {
    self.endingTour = NO;
    [self showStageWithPhase:WitchGuidePhaseComprehension
              questionTitle:@"tour.quiz.question"
          questionSubtitle:nil
                   choices:[self comprehensionChoices]
                  showBack:NO
                  animated:animated];
}

- (void)showPartsPhaseAnimated:(BOOL)animated {
    [self resetTourChrome];
    [self showStageWithPhase:WitchGuidePhaseParts
              questionTitle:@"tour.parts.question"
          questionSubtitle:@"tour.parts.subtitle"
                   choices:[self partChoices]
                  showBack:YES
                  animated:animated];
}

- (void)partsBackTapped {
    if (self.selectionActive || self.selectionDismissing) return;
    [HapticManager.shared play:HapticTypeSelection];
    [self showComprehensionPhaseAnimated:YES];
}

#pragma mark - Tour

- (NSArray<WitchGuideStep *> *)allSteps {
    NSMutableArray<WitchGuideStep *> *steps = [NSMutableArray array];
    for (WitchGuidePart *part in self.parts) {
        [steps addObjectsFromArray:part.steps];
    }
    return steps;
}

- (void)resetTourChrome {
    [self cancelAutoAdvanceTimer];
    [self stopHoldTracking];
    self.tourAnimating = NO;
    if (self.tourAnimator.state == UIViewAnimatingStateActive) {
        [self.tourAnimator stopAnimation:YES];
    }
    self.tourAnimator = nil;
    self.tapGesture.enabled = NO;
    self.holdGesture.enabled = NO;
    self.holdEligible = NO;
    self.tourCard.hidden = YES;
    self.tourCard.alpha = 1.0;
    self.tourCard.transform = CGAffineTransformIdentity;
    self.spotlightView.hidden = YES;
    self.spotlightView.alpha = 1.0;
    self.currentCutoutRect = CGRectZero;
}

- (void)fadeOutTourChromeThen:(void (^)(void))completion {
    [self cancelAutoAdvanceTimer];
    [self stopHoldTracking];
    self.tapGesture.enabled = NO;
    self.holdGesture.enabled = NO;
    self.holdEligible = NO;
    self.tourAnimating = NO;
    if (self.tourAnimator.state == UIViewAnimatingStateActive) {
        [self.tourAnimator stopAnimation:YES];
    }
    self.tourAnimator = nil;

    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.22
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        weakSelf.tourCard.alpha = 0.0;
        weakSelf.spotlightView.alpha = 0.0;
    } completion:^(BOOL finished) {
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.tourCard.hidden = YES;
        strongSelf.tourCard.alpha = 1.0;
        strongSelf.spotlightView.hidden = YES;
        strongSelf.spotlightView.alpha = 1.0;
        if (completion) completion();
    }];
}

- (void)beginTourForPartIndex:(NSInteger)partIndex {
    self.stageTransitionToken += 1;
    self.sceneTransitionToken += 1;
    [self cancelAutoAdvanceTimer];
    self.endingTour = NO;
    self.tourPreparingScene = NO;
    [self resetTourChrome];
    self.selectionActive = NO;
    self.selectionDismissing = NO;
    self.selectedChoice = nil;
    [self clearSelectionOverlayViews];

    if (partIndex >= 0 && partIndex < (NSInteger)self.parts.count) {
        self.activeSteps = self.parts[(NSUInteger)partIndex].steps;
    } else {
        self.activeSteps = [self allSteps];
    }
    self.currentStepIndex = -1;

    __weak typeof(self) weakSelf = self;
    void (^startChrome)(void) = ^{
        [weakSelf startTourChrome];
    };

    BOOL stageVisible = (self.stageView.hidden == NO && self.stageView.alpha > 0.01);
    if (stageVisible) {
        self.stageView.userInteractionEnabled = NO;
        [UIView animateWithDuration:0.20
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            weakSelf.stageView.alpha = 0.0;
            weakSelf.dimView.alpha = 0.0;
        } completion:^(BOOL finished) {
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.closingGuide) return;
            strongSelf.stageView.hidden = YES;
            strongSelf.stageView.alpha = 1.0;
            strongSelf.stageView.userInteractionEnabled = YES;
            strongSelf.dimView.hidden = YES;
            strongSelf.dimView.alpha = 0.0;
            startChrome();
        }];
    } else {
        self.stageView.hidden = YES;
        self.stageView.alpha = 1.0;
        self.stageView.userInteractionEnabled = YES;
        self.dimView.hidden = YES;
        self.dimView.alpha = 0.0;
        startChrome();
    }
}

- (void)startTourChrome {
    if (self.closingGuide) return;
    self.phase = WitchGuidePhaseTour;
    self.endingTour = NO;
    self.tourPreparingScene = NO;
    self.tourCard.hidden = NO;
    self.spotlightView.hidden = NO;
    self.tourCard.alpha = 0.0;
    self.spotlightView.alpha = 0.0;
    self.tourCard.transform = CGAffineTransformIdentity;
    self.tapGesture.enabled = YES;
    self.holdGesture.enabled = YES;

    BOOL found = [self advanceToNextAvailableTourStepFrom:-1 animated:YES];
    if (!found) {
        [self resetTourChrome];
        [self showComprehensionPhaseAnimated:YES];
        return;
    }
}

- (WitchGuideScene)requiredSceneForStep:(WitchGuideStep *)step {
    NSString *target = step.targetIdentifier;
    if ([target hasPrefix:@"account."]) return WitchGuideSceneAccount;
    if ([target hasPrefix:@"versions."]) return WitchGuideSceneVersions;
    if ([target hasPrefix:@"mod."]) return WitchGuideSceneMod;
    return WitchGuideSceneRoot;
}

- (void)switchHostToTab:(SidebarTab)tab animated:(BOOL)animated completion:(nullable void (^)(void))completion {
    id<WitchRootHost> host = self.hostRoot;
    MainCoordinator *coordinator = host.coordinator;
    if (!coordinator) {
        if (completion) completion();
        return;
    }
    SidebarTab current = SidebarTabGame;
    if ([coordinator respondsToSelector:@selector(currentSidebarTab)]) {
        current = [coordinator currentSidebarTab];
    }
    if (current == tab) {
        if (!completion) return;
        if (animated) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), completion);
        } else {
            completion();
        }
        return;
    }
    [coordinator switchToTab:tab];
    if (!completion) return;
    NSTimeInterval delay = animated ? 0.40 : 0.05;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), completion);
}

- (void)restoreHostToRootAnimated:(BOOL)animated completion:(nullable void (^)(void))completion {
    id<WitchRootHost> host = self.hostRoot;
    if (!host) {
        self.currentScene = WitchGuideSceneRoot;
        if (completion) completion();
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^afterDismiss)(void) = ^{
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf switchHostToTab:strongSelf.initialSidebarTab animated:animated completion:^{
            WitchGuideViewController *innerSelf = weakSelf;
            if (!innerSelf) return;
            innerSelf.currentScene = WitchGuideSceneRoot;
            if (completion) completion();
        }];
    };
    if (host.presentedViewController) {
        [host dismissViewControllerAnimated:animated completion:afterDismiss];
    } else {
        afterDismiss();
    }
}

- (void)applyHostScene:(WitchGuideScene)scene token:(NSUInteger)token completion:(void (^)(void))completion {
    id<WitchRootHost> host = self.hostRoot;
    MainCoordinator *coordinator = host.coordinator;
    __weak typeof(self) weakSelf = self;

    if (scene == WitchGuideSceneRoot) {
        void (^afterDismiss)(void) = ^{
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.closingGuide || token != strongSelf.sceneTransitionToken) return;
            [strongSelf switchHostToTab:strongSelf.initialSidebarTab animated:YES completion:^{
                WitchGuideViewController *innerSelf = weakSelf;
                if (!innerSelf || innerSelf.closingGuide || token != innerSelf.sceneTransitionToken) return;
                innerSelf.currentScene = WitchGuideSceneRoot;
                if (completion) completion();
            }];
        };
        if (host.presentedViewController) {
            [host dismissViewControllerAnimated:YES completion:afterDismiss];
        } else {
            afterDismiss();
        }
        return;
    }

    if (!coordinator) {
        if (completion) completion();
        return;
    }

    if (scene == WitchGuideSceneAccount || scene == WitchGuideSceneVersions) {
        void (^presentScene)(void) = ^{
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.closingGuide || token != strongSelf.sceneTransitionToken) return;
            MainCoordinator *innerCoordinator = strongSelf.hostRoot.coordinator;
            if (!innerCoordinator) return;
            void (^presented)(void) = ^{
                WitchGuideViewController *innerSelf = weakSelf;
                if (!innerSelf || innerSelf.closingGuide || token != innerSelf.sceneTransitionToken) return;
                innerSelf.currentScene = scene;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    WitchGuideViewController *finalSelf = weakSelf;
                    if (!finalSelf || finalSelf.closingGuide || token != finalSelf.sceneTransitionToken) return;
                    if (completion) completion();
                });
            };
            if (scene == WitchGuideSceneAccount) {
                [innerCoordinator showAccountWithCompletion:presented];
            } else {
                [innerCoordinator showAddVersionWithCompletion:presented];
            }
        };
        if (host.presentedViewController) {
            [host dismissViewControllerAnimated:YES completion:presentScene];
        } else {
            presentScene();
        }
        return;
    }

    if (scene == WitchGuideSceneMod) {
        void (^openMod)(void) = ^{
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.closingGuide || token != strongSelf.sceneTransitionToken) return;
            [strongSelf switchHostToTab:SidebarTabMod animated:YES completion:^{
                WitchGuideViewController *innerSelf = weakSelf;
                if (!innerSelf || innerSelf.closingGuide || token != innerSelf.sceneTransitionToken) return;
                innerSelf.currentScene = WitchGuideSceneMod;
                if (completion) completion();
            }];
        };
        if (host.presentedViewController) {
            [host dismissViewControllerAnimated:YES completion:openMod];
        } else {
            openMod();
        }
    }
}

- (void)cancelAutoAdvanceTimer {
    [self.autoAdvanceTimer invalidate];
    self.autoAdvanceTimer = nil;
}

- (void)scheduleAutoAdvanceForStep:(WitchGuideStep *)step {
    [self cancelAutoAdvanceTimer];
    if (step.autoAdvanceDelay <= 0.0) return;
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:step.autoAdvanceDelay repeats:NO block:^(NSTimer *t) {
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.autoAdvanceTimer != t) return;
        strongSelf.autoAdvanceTimer = nil;
        if (strongSelf.closingGuide || strongSelf.endingTour || strongSelf.phase != WitchGuidePhaseTour) return;
        if (strongSelf.selectionActive || strongSelf.tourPreparingScene) return;
        if (![strongSelf advanceToNextAvailableTourStepFrom:strongSelf.currentStepIndex animated:YES]) {
            [strongSelf showComprehensionPhaseAnimated:YES];
        }
    }];
    self.autoAdvanceTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)revealTourChromeAnimated:(BOOL)animated {
    if (self.phase != WitchGuidePhaseTour || !self.tourCard || !self.spotlightView) return;
    BOOL wasHidden = self.tourCard.hidden || self.tourCard.alpha <= 0.01 ||
        self.spotlightView.hidden || self.spotlightView.alpha <= 0.01;
    self.tourCard.hidden = NO;
    self.spotlightView.hidden = NO;
    if (!wasHidden) {
        self.tourCard.alpha = 1.0;
        self.spotlightView.alpha = 1.0;
        return;
    }
    if (!animated || !self.view.window) {
        self.tourCard.alpha = 1.0;
        self.spotlightView.alpha = 1.0;
        return;
    }
    self.tourCard.alpha = 0.0;
    self.spotlightView.alpha = 0.0;
    [UIView animateWithDuration:0.34
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.tourCard.alpha = 1.0;
        self.spotlightView.alpha = 1.0;
    } completion:nil];
}

- (void)beginSceneTransitionToScene:(WitchGuideScene)scene stepIndex:(NSInteger)stepIndex animated:(BOOL)animated {
    if (self.tourPreparingScene || self.closingGuide) return;
    self.tourPreparingScene = YES;
    self.currentStepIndex = stepIndex;
    [self cancelAutoAdvanceTimer];
    [self stopHoldTracking];
    self.tapGesture.enabled = NO;
    self.holdGesture.enabled = NO;
    self.holdEligible = NO;
    self.tourAnimating = NO;
    if (self.tourAnimator.state == UIViewAnimatingStateActive) {
        [self.tourAnimator stopAnimation:YES];
    }
    self.tourAnimator = nil;
    NSUInteger token = ++self.sceneTransitionToken;
    __weak typeof(self) weakSelf = self;
    void (^openScene)(void) = ^{
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.closingGuide || token != strongSelf.sceneTransitionToken) return;
        [strongSelf applyHostScene:scene token:token completion:^{
            WitchGuideViewController *innerSelf = weakSelf;
            if (!innerSelf || innerSelf.closingGuide || token != innerSelf.sceneTransitionToken) return;
            innerSelf.tourPreparingScene = NO;
            innerSelf.currentStepIndex = stepIndex - 1;
            if (![innerSelf advanceToNextAvailableTourStepFrom:(stepIndex - 1) animated:animated]) {
                [innerSelf showComprehensionPhaseAnimated:YES];
            }
        }];
    };
    if (!self.tourCard.hidden && self.tourCard.alpha > 0.01) {
        [self fadeOutTourChromeThen:openScene];
    } else {
        self.tourCard.hidden = YES;
        self.tourCard.alpha = 1.0;
        self.spotlightView.hidden = YES;
        self.spotlightView.alpha = 1.0;
        openScene();
    }
}

- (BOOL)targetRectForStep:(WitchGuideStep *)step rect:(CGRect *)outRect {
    if (!step || !outRect) return NO;
    id<WitchRootHost> root = self.hostRoot;
    if (!root || ![root respondsToSelector:@selector(witchTourTargetViewForIdentifier:)]) return NO;
    id<WitchGuideTargetProvider> provider = (id<WitchGuideTargetProvider>)root;
    UIView *target = [provider witchTourTargetViewForIdentifier:step.targetIdentifier];
    if (!target || target.hidden || target.alpha <= 0.05 || target.window == nil) return NO;

    CGRect rect = [target convertRect:target.bounds toView:self.view];
    CGRect clipped = CGRectIntersection(rect, self.view.bounds);
    if (CGRectIsNull(clipped) || clipped.size.width < 2.0 || clipped.size.height < 2.0) return NO;
    *outRect = clipped;
    return YES;
}

- (BOOL)advanceToNextAvailableTourStepFrom:(NSInteger)fromIndex animated:(BOOL)animated {
    if (self.tourPreparingScene || self.endingTour || self.closingGuide) return NO;
    for (NSInteger i = MAX(0, fromIndex + 1); i < (NSInteger)self.activeSteps.count; i++) {
        WitchGuideStep *step = self.activeSteps[(NSUInteger)i];
        WitchGuideScene requiredScene = [self requiredSceneForStep:step];
        if (requiredScene != self.currentScene) {
            [self beginSceneTransitionToScene:requiredScene stepIndex:i animated:animated];
            return YES;
        }
        CGRect targetRect = CGRectZero;
        if ([self targetRectForStep:step rect:&targetRect]) {
            self.currentStepIndex = i;
            [self displayTourStepAtIndex:i targetRect:targetRect animated:animated];
            return YES;
        }
    }
    return NO;
}

- (void)displayTourStepAtIndex:(NSInteger)index targetRect:(CGRect)targetRect animated:(BOOL)animated {
    if (self.phase == WitchGuidePhaseTour && !self.tourPreparingScene && !self.endingTour) {
        self.tapGesture.enabled = YES;
        self.holdGesture.enabled = YES;
    }
    WitchGuideStep *step = self.activeSteps[(NSUInteger)index];
    NSString *partTitle = @"";
    if (step.partIndex >= 0 && step.partIndex < (NSInteger)self.parts.count) {
        partTitle = localize(self.parts[(NSUInteger)step.partIndex].titleKey, nil);
    }
    NSString *counter = [NSString stringWithFormat:localize(@"tour.counter", nil),
                         (long)(index + 1), (long)self.activeSteps.count];
    NSString *title = localize(step.titleKey, nil);
    NSString *body = localize(step.bodyKey, nil);
    NSString *note = step.noteKey ? localize(step.noteKey, nil) : nil;
    NSString *hint = [NSString stringWithFormat:localize(@"tour.hint", nil), (long)kWitchGuideHoldDuration];
    [self.tourCard configureBadge:partTitle counter:counter title:title body:body note:note hint:hint];
    CGFloat guideProgress = self.activeSteps.count > 0 ? (CGFloat)(index + 1) / (CGFloat)self.activeSteps.count : 0.0;
    [self.tourCard setGuideProgress:guideProgress];
    [self.tourCard setHoldProgress:0.0];

    BOOL chromeVisible = (self.tourCard.hidden == NO && self.tourCard.alpha > 0.01 &&
                          self.spotlightView.hidden == NO && self.spotlightView.alpha > 0.01);
    [self layoutTourWithTargetRect:targetRect animated:(animated && chromeVisible)];
    [self revealTourChromeAnimated:(animated && !chromeVisible)];
    [self scheduleAutoAdvanceForStep:step];
}

- (void)refreshTourForCurrentSize {
    if (self.phase != WitchGuidePhaseTour || self.selectionActive || self.tourPreparingScene || self.endingTour) return;
    if (self.currentStepIndex < 0 || self.currentStepIndex >= (NSInteger)self.activeSteps.count) return;
    WitchGuideStep *step = self.activeSteps[(NSUInteger)self.currentStepIndex];
    CGRect targetRect = CGRectZero;
    if ([self targetRectForStep:step rect:&targetRect]) {
        [self layoutTourWithTargetRect:targetRect animated:NO];
        return;
    }
    if (![self advanceToNextAvailableTourStepFrom:self.currentStepIndex animated:NO]) {
        [self showComprehensionPhaseAnimated:YES];
    }
}

- (void)handleTourTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (self.phase != WitchGuidePhaseTour || self.selectionActive || self.tourAnimating) return;
    if (self.tourPreparingScene || self.endingTour || self.closingGuide) return;
    if (self.displayLink != nil || self.holdEligible) return;
    [self cancelAutoAdvanceTimer];
    [HapticManager.shared play:HapticTypeSelection];
    if (![self advanceToNextAvailableTourStepFrom:self.currentStepIndex animated:YES]) {
        [self showComprehensionPhaseAnimated:YES];
    }
}

#pragma mark - Hold tracking

- (BOOL)isPointInTourChrome:(CGPoint)point {
    if (CGRectContainsPoint(self.tourCard.frame, point)) return YES;
    if (!CGRectIsNull(self.currentCutoutRect) && CGRectContainsPoint(self.currentCutoutRect, point)) return YES;
    return NO;
}

- (void)handleHoldGesture:(UILongPressGestureRecognizer *)gesture {
    if (self.phase != WitchGuidePhaseTour || self.selectionActive || self.tourPreparingScene || self.endingTour || self.closingGuide) return;
    CGPoint point = [gesture locationInView:self.view];
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            if ([self isPointInTourChrome:point]) {
                self.holdEligible = NO;
                [self resetHoldTracking];
            } else {
                [self cancelAutoAdvanceTimer];
                self.holdEligible = YES;
                [self beginHoldTracking];
            }
            break;
        case UIGestureRecognizerStateChanged:
            if (self.holdEligible && [self isPointInTourChrome:point]) {
                self.holdEligible = NO;
                [self resetHoldTracking];
            }
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            self.holdEligible = NO;
            [self resetHoldTracking];
            break;
        default:
            break;
    }
}

- (void)beginHoldTracking {
    if (self.displayLink) return;
    self.holdStartTime = CACurrentMediaTime();
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(holdTick:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)holdTick:(CADisplayLink *)link {
    if (self.phase != WitchGuidePhaseTour || !self.holdEligible || self.tourPreparingScene || self.endingTour || self.closingGuide) {
        [self stopHoldTracking];
        return;
    }
    CFTimeInterval elapsed = CACurrentMediaTime() - self.holdStartTime;
    CGFloat progress = (CGFloat)(elapsed / kWitchGuideHoldDuration);
    if (progress >= 1.0) {
        [self.tourCard setHoldProgress:1.0];
        [self stopHoldTracking];
        self.holdEligible = NO;
        [self showComprehensionPhaseAnimated:YES];
        return;
    }
    [self.tourCard setHoldProgress:MAX(0.0, progress)];
}

- (void)stopHoldTracking {
    [self.displayLink invalidate];
    self.displayLink = nil;
    self.holdStartTime = 0.0;
    [self.tourCard setHoldProgress:0.0];
}

- (void)resetHoldTracking {
    [self stopHoldTracking];
}


#pragma mark - Selection and confirmation

- (void)answerCardTapped:(WitchGuideAnswerCardView *)card {
    if (self.selectionActive || self.selectionDismissing || self.revealAnimating) return;
    if (self.phase == WitchGuidePhaseNone || self.phase == WitchGuidePhaseTour) return;
    NSInteger index = card.tag;
    if (index < 0 || index >= (NSInteger)self.currentChoices.count) return;
    WitchGuideChoice *choice = self.currentChoices[(NSUInteger)index];
    [HapticManager.shared play:HapticTypeSelection];
    [self beginSelectionWithChoice:choice card:card index:index];
}

- (void)beginSelectionWithChoice:(WitchGuideChoice *)choice card:(WitchGuideAnswerCardView *)card index:(NSInteger)index {
    [self stopHoldTracking];
    self.selectionActive = YES;
    self.selectionDismissing = NO;
    self.selectedChoice = choice;
    self.revealAnimating = NO;
    self.selectionOriginRect = [card.superview convertRect:card.frame toView:self.view];

    NSMutableArray<UIView *> *fadingViews = [NSMutableArray array];
    if (self.questionPanel) [fadingViews addObject:self.questionPanel];
    for (WitchGuideAnswerCardView *answerCard in self.answerCards) {
        if (answerCard != card) [fadingViews addObject:answerCard];
    }
    [UIView animateWithDuration:0.20
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        for (UIView *view in fadingViews) view.alpha = 0.0;
    } completion:nil];
    card.alpha = 0.0;

    [self clearSelectionOverlayViews];
    self.selectionOverlay.hidden = NO;
    self.selectionOverlay.alpha = 1.0;
    [self.view bringSubviewToFront:self.selectionOverlay];
    self.focusBackdrop.hidden = NO;
    self.focusBackdrop.alpha = 0.0;
    self.focusBackdrop.frame = self.selectionOverlay.bounds;

    WitchGuideAnswerCardView *selectionCard = [self answerCardForChoice:choice interactive:NO];
    selectionCard.translatesAutoresizingMaskIntoConstraints = YES;
    selectionCard.frame = self.selectionOriginRect;
    selectionCard.transform = CGAffineTransformIdentity;
    selectionCard.alpha = 1.0;
    selectionCard.accessibilityIdentifier = @"tour.selection.card";
    [self.selectionOverlay addSubview:selectionCard];
    self.selectionCard = selectionCard;

    CGSize boundsSize = self.view.bounds.size;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat maximumWidth = MIN(400.0, MAX(160.0, boundsSize.width - 48.0));
    CGFloat cardWidth = MIN(maximumWidth, MAX(320.0, self.selectionOriginRect.size.width));
    if (boundsSize.width < 390.0) {
        cardWidth = MIN(cardWidth, MAX(160.0, boundsSize.width - 32.0));
    }
    CGSize cardSize = [selectionCard preferredSizeForWidth:cardWidth];
    CGFloat confirmWidth = MIN(maximumWidth, MAX(cardWidth, 320.0));
    if (boundsSize.width < 390.0) {
        confirmWidth = MIN(confirmWidth, MAX(160.0, boundsSize.width - 32.0));
    }

    NSString *noteText = choice.noteKey.length > 0 ? localize(choice.noteKey, nil) : nil;
    UIFont *noteFont = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    CGFloat noteHeight = 0.0;
    if (noteText.length > 0) {
        noteHeight = WitchGuideTextHeight(noteText, noteFont, MAX(60.0, confirmWidth - 24.0)) + 20.0;
    }
    CGFloat confirmHeight = (noteText.length > 0 ? noteHeight + 12.0 : 0.0) + 48.0;
    CGFloat gap = 18.0;
    CGFloat visualCardHeight = cardSize.height * 1.06;
    CGFloat totalHeight = visualCardHeight + gap + confirmHeight;
    CGFloat topLimit = safe.top + 16.0;
    CGFloat bottomLimit = boundsSize.height - safe.bottom - 16.0;
    CGFloat availableHeight = MAX(0.0, bottomLimit - topLimit);
    CGFloat groupTop = topLimit + MAX(0.0, (availableHeight - totalHeight) / 2.0);
    if (totalHeight > availableHeight) {
        groupTop = topLimit;
    }
    CGFloat cardCenterY = groupTop + visualCardHeight / 2.0;
    CGRect finalFrame = CGRectMake(round((boundsSize.width - cardWidth) / 2.0),
                                   round(cardCenterY - cardSize.height / 2.0),
                                   round(cardWidth),
                                   round(cardSize.height));
    CGFloat confirmTop = groupTop + visualCardHeight + gap;

    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc]
        initWithDuration:kWitchGuideSelectionMoveDuration
        timingParameters:WitchGuideEaseInOutTiming()];
    self.selectionAnimator = animator;
    __weak typeof(self) weakSelf = self;
    [animator addAnimations:^{
        weakSelf.focusBackdrop.alpha = 1.0;
        weakSelf.selectionCard.frame = finalFrame;
        weakSelf.selectionCard.transform = CGAffineTransformMakeScale(1.06, 1.06);
    }];
    [animator startAnimation];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.38 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!strongSelf.selectionActive || strongSelf.selectionDismissing) return;
        [strongSelf revealConfirmContainerWithChoice:choice
                                          confirmWidth:confirmWidth
                                           confirmTop:confirmTop
                                                noteText:noteText
                                              noteHeight:noteHeight
                                           cardHeight:cardSize.height];
    });
}

- (void)revealConfirmContainerWithChoice:(WitchGuideChoice *)choice
                           confirmWidth:(CGFloat)confirmWidth
                            confirmTop:(CGFloat)confirmTop
                               noteText:(nullable NSString *)noteText
                             noteHeight:(CGFloat)noteHeight
                            cardHeight:(CGFloat)cardHeight {
    if (!self.selectionActive || self.selectionDismissing) return;
    if (self.confirmContainer) {
        [self.confirmContainer removeFromSuperview];
        self.confirmContainer = nil;
    }

    BOOL hasNote = (noteText.length > 0);
    CGFloat buttonsY = hasNote ? noteHeight + 12.0 : 0.0;
    CGFloat containerHeight = buttonsY + 48.0;
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(round((self.view.bounds.size.width - confirmWidth) / 2.0),
                                                                  round(confirmTop),
                                                                  round(confirmWidth),
                                                                  round(containerHeight))];
    container.backgroundColor = UIColor.clearColor;
    container.accessibilityIdentifier = @"tour.confirm";
    container.alpha = 0.0;
    container.transform = CGAffineTransformMakeTranslation(0.0, 14.0);
    [self.selectionOverlay addSubview:container];
    self.confirmContainer = container;

    if (hasNote) {
        UILabel *noteLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, confirmWidth, noteHeight)];
        noteLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.50];
        noteLabel.layer.cornerRadius = 14.0;
        noteLabel.clipsToBounds = YES;
        noteLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
        noteLabel.textColor = UIColor.whiteColor;
        noteLabel.textAlignment = NSTextAlignmentCenter;
        noteLabel.numberOfLines = 0;
        noteLabel.text = noteText;
        noteLabel.accessibilityIdentifier = @"tour.confirm.note";
        [container addSubview:noteLabel];
        self.confirmNoteLabel = noteLabel;
    } else {
        self.confirmNoteLabel = nil;
    }

    CGFloat buttonGap = 12.0;
    CGFloat buttonWidth = floor((confirmWidth - buttonGap) / 2.0);
    UIButton *noButton = [UIButton buttonWithType:UIButtonTypeSystem];
    noButton.frame = CGRectMake(0.0, buttonsY, buttonWidth, 48.0);
    noButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    noButton.layer.cornerRadius = 15.0;
    noButton.layer.borderWidth = 1.0;
    noButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.36].CGColor;
    noButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    [noButton setTitle:localize(@"tour.confirm.no", nil) forState:UIControlStateNormal];
    [noButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [noButton addTarget:self action:@selector(confirmNoTapped) forControlEvents:UIControlEventTouchUpInside];
    noButton.accessibilityIdentifier = @"tour.confirm.no";
    [container addSubview:noButton];

    UIButton *yesButton = [UIButton buttonWithType:UIButtonTypeSystem];
    yesButton.frame = CGRectMake(confirmWidth - buttonWidth, buttonsY, buttonWidth, 48.0);
    yesButton.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    yesButton.layer.cornerRadius = 15.0;
    yesButton.backgroundColor = ThemeManager.shared.accentColor;
    [yesButton setTitle:localize(@"tour.confirm.yes", nil) forState:UIControlStateNormal];
    [yesButton setTitleColor:ThemeManager.shared.buttonTextColor forState:UIControlStateNormal];
    [yesButton addTarget:self action:@selector(confirmYesTapped) forControlEvents:UIControlEventTouchUpInside];
    yesButton.accessibilityIdentifier = @"tour.confirm.yes";
    [container addSubview:yesButton];

    self.confirmNoButton = noButton;
    self.confirmYesButton = yesButton;

    [UIView animateWithDuration:0.25
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        container.alpha = 1.0;
        container.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)clearSelectionOverlayViews {
    if (self.selectionAnimator.state == UIViewAnimatingStateActive) {
        [self.selectionAnimator stopAnimation:YES];
    }
    self.selectionAnimator = nil;
    [self.selectionCard removeFromSuperview];
    self.selectionCard = nil;
    [self.confirmContainer removeFromSuperview];
    self.confirmContainer = nil;
    self.confirmNoteLabel = nil;
    self.confirmNoButton = nil;
    self.confirmYesButton = nil;
    self.focusBackdrop.hidden = YES;
    self.focusBackdrop.alpha = 0.0;
    self.selectionOverlay.hidden = YES;
    self.selectionOverlay.alpha = 1.0;
}

- (void)restoreStageAfterCancelledSelectionAnimated:(BOOL)animated completion:(void (^)(void))completion {
    if (!self.questionPanel) {
        self.revealAnimating = NO;
        if (completion) completion();
        return;
    }
    for (WitchGuideAnswerCardView *card in self.answerCards) {
        card.hidden = NO;
    }
    void (^apply)(void) = ^{
        if (self.questionPanel) {
            self.questionPanel.alpha = 1.0;
            self.questionPanel.transform = CGAffineTransformIdentity;
        }
        for (WitchGuideAnswerCardView *card in self.answerCards) {
            card.hidden = NO;
            card.alpha = 1.0;
            card.transform = CGAffineTransformIdentity;
        }
    };
    if (animated && self.view.window) {
        [UIView animateWithDuration:0.28
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:apply
                         completion:^(BOOL finished) {
            self.revealAnimating = NO;
            if (completion) completion();
        }];
    } else {
        apply();
        self.revealAnimating = NO;
        if (completion) completion();
    }
}

- (void)abortSelectionForLayoutChange {
    if (!self.selectionActive || self.selectionDismissing) return;
    self.selectionDismissing = YES;
    if (self.selectionAnimator.state == UIViewAnimatingStateActive) {
        [self.selectionAnimator stopAnimation:YES];
    }
    self.selectionAnimator = nil;
    __weak typeof(self) weakSelf = self;
    [self restoreStageAfterCancelledSelectionAnimated:YES completion:^{
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf clearSelectionOverlayViews];
        strongSelf.selectionActive = NO;
        strongSelf.selectionDismissing = NO;
        strongSelf.selectedChoice = nil;
    }];
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        weakSelf.selectionOverlay.alpha = 0.0;
    } completion:nil];
}

- (void)confirmNoTapped {
    if (!self.selectionActive || self.selectionDismissing) return;
    self.selectionDismissing = YES;
    [HapticManager.shared play:HapticTypeLight];
    if (self.selectionAnimator.state == UIViewAnimatingStateActive) {
        [self.selectionAnimator stopAnimation:YES];
    }
    self.selectionAnimator = nil;

    __weak typeof(self) weakSelf = self;
    UIView *confirm = self.confirmContainer;
    [UIView animateWithDuration:0.18
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        confirm.alpha = 0.0;
        confirm.transform = CGAffineTransformMakeTranslation(0.0, 12.0);
    } completion:nil];

    UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc]
        initWithDuration:kWitchGuideSelectionMoveDuration
        timingParameters:WitchGuideEaseInOutTiming()];
    self.selectionAnimator = animator;
    [animator addAnimations:^{
        weakSelf.selectionCard.transform = CGAffineTransformIdentity;
        weakSelf.selectionCard.frame = weakSelf.selectionOriginRect;
        weakSelf.focusBackdrop.alpha = 0.0;
    }];
    [animator addCompletion:^(UIViewAnimatingPosition finalPosition) {
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf restoreStageAfterCancelledSelectionAnimated:YES completion:^{
            [strongSelf clearSelectionOverlayViews];
            strongSelf.selectionActive = NO;
            strongSelf.selectionDismissing = NO;
            strongSelf.selectedChoice = nil;
        }];
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            strongSelf.selectionOverlay.alpha = 0.0;
        } completion:nil];
    }];
    [animator startAnimation];
}

- (void)confirmYesTapped {
    if (!self.selectionActive || self.selectionDismissing) return;
    self.selectionDismissing = YES;
    [HapticManager.shared play:HapticTypeSelection];
    if (self.selectionAnimator.state == UIViewAnimatingStateActive) {
        [self.selectionAnimator stopAnimation:YES];
    }
    self.selectionAnimator = nil;

    WitchGuideChoice *choice = self.selectedChoice;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.22
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        weakSelf.selectionCard.alpha = 0.0;
        weakSelf.selectionCard.transform = CGAffineTransformScale(weakSelf.selectionCard.transform, 0.97, 0.97);
        weakSelf.confirmContainer.alpha = 0.0;
        weakSelf.focusBackdrop.alpha = 0.0;
    } completion:^(BOOL finished) {
        WitchGuideViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf clearSelectionOverlayViews];
        strongSelf.selectionActive = NO;
        strongSelf.selectionDismissing = NO;
        [strongSelf executeChoice:choice];
    }];
}

- (void)executeChoice:(nullable WitchGuideChoice *)choice {
    if (!choice) return;
    switch (choice.action) {
        case WitchGuideChoiceActionStartTour:
        case WitchGuideChoiceActionRestartTour:
            self.selectedChoice = nil;
            [self beginTourForPartIndex:-1];
            break;
        case WitchGuideChoiceActionSkipGuide:
            [WitchGuideViewController markGuideSeen];
            [self closeGuide];
            break;
        case WitchGuideChoiceActionFinishGuide:
            [WitchGuideViewController markGuideSeen];
            [self closeGuide];
            break;
        case WitchGuideChoiceActionShowParts:
            self.selectedChoice = nil;
            [self showPartsPhaseAnimated:YES];
            break;
        case WitchGuideChoiceActionReplayPart:
            self.selectedChoice = nil;
            [self beginTourForPartIndex:choice.partIndex];
            break;
    }
}

- (void)closeGuide {
    if (self.closingGuide) return;
    self.closingGuide = YES;
    self.endingTour = YES;
    self.tourPreparingScene = NO;
    self.stageTransitionToken += 1;
    self.sceneTransitionToken += 1;
    [self cancelAutoAdvanceTimer];
    [self stopHoldTracking];
    self.tapGesture.enabled = NO;
    self.holdGesture.enabled = NO;
    self.holdEligible = NO;
    self.view.userInteractionEnabled = NO;

    [self restoreHostToRootAnimated:YES completion:nil];

    __weak typeof(self) weakSelf = self;
    if (self.view.window) {
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            weakSelf.view.alpha = 0.0;
        } completion:^(BOOL finished) {
            WitchGuideViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf tearDownGuidePresentation];
        }];
    } else {
        [self tearDownGuidePresentation];
    }
}

- (void)tearDownGuidePresentation {
    UIWindow *overlayWindow = self.guideWindow;
    UIWindow *previousWindow = self.previousKeyWindow;
    BOOL wasOverlay = self.usingOverlayWindow;
    self.guideWindow = nil;
    self.previousKeyWindow = nil;
    self.usingOverlayWindow = NO;

    if (wasOverlay && overlayWindow) {
        UIWindow *hostWindow = self.hostRoot.view.window;
        UIWindowScene *scene = overlayWindow.windowScene;
        BOOL canRestorePrevious = (previousWindow && previousWindow.windowScene == scene);
        overlayWindow.hidden = YES;
        overlayWindow.rootViewController = nil;
        if (canRestorePrevious) {
            [previousWindow makeKeyWindow];
        } else if (hostWindow) {
            [hostWindow makeKeyWindow];
        }
        return;
    }

    UIViewController *presenter = self.presentingViewController;
    if (presenter) {
        [presenter dismissViewControllerAnimated:NO completion:nil];
    } else {
        [self dismissViewControllerAnimated:NO completion:nil];
    }
}

@end

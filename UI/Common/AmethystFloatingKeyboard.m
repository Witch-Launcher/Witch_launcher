#import "AmethystFloatingKeyboard.h"
#import "HapticManager.h"
#import "LauncherPreferences.h"
#import "ThemeManager.h"
#import "TrackedTextField.h"
#import "input/RomajiConverter.h"
#import "input/TelexComposer.h"
#import "utils.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

NSNotificationName const AmethystFloatingKeyboardSettingDidChangeNotification = @"AmethystFloatingKeyboardSettingDidChangeNotification";

static NSString * const kPrefFloatingEnabled = @"control.floating_keyboard";
static NSString * const kPrefFloatingFrame = @"control.floating_keyboard_frame";
static NSString * const kRecentEmojisKey = @"amethyst.floatingKeyboard.recentEmojis";

static const CGFloat kFloatingMinWidth = 280.0;
static const CGFloat kFloatingMinHeight = 220.0;
static const CGFloat kFloatingEdgeMargin = 6.0;

static char kPreparedKey;
static char kOriginalAccessoryKey;
static char kDoneAccessoryKey;

typedef NS_ENUM(NSInteger, AmethystFloatingEditAction) {
    AmethystFloatingEditActionUndo = 0,
    AmethystFloatingEditActionRedo,
    AmethystFloatingEditActionCut,
    AmethystFloatingEditActionCopy,
    AmethystFloatingEditActionPaste,
    AmethystFloatingEditActionSelectAll,
};

#pragma mark - Done accessory

@interface UIResponder (AmethystDoneButton)
- (void)amethystDoneButtonTapped:(id)sender;
@end

@implementation UIResponder (AmethystDoneButton)
- (void)amethystDoneButtonTapped:(id)sender {
    (void)sender;
    [self resignFirstResponder];
}
@end

@interface AmethystEmptyInputView : UIView
@end

@implementation AmethystEmptyInputView
- (CGSize)intrinsicContentSize { return CGSizeZero; }
- (CGSize)sizeThatFits:(CGSize)size { (void)size; return CGSizeZero; }
@end

#pragma mark - Prediction dictionary

static NSArray<NSString *> *AmethystPredictionWords(void) {
    static NSArray<NSString *> *words;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        words = @[
            // English
            @"hello", @"help", @"here", @"high", @"home", @"house", @"hour", @"how",
            @"have", @"has", @"happy", @"great", @"game", @"going", @"get", @"got",
            @"give", @"girl", @"friend", @"family", @"find", @"fine", @"first", @"for",
            @"from", @"feel", @"food", @"day", @"did", @"does", @"done", @"down",
            @"different", @"can", @"come", @"could", @"call", @"car", @"cat", @"cute",
            @"the", @"that", @"this", @"there", @"their", @"they", @"them", @"then",
            @"than", @"thank", @"thanks", @"think", @"thing", @"time", @"today",
            @"tomorrow", @"tonight", @"too", @"two", @"try", @"tell", @"take", @"talk",
            @"with", @"what", @"when", @"where", @"who", @"why", @"will", @"well",
            @"want", @"was", @"were", @"work", @"would", @"word", @"world", @"you",
            @"your", @"young", @"yes", @"yeah", @"year", @"new", @"now", @"not",
            @"know", @"nice", @"name", @"need", @"never", @"next", @"night", @"number",
            @"one", @"only", @"other", @"our", @"out", @"over", @"old", @"open",
            @"please", @"people", @"place", @"phone", @"play", @"put", @"problem",
            @"question", @"really", @"right", @"run", @"said", @"see", @"seem",
            @"should", @"since", @"some", @"something", @"still", @"sure", @"system",
            @"use", @"used", @"very", @"version", @"wait", @"way", @"week", @"welcome",
            @"without", @"write", @"wrong", @"zero", @"minecraft", @"launcher",
            @"mod", @"mods", @"world", @"server", @"skin", @"profile", @"settings",
            // Vietnamese (Telex composed forms as shown in the field)
            @"xin", @"chào", @"bạn", @"tôi", @"không", @"có", @"được", @"người",
            @"việt", @"nam", @"cảm", @"ơn", @"yêu", @"thích", @"làm", @"gì",
            @"đang", @"này", @"đó", @"một", @"hai", @"ba", @"bốn", @"năm",
            @"sáu", @"bảy", @"tám", @"chín", @"mười", @"hôm", @"mai", @"giờ",
            @"phút", @"nước", @"máy", @"tính", @"chơi", @"cài", @"đặt", @"tệp",
            @"thư", @"mục", @"phiên", @"bản", @"mới", @"cũ", @"tốt", @"xấu",
            @"nhanh", @"chậm", @"lớn", @"nhỏ", @"đẹp", @"vui", @"buồn", @"khỏe",
            @"chúc", @"mừng", @"tạm", @"biệt", @"phiên bản", @"cài đặt", @"cảm ơn",
            // Japanese (kana prefixes)
            @"にほんご", @"にほん", @"かんじ", @"ありがとう", @"こんにちは",
            @"こんばんは", @"おはよう", @"さようなら", @"すみません", @"おねがいします",
            @"おねがい", @"だいじょうぶ", @"たべもの", @"のみもの", @"げんき",
            @"たのしい", @"うれしい", @"かなしい", @"すごい", @"かわいい",
            @"おいしい", @"だいすき", @"ともだち", @"がっこう", @"せんせい",
            @"がくせい", @"にほんじん", @"とうきょう", @"おおさか", @"きょうと",
            @"でんしゃ", @"えき", @"みず", @"たべる", @"のむ", @"いく",
            @"くる", @"みる", @"きく", @"はなす", @"よむ", @"かく",
            @"まつ", @"わかる", @"できる", @"いい", @"わるい", @"おおきい",
            @"ちいさい", @"あたらしい", @"ふるい", @"はやい", @"おそい",
            @"あつい", @"さむい", @"あかるい", @"くらい",
        ];
    });
    return words;
}

#pragma mark - Edit action delegate

@class AmethystFloatingKeyboardView;

@protocol AmethystFloatingKeyboardViewDelegate <NSObject>
- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view insertText:(NSString *)text;
- (void)floatingKeyboardDeleteBackward:(AmethystFloatingKeyboardView *)view;
- (void)floatingKeyboardDidTapReturn:(AmethystFloatingKeyboardView *)view;
- (void)floatingKeyboardDidTapDone:(AmethystFloatingKeyboardView *)view;
- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view didAcceptSuggestion:(NSString *)suggestion;
- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view performEditAction:(AmethystFloatingEditAction)action;
@end

typedef NS_ENUM(NSInteger, AmethystKeyboardMode) {
    AmethystKeyboardModeABC = 0,
    AmethystKeyboardModeVietnamese,
    AmethystKeyboardModeHiragana,
    AmethystKeyboardModeKatakana,
    AmethystKeyboardModeSymbols,
    AmethystKeyboardModeEmoji,
};

typedef NS_ENUM(NSInteger, AmethystKeyRole) {
    AmethystKeyRoleCharacter = 0,
    AmethystKeyRoleShift,
    AmethystKeyRoleBackspace,
    AmethystKeyRoleSpace,
    AmethystKeyRoleReturn,
    AmethystKeyRoleToABC,
    AmethystKeyRoleToVietnamese,
    AmethystKeyRoleToJapanese,
    AmethystKeyRoleToSymbols,
    AmethystKeyRoleToEmoji,
    AmethystKeyRoleKanaToggle,
    AmethystKeyRoleEmoji,
    AmethystKeyRoleCategory,
};

#pragma mark - Key button

@interface AmethystKeyboardKeyButton : UIButton
@property (nonatomic) AmethystKeyRole keyRole;
@property (nonatomic) CGFloat weight;
@property (nonatomic) BOOL special;
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL emojiKey;
@property (nonatomic, copy) NSString *keyValue;
@property (nonatomic, strong) UIColor *normalBackgroundColor;
@property (nonatomic, strong) UIColor *highlightedBackgroundColor;
- (void)applyAppearance;
@end

@implementation AmethystKeyboardKeyButton

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.titleLabel.adjustsFontSizeToFitWidth = YES;
        self.titleLabel.minimumScaleFactor = 0.5;
        self.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        self.titleLabel.textAlignment = NSTextAlignmentCenter;
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 6;
    }
    return self;
}

- (void)applyAppearance {
    ThemeManager *theme = ThemeManager.shared;
    BOOL dark = [theme isDarkMode];
    UIColor *bg;
    UIColor *fg = theme.primaryTextColor;
    if (self.emojiKey) {
        bg = UIColor.clearColor;
    } else if (self.active || self.keyRole == AmethystKeyRoleReturn) {
        bg = theme.accentColor;
        fg = [theme contrastTextColorForBackground:bg];
    } else if (self.special) {
        bg = dark ? [UIColor colorWithWhite:1 alpha:0.10] : [UIColor colorWithWhite:0 alpha:0.11];
    } else {
        bg = dark ? [UIColor colorWithWhite:1 alpha:0.20] : [UIColor whiteColor];
    }
    self.normalBackgroundColor = bg;
    if (self.emojiKey) {
        self.highlightedBackgroundColor = [theme.accentColor colorWithAlphaComponent:0.18];
    } else if (self.active || self.keyRole == AmethystKeyRoleReturn) {
        self.highlightedBackgroundColor = [theme.accentColor colorWithAlphaComponent:0.7];
    } else {
        self.highlightedBackgroundColor = [theme.accentColor colorWithAlphaComponent:0.55];
    }
    self.backgroundColor = self.highlighted ? self.highlightedBackgroundColor : bg;
    [self setTitleColor:fg forState:UIControlStateNormal];
    self.tintColor = fg;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted ? (self.highlightedBackgroundColor ?: self.normalBackgroundColor)
                                       : self.normalBackgroundColor;
}

@end

#pragma mark - Resize handle

@interface AmethystResizeHandleView : UIView
@end

@implementation AmethystResizeHandleView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}
- (void)tintColorDidChange {
    [super tintColorDidChange];
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat w = rect.size.width;
    CGFloat h = rect.size.height;
    [path moveToPoint:CGPointMake(w * 0.36, h)];
    [path addLineToPoint:CGPointMake(w, h * 0.36)];
    [path moveToPoint:CGPointMake(w * 0.62, h)];
    [path addLineToPoint:CGPointMake(w, h * 0.62)];
    [path moveToPoint:CGPointMake(w * 0.86, h)];
    [path addLineToPoint:CGPointMake(w, h * 0.86)];
    path.lineWidth = 1.5;
    path.lineCapStyle = kCGLineCapRound;
    [self.tintColor setStroke];
    [path stroke];
}
@end

#pragma mark - Floating keyboard view

@interface AmethystFloatingKeyboardView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak, nullable) id<AmethystFloatingKeyboardViewDelegate> delegate;
- (void)setSuggestions:(NSArray<NSString *> *)suggestions;
- (void)updateAppearance;
- (void)resetCompositionState;
- (void)stopBackspaceRepeat;
- (void)applySavedOrInitialFrameInBounds:(CGRect)bounds;
- (void)clampToBounds:(CGRect)bounds persist:(BOOL)persist;
@end

@interface AmethystFloatingKeyboardView () {
    BOOL _shiftOn;
    BOOL _backspaceHeld;
    CGRect _dragStartFrame;
    CGRect _resizeStartFrame;
    CGRect _pinchStartFrame;
}
@property (nonatomic) AmethystKeyboardMode mode;
@property (nonatomic) AmethystKeyboardMode lastJapaneseMode;
@property (nonatomic) NSInteger emojiCategory;
@property (nonatomic, strong) RomajiConverter *romaji;
@property (nonatomic, strong) TelexComposer *telex;
@property (nonatomic, copy) NSArray<NSString *> *suggestions;

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIView *grabberView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *toolbarButtons;
@property (nonatomic, strong) UIButton *doneButton;
@property (nonatomic, strong) UIStackView *suggestionStack;
@property (nonatomic, strong) UILabel *compositionLabel;
@property (nonatomic, strong) UIView *emojiCategoryBar;
@property (nonatomic, strong) NSMutableArray<UIButton *> *categoryButtons;
@property (nonatomic, strong) UIScrollView *emojiScrollView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *emojiButtons;
@property (nonatomic, strong) UILabel *emojiEmptyLabel;
@property (nonatomic, strong) AmethystResizeHandleView *resizeHandle;

@property (nonatomic, strong) NSArray<NSArray<AmethystKeyboardKeyButton *> *> *topRows;
@property (nonatomic, strong) NSArray<NSValue *> *topRowPads;
@property (nonatomic, strong) NSArray<AmethystKeyboardKeyButton *> *bottomRow;
@property (nonatomic, strong) NSMutableArray<AmethystKeyboardKeyButton *> *allKeyButtons;

@property (nonatomic, strong) UIPanGestureRecognizer *headerPan;
@property (nonatomic, strong) UIPanGestureRecognizer *resizePan;
@property (nonatomic, strong) UIPinchGestureRecognizer *pinch;
@property (nonatomic, strong) NSTimer *backspaceDelayTimer;
@property (nonatomic, strong) NSTimer *backspaceRepeatTimer;
@end

@implementation AmethystFloatingKeyboardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 16.0;
        self.layer.borderWidth = 1.0;
        self.clipsToBounds = YES;
        self.backgroundColor = ThemeManager.shared.cardBackgroundColor;
        _mode = AmethystKeyboardModeABC;
        _lastJapaneseMode = AmethystKeyboardModeHiragana;
        _emojiCategory = 1;
        _romaji = [[RomajiConverter alloc] init];
        _telex = [[TelexComposer alloc] init];
        _telex.composeVietnamese = YES;
        __weak typeof(self) weakSelf = self;
        _telex.sendBackspaces = ^(int count) {
            AmethystFloatingKeyboardView *strongSelf = weakSelf;
            if (!strongSelf) return;
            for (int i = 0; i < count; i++) {
                [strongSelf.delegate floatingKeyboardDeleteBackward:strongSelf];
            }
        };
        _telex.sendChar = ^(unichar ch) {
            AmethystFloatingKeyboardView *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *str = [NSString stringWithCharacters:&ch length:1];
            [strongSelf.delegate floatingKeyboard:strongSelf insertText:str];
        };
        _suggestions = @[];
        _toolbarButtons = [NSMutableArray array];
        _categoryButtons = [NSMutableArray array];
        _emojiButtons = [NSMutableArray array];
        _allKeyButtons = [NSMutableArray array];
        _topRows = @[];
        _topRowPads = @[];
        _bottomRow = @[];
        [self setupSubviews];
        [self rebuildKeysForCurrentMode];
        [self updateAppearance];
    }
    return self;
}

- (void)setupSubviews {
    self.headerView = [[UIView alloc] init];
    self.headerView.backgroundColor = UIColor.clearColor;
    [self addSubview:self.headerView];

    self.grabberView = [[UIView alloc] init];
    self.grabberView.userInteractionEnabled = NO;
    [self.headerView addSubview:self.grabberView];

    self.headerPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleHeaderPan:)];
    self.headerPan.delegate = self;
    [self.headerView addGestureRecognizer:self.headerPan];

    NSArray<NSString *> *symbols = @[
        @"arrow.uturn.backward", @"arrow.uturn.forward", @"scissors",
        @"doc.on.doc", @"doc.on.clipboard", @"selection.pin.in.out",
    ];
    NSArray<NSNumber *> *actionTags = @[
        @(AmethystFloatingEditActionUndo), @(AmethystFloatingEditActionRedo),
        @(AmethystFloatingEditActionCut), @(AmethystFloatingEditActionCopy),
        @(AmethystFloatingEditActionPaste), @(AmethystFloatingEditActionSelectAll),
    ];
    NSArray<NSString *> *actionKeys = @[
        @"keyboard.action.undo", @"keyboard.action.redo", @"keyboard.action.cut",
        @"keyboard.action.copy", @"keyboard.action.paste", @"keyboard.action.select_all",
    ];
    for (NSUInteger i = 0; i < symbols.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImage *img = [UIImage systemImageNamed:symbols[i]
                                   withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightMedium]];
        [b setImage:img forState:UIControlStateNormal];
        b.tag = actionTags[i].integerValue;
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        b.accessibilityLabel = localize(actionKeys[i], nil);
        [b addTarget:self action:@selector(toolbarTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.headerView addSubview:b];
        [self.toolbarButtons addObject:b];
    }

    self.doneButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.doneButton setTitle:localize(@"keyboard.action.done", nil) forState:UIControlStateNormal];
    self.doneButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.doneButton.layer.cornerRadius = 7.0;
    [self.doneButton addTarget:self action:@selector(doneTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.doneButton];

    self.suggestionStack = [[UIStackView alloc] init];
    self.suggestionStack.axis = UILayoutConstraintAxisHorizontal;
    self.suggestionStack.distribution = UIStackViewDistributionFillEqually;
    self.suggestionStack.alignment = UIStackViewAlignmentFill;
    self.suggestionStack.spacing = 2.0;
    self.suggestionStack.hidden = YES;
    [self addSubview:self.suggestionStack];

    self.compositionLabel = [[UILabel alloc] init];
    self.compositionLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.compositionLabel.textAlignment = NSTextAlignmentCenter;
    self.compositionLabel.layer.cornerRadius = 6.0;
    self.compositionLabel.clipsToBounds = YES;
    self.compositionLabel.hidden = YES;
    [self addSubview:self.compositionLabel];

    self.emojiCategoryBar = [[UIView alloc] init];
    self.emojiCategoryBar.hidden = YES;
    [self addSubview:self.emojiCategoryBar];

    NSArray<NSString *> *categoryTitles = @[@"🕘", @"😀", @"🐻", @"🍔", @"⚽", @"🚗", @"💡", @"❤️"];
    for (NSUInteger i = 0; i < categoryTitles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setTitle:categoryTitles[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:18];
        b.tag = (NSInteger)i;
        b.layer.cornerRadius = 6.0;
        [b addTarget:self action:@selector(emojiCategoryTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.emojiCategoryBar addSubview:b];
        [self.categoryButtons addObject:b];
    }

    self.emojiScrollView = [[UIScrollView alloc] init];
    self.emojiScrollView.backgroundColor = UIColor.clearColor;
    self.emojiScrollView.showsVerticalScrollIndicator = YES;
    self.emojiScrollView.hidden = YES;
    [self addSubview:self.emojiScrollView];

    self.emojiEmptyLabel = [[UILabel alloc] init];
    self.emojiEmptyLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.emojiEmptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emojiEmptyLabel.text = localize(@"floating_keyboard.emoji.recents_empty", nil);
    self.emojiEmptyLabel.hidden = YES;
    [self.emojiScrollView addSubview:self.emojiEmptyLabel];

    self.resizeHandle = [[AmethystResizeHandleView alloc] init];
    self.resizeHandle.userInteractionEnabled = YES;
    self.resizeHandle.multipleTouchEnabled = NO;
    self.resizePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleResizePan:)];
    [self.resizeHandle addGestureRecognizer:self.resizePan];
    [self addSubview:self.resizeHandle];

    self.pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    self.pinch.delegate = self;
    [self addGestureRecognizer:self.pinch];
}

#pragma mark Appearance

- (void)updateAppearance {
    ThemeManager *theme = ThemeManager.shared;
    self.backgroundColor = theme.cardBackgroundColor;
    self.layer.borderColor = theme.separatorColor.CGColor;
    self.grabberView.backgroundColor = [theme.secondaryTextColor colorWithAlphaComponent:0.7];
    self.grabberView.layer.cornerRadius = 2.0;
    for (UIButton *b in self.toolbarButtons) {
        b.tintColor = theme.secondaryTextColor;
    }
    self.doneButton.backgroundColor = theme.accentColor;
    [self.doneButton setTitleColor:[theme contrastTextColorForBackground:theme.accentColor] forState:UIControlStateNormal];
    for (UIView *v in self.suggestionStack.arrangedSubviews) {
        if ([v isKindOfClass:UIButton.class]) {
            [(UIButton *)v setTitleColor:theme.primaryTextColor forState:UIControlStateNormal];
        }
    }
    self.compositionLabel.backgroundColor = [theme.secondaryTextColor colorWithAlphaComponent:0.12];
    for (UIButton *b in self.categoryButtons) {
        BOOL selected = (b.tag == self.emojiCategory);
        [b setTitleColor:selected ? theme.accentColor : theme.secondaryTextColor forState:UIControlStateNormal];
        b.backgroundColor = selected ? [theme.accentColor colorWithAlphaComponent:0.16] : UIColor.clearColor;
    }
    self.emojiEmptyLabel.textColor = theme.secondaryTextColor;
    for (AmethystKeyboardKeyButton *b in self.allKeyButtons) {
        [b applyAppearance];
    }
    self.resizeHandle.tintColor = theme.secondaryTextColor;
    [self.resizeHandle setNeedsDisplay];
    [self updateCompositionLabel];
}

- (void)updateCompositionLabel {
    BOOL isJP = (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana);
    self.compositionLabel.hidden = !isJP;
    if (!isJP) return;
    NSString *pending = self.romaji.pendingText;
    if (pending.length > 0) {
        self.compositionLabel.text = pending;
        self.compositionLabel.textColor = ThemeManager.shared.primaryTextColor;
    } else {
        self.compositionLabel.text = localize(@"floating_keyboard.composition.placeholder", nil);
        self.compositionLabel.textColor = ThemeManager.shared.secondaryTextColor;
    }
    [self setNeedsLayout];
}

- (void)updateSuggestionVisibility {
    self.suggestionStack.hidden = (self.mode == AmethystKeyboardModeEmoji) || self.suggestions.count == 0;
    [self setNeedsLayout];
}

- (void)setSuggestions:(NSArray<NSString *> *)suggestions {
    if (suggestions == nil) suggestions = @[];
    if ([_suggestions isEqualToArray:suggestions]) return;
    _suggestions = [suggestions copy];
    for (UIView *v in self.suggestionStack.arrangedSubviews) {
        [self.suggestionStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (NSUInteger i = 0; i < _suggestions.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setTitle:_suggestions[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        b.titleLabel.adjustsFontSizeToFitWidth = YES;
        b.titleLabel.minimumScaleFactor = 0.6;
        b.tag = (NSInteger)i;
        [b setTitleColor:ThemeManager.shared.primaryTextColor forState:UIControlStateNormal];
        [b addTarget:self action:@selector(suggestionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.suggestionStack addArrangedSubview:b];
    }
    [self updateSuggestionVisibility];
}

#pragma mark Key building

- (AmethystKeyboardKeyButton *)makeKeyWithTitle:(NSString *)title
                                           role:(AmethystKeyRole)role
                                         weight:(CGFloat)weight
                                        special:(BOOL)special
                                          value:(NSString *)value {
    AmethystKeyboardKeyButton *b = [[AmethystKeyboardKeyButton alloc] initWithFrame:CGRectZero];
    [b setTitle:title forState:UIControlStateNormal];
    b.keyRole = role;
    b.weight = weight;
    b.special = special;
    b.keyValue = value ?: title;
    if (role == AmethystKeyRoleBackspace) {
        [b addTarget:self action:@selector(backspaceTouchDown:) forControlEvents:UIControlEventTouchDown];
        [b addTarget:self action:@selector(backspaceTouchUpInside:) forControlEvents:UIControlEventTouchUpInside];
        [b addTarget:self action:@selector(backspaceTouchCancel:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    } else {
        [b addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
    }
    [b applyAppearance];
    [self.allKeyButtons addObject:b];
    return b;
}

- (NSArray<AmethystKeyboardKeyButton *> *)letterKeysForString:(NSString *)letters
                                             valueLowercase:(BOOL)lowerValue {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:letters.length];
    for (NSUInteger i = 0; i < letters.length; i++) {
        NSString *title = [letters substringWithRange:NSMakeRange(i, 1)];
        NSString *value = lowerValue ? title.lowercaseString : title;
        [arr addObject:[self makeKeyWithTitle:title role:AmethystKeyRoleCharacter weight:1.0 special:NO value:value]];
    }
    return arr;
}

- (NSArray<AmethystKeyboardKeyButton *> *)symbolKeysForArray:(NSArray<NSString *> *)symbols {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:symbols.count];
    for (NSString *s in symbols) {
        [arr addObject:[self makeKeyWithTitle:s role:AmethystKeyRoleCharacter weight:1.0 special:NO value:s]];
    }
    return arr;
}

- (AmethystKeyboardKeyButton *)backspaceKey {
    AmethystKeyboardKeyButton *b = [self makeKeyWithTitle:@"⌫" role:AmethystKeyRoleBackspace weight:1.5 special:YES value:@"⌫"];
    b.accessibilityLabel = @"Backspace";
    return b;
}

- (AmethystKeyboardKeyButton *)shiftKey {
    AmethystKeyboardKeyButton *b = [self makeKeyWithTitle:@"⇧" role:AmethystKeyRoleShift weight:1.5 special:YES value:@"⇧"];
    b.active = _shiftOn;
    b.accessibilityLabel = @"Shift";
    [b applyAppearance];
    return b;
}

- (AmethystKeyboardKeyButton *)spaceKey {
    NSString *title = localize(@"floating_keyboard.key.space", nil);
    AmethystKeyboardKeyButton *b = [self makeKeyWithTitle:title role:AmethystKeyRoleSpace weight:3.2 special:NO value:@" "];
    b.accessibilityLabel = title;
    return b;
}

- (AmethystKeyboardKeyButton *)returnKey {
    AmethystKeyboardKeyButton *b = [self makeKeyWithTitle:@"⏎" role:AmethystKeyRoleReturn weight:1.5 special:NO value:@"\n"];
    b.accessibilityLabel = localize(@"floating_keyboard.key.return", nil);
    return b;
}

- (AmethystKeyboardKeyButton *)emojiKey {
    return [self makeKeyWithTitle:@"😀" role:AmethystKeyRoleToEmoji weight:0.9 special:YES value:@"😀"];
}

- (AmethystKeyboardKeyButton *)modeKey:(NSString *)title role:(AmethystKeyRole)role weight:(CGFloat)weight {
    return [self makeKeyWithTitle:title role:role weight:weight special:YES value:title];
}

- (void)rebuildKeysForCurrentMode {
    [self stopBackspaceRepeat];
    for (AmethystKeyboardKeyButton *b in self.allKeyButtons) {
        [b removeFromSuperview];
    }
    [self.allKeyButtons removeAllObjects];
    self.topRows = @[];
    self.topRowPads = @[];
    self.bottomRow = @[];

    if (self.mode == AmethystKeyboardModeEmoji) {
        self.emojiCategoryBar.hidden = NO;
        self.emojiScrollView.hidden = NO;
        [self rebuildEmojiGrid];
        [self layoutCategoryButtons];
    } else {
        self.emojiCategoryBar.hidden = YES;
        self.emojiScrollView.hidden = YES;
        for (UIButton *b in self.emojiButtons) [b removeFromSuperview];
        [self.emojiButtons removeAllObjects];
        self.emojiEmptyLabel.hidden = YES;

        BOOL isJP = (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana);
        NSString *letterRow1 = _shiftOn ? @"QWERTYUIOP" : @"qwertyuiop";
        NSString *letterRow2 = _shiftOn ? @"ASDFGHJKL" : @"asdfghjkl";
        NSString *letterRow3 = _shiftOn ? @"ZXCVBNM" : @"zxcvbnm";

        if (self.mode == AmethystKeyboardModeABC || self.mode == AmethystKeyboardModeVietnamese) {
            NSArray *r1 = [self letterKeysForString:letterRow1 valueLowercase:NO];
            NSArray *r2 = [self letterKeysForString:letterRow2 valueLowercase:NO];
            NSMutableArray *r3 = [NSMutableArray array];
            [r3 addObject:[self shiftKey]];
            [r3 addObjectsFromArray:[self letterKeysForString:letterRow3 valueLowercase:NO]];
            [r3 addObject:[self backspaceKey]];
            self.topRows = @[r1, r2, r3];
            self.topRowPads = @[[NSValue valueWithCGPoint:CGPointZero],
                                [NSValue valueWithCGPoint:CGPointMake(0.5, 0.5)],
                                [NSValue valueWithCGPoint:CGPointZero]];

            NSMutableArray *bottom = [NSMutableArray array];
            [bottom addObject:[self modeKey:@"123" role:AmethystKeyRoleToSymbols weight:1.1]];
            if (self.mode == AmethystKeyboardModeABC) {
                [bottom addObject:[self modeKey:@"VI" role:AmethystKeyRoleToVietnamese weight:0.95]];
            } else {
                [bottom addObject:[self modeKey:@"ABC" role:AmethystKeyRoleToABC weight:1.0]];
            }
            [bottom addObject:[self modeKey:@"あ" role:AmethystKeyRoleToJapanese weight:0.95]];
            [bottom addObject:[self emojiKey]];
            [bottom addObject:[self spaceKey]];
            [bottom addObject:[self returnKey]];
            self.bottomRow = bottom;
        } else if (isJP) {
            NSArray *r1 = [self letterKeysForString:@"qwertyuiop" valueLowercase:YES];
            NSArray *r2 = [self letterKeysForString:@"asdfghjkl" valueLowercase:YES];
            NSMutableArray *r3 = [NSMutableArray array];
            NSString *kanaTitle = (self.mode == AmethystKeyboardModeHiragana) ? @"カナ" : @"かな";
            [r3 addObject:[self modeKey:kanaTitle role:AmethystKeyRoleKanaToggle weight:1.5]];
            [r3 addObjectsFromArray:[self letterKeysForString:@"zxcvbnm" valueLowercase:YES]];
            [r3 addObject:[self backspaceKey]];
            self.topRows = @[r1, r2, r3];
            self.topRowPads = @[[NSValue valueWithCGPoint:CGPointZero],
                                [NSValue valueWithCGPoint:CGPointMake(0.5, 0.5)],
                                [NSValue valueWithCGPoint:CGPointZero]];

            self.bottomRow = @[
                [self modeKey:@"ABC" role:AmethystKeyRoleToABC weight:1.0],
                [self modeKey:@"VI" role:AmethystKeyRoleToVietnamese weight:0.95],
                [self modeKey:@"123" role:AmethystKeyRoleToSymbols weight:1.0],
                [self emojiKey],
                [self spaceKey],
                [self returnKey],
            ];
        } else { // symbols
            NSArray *r1 = [self symbolKeysForArray:@[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0"]];
            NSArray *r2 = [self symbolKeysForArray:@[@"-", @"/", @":", @";", @"(", @")", @"¥", @"&", @"@", @"\""]];
            NSMutableArray *r3 = [NSMutableArray arrayWithArray:[self symbolKeysForArray:@[@"。", @"、", @"！", @"？", @"・", @"「", @"」", @"〜"]]];
            AmethystKeyboardKeyButton *bs = [self backspaceKey];
            bs.weight = 1.5;
            [r3 addObject:bs];
            self.topRows = @[r1, r2, r3];
            self.topRowPads = @[[NSValue valueWithCGPoint:CGPointZero],
                                [NSValue valueWithCGPoint:CGPointZero],
                                [NSValue valueWithCGPoint:CGPointMake(0.25, 0.25)]];

            self.bottomRow = @[
                [self modeKey:@"ABC" role:AmethystKeyRoleToABC weight:1.0],
                [self modeKey:@"VI" role:AmethystKeyRoleToVietnamese weight:0.95],
                [self modeKey:@"あ" role:AmethystKeyRoleToJapanese weight:0.95],
                [self emojiKey],
                [self spaceKey],
                [self returnKey],
            ];
        }
    }

    if (self.mode == AmethystKeyboardModeEmoji) {
        NSMutableArray *bottom = [NSMutableArray array];
        [bottom addObject:[self modeKey:@"ABC" role:AmethystKeyRoleToABC weight:1.0]];
        [bottom addObject:[self modeKey:@"あ" role:AmethystKeyRoleToJapanese weight:0.95]];
        [bottom addObject:[self modeKey:@"123" role:AmethystKeyRoleToSymbols weight:1.0]];
        [bottom addObject:[self backspaceKey]];
        [bottom addObject:[self spaceKey]];
        [bottom addObject:[self returnKey]];
        self.bottomRow = bottom;
    }

    for (NSArray<AmethystKeyboardKeyButton *> *row in self.topRows) {
        for (AmethystKeyboardKeyButton *b in row) [self addSubview:b];
    }
    for (AmethystKeyboardKeyButton *b in self.bottomRow) [self addSubview:b];

    [self updateCompositionLabel];
    [self updateSuggestionVisibility];
    [self updateAppearance];
    [self setNeedsLayout];
}

- (void)updateEmojiCategorySelection {
    for (UIButton *b in self.categoryButtons) {
        BOOL selected = (b.tag == self.emojiCategory);
        [b setTitleColor:selected ? ThemeManager.shared.accentColor : ThemeManager.shared.secondaryTextColor
                forState:UIControlStateNormal];
        b.backgroundColor = selected ? [ThemeManager.shared.accentColor colorWithAlphaComponent:0.16] : UIColor.clearColor;
    }
}

- (NSArray<NSString *> *)emojiListForCurrentCategory {
    if (self.emojiCategory == 0) {
        NSArray<NSString *> *recent = [[NSUserDefaults standardUserDefaults] arrayForKey:kRecentEmojisKey];
        return [recent isKindOfClass:NSArray.class] ? recent : @[];
    }
    static NSArray<NSArray<NSString *> *> *categories;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        categories = @[
            @[],
            @[@"😀", @"😃", @"😄", @"😁", @"😆", @"😅", @"😂", @"🤣", @"😊", @"😇",
              @"🙂", @"🙃", @"😉", @"😌", @"😍", @"🥰", @"😘", @"😗", @"😙", @"😚",
              @"😋", @"😛", @"😝", @"😜", @"🤪", @"🤨", @"🧐", @"🤓", @"😎", @"🥳",
              @"😏", @"😒", @"😞", @"😔", @"😟", @"😕", @"🙁", @"☹️", @"😣", @"😖",
              @"😫", @"😩", @"🥺", @"😢", @"😭", @"😤", @"😠", @"😡", @"🤬", @"🤯",
              @"😳", @"🥵", @"🥶", @"😱", @"😨", @"😰", @"😥", @"😓", @"🤗", @"🤔",
              @"🤭", @"🤫", @"🤥", @"😶", @"😐", @"😑", @"😬", @"🙄", @"😯", @"😦",
              @"😧", @"😮", @"😲", @"🥱", @"😴", @"🤤", @"😪", @"😵", @"🤐", @"🥴",
              @"🤢", @"🤮", @"🤧", @"😷", @"🤒", @"🤕", @"🤑", @"🤠", @"😈", @"👿",
              @"👻", @"💀", @"☠️", @"👽", @"🤖", @"💩", @"🎃", @"😺", @"😸", @"😹",
              @"😻", @"😼", @"😽", @"🙀", @"😿", @"😾"],
            @[@"🐶", @"🐱", @"🐭", @"🐹", @"🐰", @"🦊", @"🐻", @"🐼", @"🐨", @"🐯",
              @"🦁", @"🐮", @"🐷", @"🐽", @"🐸", @"🐵", @"🙈", @"🙉", @"🙊", @"🐒",
              @"🐔", @"🐧", @"🐦", @"🐤", @"🐣", @"🐥", @"🦆", @"🦅", @"🦉", @"🦇",
              @"🐺", @"🐗", @"🐴", @"🦄", @"🐝", @"🐛", @"🦋", @"🐌", @"🐞", @"🐜",
              @"🦟", @"🦗", @"🕷", @"🕸", @"🐢", @"🐍", @"🦎", @"🦂", @"🦀", @"🦞",
              @"🦐", @"🦑", @"🐙", @"🐡", @"🐠", @"🐟", @"🐬", @"🐳", @"🐋", @"🦈",
              @"🐊", @"🐅", @"🐆", @"🦓", @"🦍", @"🦧", @"🐘", @"🦛", @"🦏", @"🐪",
              @"🐫", @"🦒", @"🦘", @"🐃", @"🐂", @"🐄", @"🐎", @"🐖", @"🐏", @"🐑",
              @"🦙", @"🐐", @"🦌", @"🐕", @"🐩", @"🦮", @"🐈", @"🐓", @"🦃", @"🦚",
              @"🦜", @"🦢", @"🦩", @"🕊", @"🐇", @"🦝", @"🦨", @"🦡", @"🦦", @"🦥",
              @"🐁", @"🐀", @"🐿", @"🦔"],
            @[@"🍏", @"🍎", @"🍐", @"🍊", @"🍋", @"🍌", @"🍉", @"🍇", @"🍓", @"🫐",
              @"🍈", @"🍒", @"🍑", @"🥭", @"🍍", @"🥥", @"🥝", @"🍅", @"🍆", @"🥑",
              @"🥦", @"🥬", @"🥒", @"🌶", @"🌽", @"🥕", @"🧄", @"🧅", @"🥔", @"🍠",
              @"🥐", @"🥯", @"🍞", @"🥖", @"🥨", @"🧀", @"🥚", @"🍳", @"🧈", @"🥞",
              @"🧇", @"🥓", @"🥩", @"🍗", @"🍖", @"🌭", @"🍔", @"🍟", @"🍕", @"🥪",
              @"🥙", @"🧆", @"🌮", @"🌯", @"🥗", @"🥘", @"🥫", @"🍝", @"🍜", @"🍲",
              @"🍛", @"🍣", @"🍱", @"🥟", @"🍤", @"🍙", @"🍚", @"🍘", @"🍥", @"🥠",
              @"🥮", @"🍢", @"🍡", @"🍧", @"🍨", @"🍦", @"🥧", @"🧁", @"🍰", @"🎂",
              @"🍮", @"🍭", @"🍬", @"🍫", @"🍿", @"🍩", @"🍪", @"🌰", @"🥜", @"🍯",
              @"🥛", @"🍼", @"☕", @"🍵", @"🧃", @"🥤", @"🍶", @"🍺", @"🍻", @"🥂",
              @"🍷", @"🥃", @"🍸", @"🍹", @"🧉", @"🍾"],
            @[@"⚽", @"🏀", @"🏈", @"⚾", @"🥎", @"🎾", @"🏐", @"🏉", @"🥏", @"🎱",
              @"🪀", @"🏓", @"🏸", @"🏒", @"🏑", @"🥍", @"🏏", @"🥅", @"⛳", @"🪁",
              @"🏹", @"🎣", @"🤿", @"🥊", @"🥋", @"🎽", @"🛹", @"🛷", @"⛸", @"🥌",
              @"🎿", @"⛷", @"🏂", @"🪂", @"🏋️", @"🤸", @"🤺", @"🤾", @"🏌️", @"🏇",
              @"🧘", @"🏄", @"🏊", @"🤽", @"🚣", @"🧗", @"🚵", @"🚴", @"🏆", @"🥇",
              @"🥈", @"🥉", @"🏅", @"🎖", @"🏵", @"🎗", @"🎫", @"🎟", @"🎪", @"🤹",
              @"🎭", @"🩰", @"🎨", @"🎬", @"🎤", @"🎧", @"🎼", @"🎹", @"🥁", @"🎷",
              @"🎺", @"🎸", @"🪕", @"🎻", @"🎲", @"♟", @"🎯", @"🎳", @"🎮", @"🎰",
              @"🧩"],
            @[@"🚗", @"🚕", @"🚙", @"🚌", @"🚎", @"🏎", @"🚓", @"🚑", @"🚒", @"🚐",
              @"🛻", @"🚚", @"🚛", @"🚜", @"🦯", @"🦽", @"🦼", @"🛴", @"🚲", @"🛵",
              @"🏍", @"🛺", @"🚨", @"🚔", @"🚍", @"🚘", @"🚖", @"🚡", @"🚠", @"🚟",
              @"🚃", @"🚋", @"🚞", @"🚝", @"🚄", @"🚅", @"🚈", @"🚂", @"🚆", @"🚇",
              @"🚊", @"🚉", @"✈️", @"🛫", @"🛬", @"🛩", @"💺", @"🛰", @"🚀", @"🛸",
              @"🚁", @"🛶", @"⛵", @"🚤", @"🛥", @"🛳", @"⛴", @"🚢", @"⚓", @"⛽",
              @"🚧", @"🚦", @"🚥", @"🚏", @"🗺", @"🗿", @"🗽", @"🗼", @"🏰", @"🏯",
              @"🏟", @"🎡", @"🎢", @"🎠", @"⛲", @"⛱", @"🏖", @"🏝", @"🏜", @"🌋",
              @"⛰", @"🏔", @"🗻", @"🏕", @"⛺", @"🛖", @"🏠", @"🏡", @"🏘", @"🏚",
              @"🏗", @"🏭", @"🏢", @"🏬", @"🏣", @"🏤", @"🏥", @"🏦", @"🏨", @"🏪",
              @"🏫", @"🏩", @"💒", @"🏛", @"⛪", @"🕌", @"🕍", @"🛕", @"🕋", @"⛩",
              @"🛤", @"🛣", @"🗾", @"🎑", @"🏞", @"🌅", @"🌄", @"🌠", @"🎇", @"🎆",
              @"🌇", @"🌆", @"🏙", @"🌃", @"🌌", @"🌉", @"🌁"],
            @[@"💻", @"🖥", @"🖨", @"⌨", @"🖱", @"🖲", @"🕹", @"🗜", @"💽", @"💾",
              @"💿", @"📀", @"📼", @"📷", @"📸", @"📹", @"🎥", @"📽", @"🎞", @"📞",
              @"☎", @"📟", @"📠", @"📺", @"📻", @"🎙", @"🎚", @"🎛", @"🧭", @"⏱",
              @"⏲", @"⏰", @"🕰", @"⌛", @"⏳", @"📡", @"🔋", @"🔌", @"💡", @"🔦",
              @"🕯", @"🪔", @"🧯", @"🛢", @"💸", @"💵", @"💴", @"💶", @"💷", @"💰",
              @"💳", @"💎", @"⚖", @"🧰", @"🔧", @"🔨", @"⚒", @"🛠", @"⛏", @"🔩",
              @"⚙", @"🧱", @"⛓", @"🧲", @"🔫", @"💣", @"🧨", @"🪓", @"🔪", @"🗡",
              @"⚔", @"🛡", @"🚬", @"⚰", @"🪦", @"⚱", @"🏺", @"🔮", @"📿", @"🧿",
              @"💈", @"⚗", @"🔭", @"🔬", @"🕳", @"🩹", @"🩺", @"💊", @"💉", @"🩸",
              @"🧬", @"🦠", @"🧫", @"🧪", @"🌡", @"🧹", @"🧺", @"🧻", @"🚽", @"🚰",
              @"🚿", @"🛁", @"🛀", @"🧼", @"🪥", @"🪒", @"🧽", @"🪣", @"🧴", @"🛎",
              @"🔑", @"🗝", @"🚪", @"🪑", @"🛋", @"🛏", @"🛌", @"🧸", @"🪆", @"🖼",
              @"🪞", @"🪟", @"🛍", @"🛒", @"🎁", @"🎈", @"🎏", @"🎀", @"🪄", @"🪅",
              @"🎊", @"🎉", @"🎎", @"🏮", @"🎐", @"🧧", @"✉", @"📩", @"📨", @"📧",
              @"💌", @"📥", @"📤", @"📦", @"🏷", @"🪧", @"📪", @"📫", @"📬", @"📭",
              @"📮", @"📯", @"📜", @"📃", @"📄", @"📑", @"🧾", @"📊", @"📈", @"📉",
              @"🗒", @"🗓", @"📆", @"📅", @"🗑", @"📇", @"🗃", @"🗳", @"🗄", @"📋",
              @"📁", @"📂", @"🗂", @"🗞", @"📰", @"📓", @"📔", @"📒", @"📕", @"📗",
              @"📘", @"📙", @"📚", @"📖", @"🔖", @"🧷", @"🔗", @"📎", @"🖇", @"📐",
              @"📏", @"🧮", @"📌", @"📍", @"✂", @"🖊", @"🖋", @"✒", @"🖌", @"🖍",
              @"📝", @"✏", @"🔍", @"🔎", @"🔏", @"🔐", @"🔒", @"🔓"],
            @[@"❤️", @"🧡", @"💛", @"💚", @"💙", @"💜", @"🖤", @"🤍", @"🤎", @"💔",
              @"❣", @"💕", @"💞", @"💓", @"💗", @"💖", @"💘", @"💝", @"💟", @"☮",
              @"✝", @"☪", @"🕉", @"☸", @"✡", @"🔯", @"🕎", @"☯", @"☦", @"🛐",
              @"⛎", @"♈", @"♉", @"♊", @"♋", @"♌", @"♍", @"♎", @"♏", @"♐",
              @"♑", @"♒", @"♓", @"🆔", @"⚛", @"🉑", @"☢", @"☣", @"📴", @"📳",
              @"🈶", @"🈚", @"🈸", @"🈺", @"🈷", @"✴", @"🆚", @"💮", @"🉐", @"㊙",
              @"㊗", @"🈴", @"🈵", @"🈹", @"🈲", @"🅰", @"🅱", @"🆎", @"🅾", @"🆑",
              @"🆘", @"❌", @"⭕", @"🛑", @"⛔", @"📛", @"🚫", @"💯", @"💢", @"♨",
              @"🚷", @"🚯", @"🚳", @"🚱", @"🔞", @"📵", @"🚭", @"❗", @"❕", @"❓",
              @"❔", @"‼", @"⁉", @"💥", @"💫", @"💦", @"💨"],
        ];
    });
    return categories[self.emojiCategory];
}

- (void)rebuildEmojiGrid {
    for (UIButton *b in self.emojiButtons) [b removeFromSuperview];
    [self.emojiButtons removeAllObjects];
    NSArray<NSString *> *list = [self emojiListForCurrentCategory];
    self.emojiEmptyLabel.hidden = (list.count > 0);
    for (NSString *emoji in list) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setTitle:emoji forState:UIControlStateNormal];
        [b addTarget:self action:@selector(emojiTapped:) forControlEvents:UIControlEventTouchUpInside];
        b.titleLabel.textAlignment = NSTextAlignmentCenter;
        [self.emojiScrollView addSubview:b];
        [self.emojiButtons addObject:b];
    }
    [self updateEmojiCategorySelection];
    [self setNeedsLayout];
}

#pragma mark Key actions

- (void)playKeyHaptic {
    if (!getPrefBool(@"control.disable_haptics")) {
        [HapticManager.shared play:HapticTypeLight];
    }
}

- (void)keyTapped:(AmethystKeyboardKeyButton *)sender {
    [self playKeyHaptic];
    [self handleKey:sender];
}

- (void)handleKey:(AmethystKeyboardKeyButton *)key {
    switch (key.keyRole) {
        case AmethystKeyRoleCharacter: {
            if (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana) {
                NSString *out = [self.romaji inputKey:key.keyValue.lowercaseString];
                [self updateCompositionLabel];
                if (out.length > 0) {
                    [self.delegate floatingKeyboard:self insertText:out];
                }
            } else if (self.mode == AmethystKeyboardModeVietnamese) {
                [self.telex insertCharacters:key.keyValue];
                if (_shiftOn) {
                    _shiftOn = NO;
                    [self rebuildKeysForCurrentMode];
                }
            } else {
                [self.delegate floatingKeyboard:self insertText:key.keyValue];
                if (self.mode == AmethystKeyboardModeABC && _shiftOn) {
                    _shiftOn = NO;
                    [self rebuildKeysForCurrentMode];
                }
            }
            break;
        }
        case AmethystKeyRoleShift:
            _shiftOn = !_shiftOn;
            [self rebuildKeysForCurrentMode];
            break;
        case AmethystKeyRoleBackspace:
            [self performBackspaceAction];
            break;
        case AmethystKeyRoleSpace: {
            if (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana) {
                NSString *flushed = [self.romaji flushPending];
                [self updateCompositionLabel];
                NSString *text = [flushed stringByAppendingString:@" "];
                [self.delegate floatingKeyboard:self insertText:text];
            } else if (self.mode == AmethystKeyboardModeVietnamese) {
                [self.telex insertCharacters:@" "];
            } else {
                [self.delegate floatingKeyboard:self insertText:@" "];
            }
            break;
        }
        case AmethystKeyRoleReturn: {
            if (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana) {
                NSString *flushed = [self.romaji flushPending];
                [self updateCompositionLabel];
                if (flushed.length > 0) {
                    [self.delegate floatingKeyboard:self insertText:flushed];
                }
            }
            [self.telex reset];
            [self.delegate floatingKeyboardDidTapReturn:self];
            break;
        }
        case AmethystKeyRoleToABC:
            [self setMode:AmethystKeyboardModeABC];
            break;
        case AmethystKeyRoleToVietnamese:
            [self setMode:AmethystKeyboardModeVietnamese];
            break;
        case AmethystKeyRoleToJapanese:
            [self setMode:self.lastJapaneseMode];
            break;
        case AmethystKeyRoleToSymbols:
            [self setMode:AmethystKeyboardModeSymbols];
            break;
        case AmethystKeyRoleToEmoji:
            [self setMode:AmethystKeyboardModeEmoji];
            break;
        case AmethystKeyRoleKanaToggle:
            [self setMode:(self.mode == AmethystKeyboardModeHiragana)
                 ? AmethystKeyboardModeKatakana : AmethystKeyboardModeHiragana];
            break;
        default:
            break;
    }
}

- (void)performBackspaceAction {
    if (self.mode == AmethystKeyboardModeHiragana || self.mode == AmethystKeyboardModeKatakana) {
        if ([self.romaji deleteBackward]) {
            [self updateCompositionLabel];
            return;
        }
    } else if (self.mode == AmethystKeyboardModeVietnamese) {
        [self.telex deleteBackward];
        return;
    }
    [self.delegate floatingKeyboardDeleteBackward:self];
}

- (void)backspaceTouchDown:(UIButton *)sender {
    (void)sender;
    [self playKeyHaptic];
    [self stopBackspaceRepeat];
    __weak typeof(self) weakSelf = self;
    self.backspaceDelayTimer = [NSTimer scheduledTimerWithTimeInterval:0.42 repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        AmethystFloatingKeyboardView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_backspaceHeld = YES;
        [strongSelf performBackspaceAction];
        strongSelf.backspaceRepeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.075 repeats:YES block:^(NSTimer *repeatTimer) {
            (void)repeatTimer;
            AmethystFloatingKeyboardView *innerSelf = weakSelf;
            if (!innerSelf) return;
            [innerSelf performBackspaceAction];
        }];
    }];
}

- (void)backspaceTouchUpInside:(UIButton *)sender {
    (void)sender;
    BOOL held = _backspaceHeld;
    [self stopBackspaceRepeat];
    if (!held) {
        [self performBackspaceAction];
    }
}

- (void)backspaceTouchCancel:(UIButton *)sender {
    (void)sender;
    [self stopBackspaceRepeat];
}

- (void)stopBackspaceRepeat {
    [self.backspaceDelayTimer invalidate];
    self.backspaceDelayTimer = nil;
    [self.backspaceRepeatTimer invalidate];
    self.backspaceRepeatTimer = nil;
    _backspaceHeld = NO;
}

- (void)setMode:(AmethystKeyboardMode)mode {
    if (mode == _mode) return;
    BOOL wasJP = (_mode == AmethystKeyboardModeHiragana || _mode == AmethystKeyboardModeKatakana);
    BOOL isJP = (mode == AmethystKeyboardModeHiragana || mode == AmethystKeyboardModeKatakana);
    if (wasJP && !isJP) {
        NSString *flushed = [self.romaji flushPending];
        if (flushed.length > 0) {
            [self.delegate floatingKeyboard:self insertText:flushed];
        }
    }
    if (!(wasJP && isJP)) {
        [self.romaji reset];
        [self.telex reset];
    }
    _mode = mode;
    if (isJP) {
        self.lastJapaneseMode = mode;
        self.romaji.katakana = (mode == AmethystKeyboardModeKatakana);
    }
    _shiftOn = NO;
    [self updateCompositionLabel];
    [self rebuildKeysForCurrentMode];
}

- (void)resetCompositionState {
    [self.romaji reset];
    [self.telex reset];
    [self updateCompositionLabel];
}

- (void)toolbarTapped:(UIButton *)sender {
    [self playKeyHaptic];
    [self.delegate floatingKeyboard:self performEditAction:(AmethystFloatingEditAction)sender.tag];
}

- (void)doneTapped:(UIButton *)sender {
    (void)sender;
    if (!getPrefBool(@"control.disable_haptics")) {
        [HapticManager.shared play:HapticTypeMedium];
    }
    [self.delegate floatingKeyboardDidTapDone:self];
}

- (void)suggestionTapped:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.suggestions.count) return;
    [self playKeyHaptic];
    [self.delegate floatingKeyboard:self didAcceptSuggestion:self.suggestions[sender.tag]];
}

- (void)emojiCategoryTapped:(UIButton *)sender {
    self.emojiCategory = sender.tag;
    [self playKeyHaptic];
    [self rebuildEmojiGrid];
    [self setNeedsLayout];
}

- (void)emojiTapped:(UIButton *)sender {
    NSString *emoji = [sender titleForState:UIControlStateNormal];
    if (emoji.length == 0) return;
    [self playKeyHaptic];
    [self resetCompositionState];
    NSArray<NSString *> *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kRecentEmojisKey] ?: @[];
    NSMutableArray<NSString *> *recent = [NSMutableArray arrayWithArray:stored];
    [recent removeObject:emoji];
    [recent insertObject:emoji atIndex:0];
    if (recent.count > 24) {
        [recent removeObjectsInRange:NSMakeRange(24, recent.count - 24)];
    }
    [[NSUserDefaults standardUserDefaults] setObject:[recent copy] forKey:kRecentEmojisKey];
    [self.delegate floatingKeyboard:self insertText:emoji];
}

#pragma mark Layout

- (void)layoutCategoryButtons {
    CGRect bounds = self.emojiCategoryBar.bounds;
    NSUInteger count = self.categoryButtons.count;
    if (count == 0 || bounds.size.width <= 0) return;
    CGFloat gap = 2.0;
    CGFloat w = (bounds.size.width - gap * (count - 1)) / count;
    for (NSUInteger i = 0; i < count; i++) {
        UIButton *b = self.categoryButtons[i];
        b.titleLabel.font = [UIFont systemFontOfSize:17];
        b.frame = CGRectMake(i * (w + gap), 0, w, bounds.size.height);
    }
}

- (void)layoutRows:(NSArray<NSArray<AmethystKeyboardKeyButton *> *> *)rows
              pads:(NSArray<NSValue *> *)pads
            inRect:(CGRect)rect
          fontSize:(CGFloat)fontSize {
    if (rows.count == 0 || rect.size.height <= 0) return;
    CGFloat gap = MAX(3.0, MIN(6.0, rect.size.width / 85.0));
    CGFloat sidePad = MAX(4.0, MIN(8.0, rect.size.width / 55.0));
    CGFloat rowGap = gap;
    CGFloat rowH = (rect.size.height - rowGap * (rows.count - 1)) / rows.count;
    CGFloat corner = MAX(4.0, MIN(9.0, rowH * 0.2));
    for (NSUInteger r = 0; r < rows.count; r++) {
        NSArray<AmethystKeyboardKeyButton *> *keys = rows[r];
        if (keys.count == 0) continue;
        CGFloat leftPad = 0;
        CGFloat rightPad = 0;
        if (r < pads.count) {
            CGPoint p = pads[r].CGPointValue;
            leftPad = p.x;
            rightPad = p.y;
        }
        CGFloat totalUnits = leftPad + rightPad;
        for (AmethystKeyboardKeyButton *k in keys) totalUnits += k.weight;
        if (totalUnits <= 0) continue;
        CGFloat contentW = rect.size.width - sidePad * 2;
        CGFloat unitW = contentW / totalUnits;
        CGFloat x = rect.origin.x + sidePad + leftPad * unitW;
        CGFloat y = rect.origin.y + r * (rowH + rowGap);
        for (AmethystKeyboardKeyButton *k in keys) {
            CGFloat kw = k.weight * unitW;
            k.layer.cornerRadius = corner;
            k.frame = CGRectMake(round(x + gap * 0.3), round(y), round(kw - gap * 0.6), round(rowH));
            CGFloat size = fontSize;
            UIFontWeight weight = UIFontWeightRegular;
            if (k.keyRole == AmethystKeyRoleShift || k.keyRole == AmethystKeyRoleBackspace) {
                size = fontSize * 1.08;
            } else if (k.keyRole == AmethystKeyRoleSpace) {
                size = fontSize * 0.85;
                weight = UIFontWeightMedium;
            } else if (k.keyRole == AmethystKeyRoleReturn) {
                size = fontSize * 1.0;
            } else if (k.keyRole == AmethystKeyRoleToEmoji) {
                size = fontSize * 1.05;
            } else if (k.special) {
                size = fontSize * 0.88;
                weight = UIFontWeightMedium;
            }
            k.titleLabel.font = [UIFont systemFontOfSize:size weight:weight];
            x += kw;
        }
    }
}

- (void)layoutEmojiGrid {
    CGRect bounds = self.emojiScrollView.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    CGFloat padding = 4.0;
    NSInteger columns = MAX(6, MIN(10, (NSInteger)(bounds.size.width / 42.0)));
    CGFloat cell = (bounds.size.width - padding * 2) / columns;
    CGFloat emojiSize = MAX(18.0, cell * 0.62);
    NSUInteger count = self.emojiButtons.count;
    NSUInteger rows = (count + columns - 1) / columns;
    self.emojiScrollView.contentSize = CGSizeMake(bounds.size.width, padding * 2 + rows * cell);
    for (NSUInteger i = 0; i < count; i++) {
        UIButton *b = self.emojiButtons[i];
        NSUInteger row = i / columns;
        NSUInteger col = i % columns;
        b.frame = CGRectMake(padding + col * cell, padding + row * cell, cell, cell);
        b.titleLabel.font = [UIFont systemFontOfSize:emojiSize];
    }
    self.emojiEmptyLabel.frame = CGRectMake(padding, padding + 18, bounds.size.width - padding * 2, 30);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat w = bounds.size.width;
    CGFloat h = bounds.size.height;
    if (w <= 0 || h <= 0) return;

    CGFloat headerH = MAX(32.0, MIN(40.0, h * 0.13));
    self.headerView.frame = CGRectMake(0, 0, w, headerH);

    CGFloat grabberW = 36.0;
    CGFloat grabberH = 4.0;
    self.grabberView.frame = CGRectMake(round((w - grabberW) / 2.0), 4.0, grabberW, grabberH);

    CGFloat doneW = MIN(64.0, MAX(48.0, w * 0.17));
    CGFloat doneH = MIN(24.0, MAX(20.0, headerH - 16.0));
    CGFloat doneX = w - 8.0 - doneW;
    CGFloat contentTop = 8.0;
    CGFloat contentH = MAX(doneH, headerH - contentTop - 2.0);
    self.doneButton.frame = CGRectMake(doneX, contentTop + (contentH - doneH) / 2.0, doneW, doneH);

    NSUInteger btnCount = self.toolbarButtons.count;
    CGFloat areaX = 8.0;
    CGFloat areaRight = doneX - 4.0;
    CGFloat spacing = 2.0;
    if (btnCount > 0 && areaRight > areaX) {
        CGFloat btnSize = MIN(26.0, MAX(18.0, contentH));
        CGFloat maxBtnSize = (areaRight - areaX - spacing * (btnCount - 1)) / btnCount;
        btnSize = MIN(btnSize, MAX(14.0, maxBtnSize));
        CGFloat totalW = btnCount * btnSize + (btnCount - 1) * spacing;
        CGFloat startX = areaX + MAX(0.0, (areaRight - areaX - totalW) / 2.0);
        CGFloat y = contentTop + (contentH - btnSize) / 2.0;
        for (NSUInteger i = 0; i < btnCount; i++) {
            self.toolbarButtons[i].frame = CGRectMake(round(startX + i * (btnSize + spacing)), round(y), round(btnSize), round(btnSize));
        }
    }

    CGFloat yCursor = headerH;
    const CGFloat suggestionH = 28.0;
    if (self.mode != AmethystKeyboardModeEmoji) {
        self.suggestionStack.frame = CGRectMake(6.0, yCursor + 1.0, MAX(0.0, w - 12.0), suggestionH);
        yCursor += suggestionH + 2.0;
    } else {
        self.suggestionStack.frame = CGRectZero;
    }

    const CGFloat compositionH = 22.0;
    if (!self.compositionLabel.hidden) {
        self.compositionLabel.frame = CGRectMake(12.0, yCursor, MAX(0.0, w - 24.0), compositionH);
        yCursor += compositionH + 2.0;
    } else {
        self.compositionLabel.frame = CGRectZero;
    }

    const CGFloat resizeStrip = 16.0;
    CGFloat keysBottom = h - resizeStrip;
    self.resizeHandle.frame = CGRectMake(w - resizeStrip, h - resizeStrip, resizeStrip, resizeStrip);

    CGFloat bottomH = MAX(30.0, MIN(48.0, h * 0.15));
    CGFloat interGap = MAX(4.0, MIN(8.0, h * 0.02));
    CGFloat bottomY = keysBottom - bottomH;
    CGFloat topAreaTop = yCursor + 3.0;
    CGFloat topAreaH = MAX(0.0, bottomY - interGap - topAreaTop);

    if (self.mode == AmethystKeyboardModeEmoji) {
        CGFloat catH = 30.0;
        self.emojiCategoryBar.frame = CGRectMake(4.0, topAreaTop, MAX(0.0, w - 8.0), catH);
        [self layoutCategoryButtons];
        CGFloat scrollY = topAreaTop + catH + 2.0;
        self.emojiScrollView.frame = CGRectMake(4.0, scrollY, MAX(0.0, w - 8.0), MAX(0.0, bottomY - 2.0 - scrollY));
        [self layoutEmojiGrid];
    } else {
        self.emojiCategoryBar.frame = CGRectZero;
        self.emojiScrollView.frame = CGRectZero;
        if (self.topRows.count > 0) {
            CGFloat gapEstimate = MAX(3.0, MIN(6.0, w / 85.0));
            CGFloat rowH = MAX(24.0, (topAreaH - gapEstimate * (self.topRows.count - 1)) / self.topRows.count);
            CGFloat fontSize = MAX(13.0, MIN(23.0, rowH * 0.46));
            [self layoutRows:self.topRows pads:self.topRowPads inRect:CGRectMake(0, topAreaTop, w, topAreaH) fontSize:fontSize];
        }
    }

    if (self.bottomRow.count > 0) {
        CGFloat bottomFont = MAX(12.0, MIN(18.0, bottomH * 0.44));
        [self layoutRows:@[self.bottomRow]
                    pads:@[[NSValue valueWithCGPoint:CGPointMake(0.12, 0.12)]]
                  inRect:CGRectMake(0, bottomY, w, bottomH)
                fontSize:bottomFont];
    }
}

#pragma mark Frame and gestures

- (void)persistFrame {
    if (self.frame.size.width <= 0 || self.frame.size.height <= 0) return;
    setPrefObject(kPrefFloatingFrame, NSStringFromCGRect(self.frame));
}

- (void)clampToBounds:(CGRect)bounds persist:(BOOL)persist {
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    CGRect f = self.frame;
    CGFloat availW = MAX(1.0, bounds.size.width - kFloatingEdgeMargin * 2);
    CGFloat availH = MAX(1.0, bounds.size.height - kFloatingEdgeMargin * 2);
    CGFloat minW = MIN(kFloatingMinWidth, availW);
    CGFloat minH = MIN(kFloatingMinHeight, availH);
    f.size.width = MAX(minW, MIN(f.size.width, availW));
    f.size.height = MAX(minH, MIN(f.size.height, availH));
    CGFloat minX = bounds.origin.x + kFloatingEdgeMargin;
    CGFloat minY = bounds.origin.y + kFloatingEdgeMargin;
    CGFloat maxX = bounds.origin.x + bounds.size.width - kFloatingEdgeMargin - f.size.width;
    CGFloat maxY = bounds.origin.y + bounds.size.height - kFloatingEdgeMargin - f.size.height;
    f.origin.x = MIN(MAX(f.origin.x, minX), MAX(minX, maxX));
    f.origin.y = MIN(MAX(f.origin.y, minY), MAX(minY, maxY));
    if (!CGRectEqualToRect(f, self.frame)) {
        self.frame = f;
    }
    if (persist) {
        [self persistFrame];
    }
}

- (void)applySavedOrInitialFrameInBounds:(CGRect)bounds {
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    CGRect target = CGRectZero;
    id saved = getPrefObject(kPrefFloatingFrame);
    if ([saved isKindOfClass:NSString.class] && [(NSString *)saved length] > 0) {
        target = CGRectFromString(saved);
    }
    if (CGRectIsEmpty(target) || target.size.width <= 0 || target.size.height <= 0) {
        CGFloat availW = MAX(1.0, bounds.size.width - kFloatingEdgeMargin * 2);
        CGFloat availH = MAX(1.0, bounds.size.height - kFloatingEdgeMargin * 2);
        CGFloat w = MIN(availW, MAX(MIN(kFloatingMinWidth, availW), bounds.size.width * 0.62));
        CGFloat h = MIN(availH, MAX(MIN(kFloatingMinHeight, availH), bounds.size.height * 0.42));
        CGFloat x = bounds.origin.x + (bounds.size.width - w) / 2.0;
        CGFloat y = bounds.origin.y + bounds.size.height - h - MAX(16.0, bounds.size.height * 0.04);
        target = CGRectMake(round(x), round(y), round(w), round(h));
    }
    self.frame = target;
    [self clampToBounds:bounds persist:NO];
}

- (void)handleHeaderPan:(UIPanGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        _dragStartFrame = self.frame;
    }
    UIView *container = self.superview;
    if (container == nil) return;
    CGPoint translation = [recognizer translationInView:container];
    CGRect frame = _dragStartFrame;
    frame.origin.x += translation.x;
    frame.origin.y += translation.y;
    self.frame = frame;
    [self clampToBounds:container.bounds persist:NO];
    if (recognizer.state == UIGestureRecognizerStateEnded ||
        recognizer.state == UIGestureRecognizerStateCancelled ||
        recognizer.state == UIGestureRecognizerStateFailed) {
        [self persistFrame];
    }
}

- (void)handleResizePan:(UIPanGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        _resizeStartFrame = self.frame;
    }
    UIView *container = self.superview;
    if (container == nil) return;
    CGPoint translation = [recognizer translationInView:container];
    CGRect frame = _resizeStartFrame;
    CGFloat maxW = MAX(1.0, container.bounds.size.width - kFloatingEdgeMargin * 2);
    CGFloat maxH = MAX(1.0, container.bounds.size.height - kFloatingEdgeMargin * 2);
    CGFloat minW = MIN(kFloatingMinWidth, maxW);
    CGFloat minH = MIN(kFloatingMinHeight, maxH);
    frame.size.width = MAX(minW, MIN(frame.size.width + translation.x, maxW));
    frame.size.height = MAX(minH, MIN(frame.size.height + translation.y, maxH));
    self.frame = frame;
    [self clampToBounds:container.bounds persist:NO];
    if (recognizer.state == UIGestureRecognizerStateEnded ||
        recognizer.state == UIGestureRecognizerStateCancelled ||
        recognizer.state == UIGestureRecognizerStateFailed) {
        [self persistFrame];
    }
}

- (void)handlePinch:(UIPinchGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        _pinchStartFrame = self.frame;
    }
    UIView *container = self.superview;
    if (container == nil) return;
    CGRect start = _pinchStartFrame;
    CGFloat maxW = MAX(1.0, container.bounds.size.width - kFloatingEdgeMargin * 2);
    CGFloat maxH = MAX(1.0, container.bounds.size.height - kFloatingEdgeMargin * 2);
    CGFloat minW = MIN(kFloatingMinWidth, maxW);
    CGFloat minH = MIN(kFloatingMinHeight, maxH);
    CGFloat w = MAX(minW, MIN(start.size.width * recognizer.scale, maxW));
    CGFloat h = MAX(minH, MIN(start.size.height * recognizer.scale, maxH));
    CGFloat cx = CGRectGetMidX(start);
    CGFloat cy = CGRectGetMidY(start);
    self.frame = CGRectMake(cx - w / 2.0, cy - h / 2.0, w, h);
    [self clampToBounds:container.bounds persist:NO];
    if (recognizer.state == UIGestureRecognizerStateEnded ||
        recognizer.state == UIGestureRecognizerStateCancelled ||
        recognizer.state == UIGestureRecognizerStateFailed) {
        [self persistFrame];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.headerPan && [touch.view isKindOfClass:UIControl.class]) {
        return NO;
    }
    return YES;
}

@end

#pragma mark - Floating window

@interface AmethystFloatingKeyboardWindow : UIWindow
@end

@implementation AmethystFloatingKeyboardWindow
- (BOOL)canBecomeKeyWindow {
    return NO;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface AmethystFloatingKeyboardRootViewController : UIViewController
@property (nonatomic, strong) AmethystFloatingKeyboardView *keyboardView;
@end

@implementation AmethystFloatingKeyboardRootViewController

- (void)loadView {
    UIView *view = [[UIView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    self.view = view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.keyboardView = [[AmethystFloatingKeyboardView alloc] initWithFrame:CGRectMake(0, 0, kFloatingMinWidth, kFloatingMinHeight)];
    [self.view addSubview:self.keyboardView];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.keyboardView.superview == self.view) {
        [self.keyboardView clampToBounds:self.view.bounds persist:NO];
    }
}

@end

static UIWindowScene *AmethystActiveWindowScene(void) {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *inactive = nil;
        UIWindowScene *any = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (any == nil) any = windowScene;
            if (windowScene.activationState == UISceneActivationStateForegroundActive) {
                return windowScene;
            }
            if (inactive == nil && windowScene.activationState == UISceneActivationStateForegroundInactive) {
                inactive = windowScene;
            }
        }
        return inactive ?: any;
    }
    return nil;
}

#pragma mark - Controller

@interface AmethystFloatingKeyboard () <AmethystFloatingKeyboardViewDelegate>
@property (nonatomic, strong, nullable) AmethystFloatingKeyboardWindow *window;
@property (nonatomic, strong, nullable) AmethystFloatingKeyboardRootViewController *rootVC;
@property (nonatomic, weak, nullable) UIResponder *activeResponder;
@property (nonatomic, weak, nullable) UIResponder *systemResponder;
- (void)handleSettingChanged:(NSNotification *)note;
- (void)handleThemeChanged:(NSNotification *)note;
@end

@implementation AmethystFloatingKeyboard

+ (AmethystFloatingKeyboard *)shared {
    static AmethystFloatingKeyboard *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AmethystFloatingKeyboard alloc] init];
    });
    return instance;
}

+ (BOOL)isEnabled {
    return getPrefBool(kPrefFloatingEnabled);
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self
                   selector:@selector(handleSettingChanged:)
                       name:AmethystFloatingKeyboardSettingDidChangeNotification
                     object:nil];
        [center addObserver:self
                   selector:@selector(handleThemeChanged:)
                       name:ThemeDidChangeNotification
                     object:nil];
    }
    return self;
}

- (void)handleSettingChanged:(NSNotification *)note {
    (void)note;
    if (NSThread.isMainThread) {
        [self reloadEnabledState];
    } else {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadEnabledState];
        });
    }
}

- (void)handleThemeChanged:(NSNotification *)note {
    (void)note;
    if (self.rootVC != nil) {
        [self.rootVC.keyboardView updateAppearance];
    }
}

- (BOOL)isPreparedResponder:(UIResponder *)responder {
    if (responder == nil) return NO;
    return [objc_getAssociatedObject(responder, &kPreparedKey) boolValue];
}

- (BOOL)prepareResponder:(UIResponder *)responder {
    if (![self.class isEnabled]) return NO;
    if (responder == nil) return NO;
    BOOL isField = [responder isKindOfClass:UITextField.class];
    BOOL isView = [responder isKindOfClass:UITextView.class];
    if (!isField && !isView) return NO;
    if ([self isPreparedResponder:responder]) return YES;
    UIView *existingInputView = isField ? ((UITextField *)responder).inputView : ((UITextView *)responder).inputView;
    if (existingInputView != nil) return NO;
    UIView *existingAccessory = isField ? ((UITextField *)responder).inputAccessoryView : ((UITextView *)responder).inputAccessoryView;
    objc_setAssociatedObject(responder, &kOriginalAccessoryKey, existingAccessory, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    AmethystEmptyInputView *emptyInputView = [[AmethystEmptyInputView alloc] initWithFrame:CGRectZero];
    if (isField) {
        UITextField *field = (UITextField *)responder;
        field.inputView = emptyInputView;
        field.inputAccessoryView = nil;
    } else {
        UITextView *textView = (UITextView *)responder;
        textView.inputView = emptyInputView;
        textView.inputAccessoryView = nil;
    }
    objc_setAssociatedObject(responder, &kPreparedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

- (void)restoreResponder:(UIResponder *)responder {
    if (responder == nil || ![self isPreparedResponder:responder]) return;
    BOOL isField = [responder isKindOfClass:UITextField.class];
    BOOL isView = [responder isKindOfClass:UITextView.class];
    UIView *originalAccessory = objc_getAssociatedObject(responder, &kOriginalAccessoryKey);
    if (isField) {
        UITextField *field = (UITextField *)responder;
        field.inputView = nil;
        field.inputAccessoryView = originalAccessory;
    } else if (isView) {
        UITextView *textView = (UITextView *)responder;
        textView.inputView = nil;
        textView.inputAccessoryView = originalAccessory;
    }
    objc_setAssociatedObject(responder, &kPreparedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(responder, &kOriginalAccessoryKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)attachDoneAccessoryToResponder:(UIResponder *)responder {
    if (responder == nil) return;
    BOOL isField = [responder isKindOfClass:UITextField.class];
    BOOL isView = [responder isKindOfClass:UITextView.class];
    if (!isField && !isView) return;
    if ([objc_getAssociatedObject(responder, &kPreparedKey) boolValue]) return;
    UIView *inputView = isField ? ((UITextField *)responder).inputView : ((UITextView *)responder).inputView;
    if (inputView != nil) return;
    id delegate = nil;
    if (isField) {
        delegate = ((UITextField *)responder).delegate;
    } else {
        delegate = ((UITextView *)responder).delegate;
    }
    Class surfaceClass = NSClassFromString(@"SurfaceViewController");
    if (surfaceClass != nil && [delegate isKindOfClass:surfaceClass]) return;
    UIToolbar *existingToolbar = objc_getAssociatedObject(responder, &kDoneAccessoryKey);
    UIView *currentAccessory = isField ? ((UITextField *)responder).inputAccessoryView : ((UITextView *)responder).inputAccessoryView;
    if (existingToolbar != nil && currentAccessory == existingToolbar) return;
    if (currentAccessory != nil) return;
    UIToolbar *toolbar = existingToolbar;
    if (toolbar == nil) {
        toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
        toolbar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        toolbar.translucent = YES;
        UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
        UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:localize(@"keyboard.action.done", nil)
                                                               style:UIBarButtonItemStyleDone
                                                              target:responder
                                                              action:NSSelectorFromString(@"amethystDoneButtonTapped:")];
        toolbar.items = @[flexible, done];
        [toolbar sizeToFit];
        objc_setAssociatedObject(responder, &kDoneAccessoryKey, toolbar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (isField) {
        ((UITextField *)responder).inputAccessoryView = toolbar;
    } else {
        ((UITextView *)responder).inputAccessoryView = toolbar;
    }
}

- (void)detachDoneAccessoryFromResponder:(UIResponder *)responder {
    if (responder == nil) return;
    UIToolbar *toolbar = objc_getAssociatedObject(responder, &kDoneAccessoryKey);
    if (toolbar == nil) return;
    if ([responder isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)responder;
        if (field.inputAccessoryView == toolbar) field.inputAccessoryView = nil;
    } else if ([responder isKindOfClass:UITextView.class]) {
        UITextView *textView = (UITextView *)responder;
        if (textView.inputAccessoryView == toolbar) textView.inputAccessoryView = nil;
    }
    objc_setAssociatedObject(responder, &kDoneAccessoryKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)ensureWindow {
    if (self.window != nil && self.rootVC != nil) return;
    UIWindowScene *scene = AmethystActiveWindowScene();
    AmethystFloatingKeyboardWindow *window = nil;
    if (scene != nil) {
        window = [[AmethystFloatingKeyboardWindow alloc] initWithWindowScene:scene];
        CGRect sceneBounds = scene.coordinateSpace.bounds;
        if (sceneBounds.size.width > 0 && sceneBounds.size.height > 0) {
            window.frame = sceneBounds;
        }
    } else {
        window = [[AmethystFloatingKeyboardWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    }
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    window.windowLevel = UIWindowLevelAlert + 5.0;
    window.hidden = YES;
    AmethystFloatingKeyboardRootViewController *rootVC = [[AmethystFloatingKeyboardRootViewController alloc] initWithNibName:nil bundle:nil];
    window.rootViewController = rootVC;
    if (window.bounds.size.width > 0 && window.bounds.size.height > 0) {
        rootVC.view.frame = window.bounds;
    }
    rootVC.keyboardView.delegate = self;
    self.window = window;
    self.rootVC = rootVC;
}

- (void)presentForResponder:(UIResponder *)responder {
    if (responder == nil || ![self isPreparedResponder:responder]) return;
    self.activeResponder = responder;
    self.systemResponder = nil;
    [self ensureWindow];
    [self.window layoutIfNeeded];
    [self.rootVC.view layoutIfNeeded];
    [self.rootVC.keyboardView resetCompositionState];
    [self.rootVC.keyboardView updateAppearance];
    [self.rootVC.keyboardView applySavedOrInitialFrameInBounds:self.rootVC.view.bounds];
    self.window.hidden = NO;
    [self updateSuggestions];
}

- (void)hidePanel {
    if (self.rootVC != nil) {
        [self.rootVC.keyboardView stopBackspaceRepeat];
        [self.rootVC.keyboardView resetCompositionState];
        [self.rootVC.keyboardView setSuggestions:@[]];
    }
    self.window.hidden = YES;
}

- (void)responderDidResign:(UIResponder *)responder {
    if (responder == nil) return;
    [self restoreResponder:responder];
    if (self.activeResponder == responder) self.activeResponder = nil;
    if (self.systemResponder == responder) self.systemResponder = nil;
    [self hidePanel];
}

- (void)reloadEnabledState {
    BOOL enabled = [self.class isEnabled];
    if (!enabled) {
        UIResponder *responder = self.activeResponder;
        self.activeResponder = nil;
        if (responder != nil) {
            BOOL wasPrepared = [self isPreparedResponder:responder];
            BOOL wasFirst = responder.isFirstResponder;
            if (wasPrepared) {
                [self restoreResponder:responder];
            }
            if (wasFirst) {
                if (wasPrepared) {
                    [AmethystFloatingKeyboard attachDoneAccessoryToResponder:responder];
                    [responder reloadInputViews];
                }
                self.systemResponder = responder;
            }
        }
        [self hidePanel];
        return;
    }
    UIResponder *responder = self.systemResponder;
    if (responder != nil && responder.isFirstResponder) {
        [self detachDoneAccessoryFromResponder:responder];
        if ([self prepareResponder:responder]) {
            [responder reloadInputViews];
            [self presentForResponder:responder];
        } else {
            [AmethystFloatingKeyboard attachDoneAccessoryToResponder:responder];
        }
    }
}

- (void)dismissKeyboard {
    UIResponder *responder = self.activeResponder;
    if (responder != nil) {
        if (responder.isFirstResponder) {
            [responder resignFirstResponder];
            if (responder.isFirstResponder) {
                return;
            }
        }
        if ([self isPreparedResponder:responder]) {
            [self restoreResponder:responder];
        }
        if (self.activeResponder == responder) self.activeResponder = nil;
    }
    [self hidePanel];
}

- (void)systemResponderDidBecome:(UIResponder *)responder {
    self.systemResponder = responder;
}

- (void)systemResponderDidResign:(UIResponder *)responder {
    if (self.systemResponder == responder) self.systemResponder = nil;
}

#pragma mark Text routing

- (NSString *)currentWordPrefix {
    UIResponder *responder = self.activeResponder;
    NSString *text = nil;
    NSUInteger cursor = 0;
    if ([responder isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)responder;
        text = field.text ?: @"";
        UITextRange *selectedRange = field.selectedTextRange;
        if (selectedRange != nil) {
            NSInteger offset = [field offsetFromPosition:field.beginningOfDocument toPosition:selectedRange.start];
            cursor = offset > 0 ? (NSUInteger)offset : 0;
        } else {
            cursor = text.length;
        }
    } else if ([responder isKindOfClass:UITextView.class]) {
        UITextView *textView = (UITextView *)responder;
        text = textView.text ?: @"";
        UITextRange *selectedRange = textView.selectedTextRange;
        if (selectedRange != nil) {
            NSInteger offset = [textView offsetFromPosition:textView.beginningOfDocument toPosition:selectedRange.start];
            cursor = offset > 0 ? (NSUInteger)offset : 0;
        } else {
            cursor = text.length;
        }
    } else {
        return @"";
    }
    if (cursor > text.length) cursor = text.length;
    if (cursor == 0) return @"";
    NSCharacterSet *letters = NSCharacterSet.letterCharacterSet;
    NSInteger i = (NSInteger)cursor - 1;
    while (i >= 0) {
        unichar c = [text characterAtIndex:(NSUInteger)i];
        if (![letters characterIsMember:c]) break;
        i--;
    }
    NSUInteger start = (NSUInteger)(i + 1);
    if (start >= cursor) return @"";
    return [text substringWithRange:NSMakeRange(start, cursor - start)];
}

- (void)updateSuggestions {
    if (self.rootVC == nil) return;
    AmethystFloatingKeyboardView *keyboardView = self.rootVC.keyboardView;
    if (self.activeResponder == nil || keyboardView.mode == AmethystKeyboardModeEmoji) {
        [keyboardView setSuggestions:@[]];
        return;
    }
    NSString *prefix = [self currentWordPrefix];
    if (prefix.length == 0) {
        [keyboardView setSuggestions:@[]];
        return;
    }
    NSString *lowerPrefix = prefix.lowercaseString;
    NSMutableArray<NSString *> *matches = [NSMutableArray arrayWithCapacity:3];
    for (NSString *word in AmethystPredictionWords()) {
        if (word.length <= prefix.length) continue;
        if ([word.lowercaseString hasPrefix:lowerPrefix]) {
            [matches addObject:word];
            if (matches.count >= 3) break;
        }
    }
    [keyboardView setSuggestions:matches];
}

- (void)insertTextIntoResponder:(NSString *)text {
    if (text.length == 0) return;
    UIResponder *responder = self.activeResponder;
    if (responder == nil) return;
    if ([responder isKindOfClass:TrackedTextField.class]) {
        SEL selector = NSSelectorFromString(@"insertFilteredText:");
        if ([responder respondsToSelector:selector]) {
            NSRange (*insertFn)(id, SEL, NSString *) = (NSRange (*)(id, SEL, NSString *))[responder methodForSelector:selector];
            if (insertFn != NULL) {
                insertFn(responder, selector, text);
                return;
            }
        }
    }
    if ([responder isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)responder;
        [field insertText:text];
        [field sendActionsForControlEvents:UIControlEventEditingChanged];
    } else if ([responder isKindOfClass:UITextView.class]) {
        [(UITextView *)responder insertText:text];
    }
}

- (void)deleteBackwardInResponder {
    UIResponder *responder = self.activeResponder;
    if ([responder isKindOfClass:UITextField.class] || [responder isKindOfClass:UITextView.class]) {
        [(id<UIKeyInput>)responder deleteBackward];
    }
}

- (void)handleReturn {
    UIResponder *responder = self.activeResponder;
    if (responder == nil) return;
    if ([responder isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)responder;
        BOOL handled = NO;
        id<UITextFieldDelegate> delegate = field.delegate;
        if ([delegate respondsToSelector:@selector(textFieldShouldReturn:)]) {
            handled = [delegate textFieldShouldReturn:field];
        }
        if (!handled) {
            [field sendActionsForControlEvents:UIControlEventEditingDidEndOnExit];
        }
    } else if ([responder isKindOfClass:UITextView.class]) {
        [(UITextView *)responder insertText:@"\n"];
    }
}

- (BOOL)invokeStandardAction:(SEL)action onResponder:(UIResponder *)responder {
    if (responder == nil || ![responder respondsToSelector:action]) return NO;
    if (![responder canPerformAction:action withSender:nil]) return NO;
    void (*actionFn)(id, SEL, id) = (void (*)(id, SEL, id))[responder methodForSelector:action];
    if (actionFn == NULL) return NO;
    actionFn(responder, action, nil);
    return YES;
}

- (void)performEditAction:(AmethystFloatingEditAction)action {
    UIResponder *responder = self.activeResponder;
    if (responder == nil) return;
    switch (action) {
        case AmethystFloatingEditActionUndo: {
            NSUndoManager *undoManager = responder.undoManager;
            if (undoManager.canUndo) [undoManager undo];
            break;
        }
        case AmethystFloatingEditActionRedo: {
            NSUndoManager *undoManager = responder.undoManager;
            if (undoManager.canRedo) [undoManager redo];
            break;
        }
        case AmethystFloatingEditActionCut:
            [self invokeStandardAction:@selector(cut:) onResponder:responder];
            break;
        case AmethystFloatingEditActionCopy:
            [self invokeStandardAction:@selector(copy:) onResponder:responder];
            break;
        case AmethystFloatingEditActionPaste: {
            if (![self invokeStandardAction:@selector(paste:) onResponder:responder]) {
                NSString *clipboard = UIPasteboard.generalPasteboard.string;
                if (clipboard.length > 0) {
                    [self insertTextIntoResponder:clipboard];
                }
            }
            break;
        }
        case AmethystFloatingEditActionSelectAll:
            [self invokeStandardAction:@selector(selectAll:) onResponder:responder];
            break;
    }
    [self updateSuggestions];
}

#pragma mark View delegate

- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view insertText:(NSString *)text {
    (void)view;
    [self insertTextIntoResponder:text];
    [self updateSuggestions];
}

- (void)floatingKeyboardDeleteBackward:(AmethystFloatingKeyboardView *)view {
    (void)view;
    [self deleteBackwardInResponder];
    [self updateSuggestions];
}

- (void)floatingKeyboardDidTapReturn:(AmethystFloatingKeyboardView *)view {
    (void)view;
    [self handleReturn];
    [self updateSuggestions];
}

- (void)floatingKeyboardDidTapDone:(AmethystFloatingKeyboardView *)view {
    (void)view;
    [self dismissKeyboard];
}

- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view didAcceptSuggestion:(NSString *)suggestion {
    if (suggestion.length == 0) return;
    NSString *prefix = [self currentWordPrefix];
    NSString *toInsert = suggestion;
    if (prefix.length > 0 && suggestion.length > prefix.length &&
        [suggestion.lowercaseString hasPrefix:prefix.lowercaseString]) {
        toInsert = [suggestion substringFromIndex:prefix.length];
    }
    if (toInsert.length > 0) {
        [self insertTextIntoResponder:toInsert];
    }
    [view resetCompositionState];
    [self updateSuggestions];
}

- (void)floatingKeyboard:(AmethystFloatingKeyboardView *)view performEditAction:(AmethystFloatingEditAction)action {
    (void)view;
    [self performEditAction:action];
}

@end

#import "SidebarViewController.h"
#import "ThemeManager.h"
#import "HapticManager.h"
#import "LauncherPreferences.h"
#import "AmethystBlurView.h"
#import "UIView+LiquidGlass.h"
#import <math.h>

static CGFloat AmethystLerp(CGFloat t, CGFloat a, CGFloat b) {
    return (1.0 - t) * a + t * b;
}

static CGFloat AmethystDirection(CGFloat value) {
    if (value > 0.0) return 1.0;
    if (value < 0.0) return -1.0;
    return 0.0;
}

static CGFloat AmethystSoftClamp(CGFloat value, CGFloat lower, CGFloat upper) {
    CGFloat reach = (upper - lower) / 3.0;
    if (reach <= 0.0) return MIN(MAX(value, lower), upper);
    if (value < lower) return lower + reach * tanh(0.55 * (value - lower) / reach);
    if (value > upper) return upper + reach * tanh(0.55 * (value - upper) / reach);
    return value;
}

static void AmethystSpringStep(CGFloat *value, CGFloat *velocity, CGFloat target, CGFloat stiffness, CGFloat damping, CGFloat dt) {
    CGFloat force = -stiffness * (*value - target) - damping * (*velocity);
    *velocity += force * dt;
    *value += *velocity * dt;
}

typedef struct {
    CGFloat scaleX;
    CGFloat scaleY;
    CGFloat driftX;
    CGFloat driftY;
} AmethystFlex;

static AmethystFlex AmethystFlexMake(CGFloat scaleX, CGFloat scaleY, CGFloat driftX, CGFloat driftY) {
    AmethystFlex flex;
    flex.scaleX = scaleX;
    flex.scaleY = scaleY;
    flex.driftX = driftX;
    flex.driftY = driftY;
    return flex;
}

static AmethystFlex AmethystFlexIdentity(void) {
    return AmethystFlexMake(1.0, 1.0, 0.0, 0.0);
}

typedef struct {
    CGFloat movementScalePoints;
    CGFloat movementMinScale;
    CGFloat movementMaxScale;
    CGFloat normalization;
    CGFloat response;
    CGFloat dampingRatio;
    CGFloat trackingResponse;
    CGFloat trackingDampingRatio;
} AmethystFlexSpec;

static AmethystFlexSpec AmethystFlexSpecMake(CGSize size) {
    CGFloat fraction = (MIN(size.width, size.height) - 37.0) / (70.0 - 37.0);
    if (!isfinite(fraction) || fraction < 0.0) fraction = 0.0;
    fraction = MIN(fraction, 1.0);
    AmethystFlexSpec spec;
    spec.movementScalePoints = AmethystLerp(fraction, 10.0, 100.0);
    spec.movementMinScale = AmethystLerp(fraction, 0.9, 0.75);
    spec.movementMaxScale = AmethystLerp(fraction, 1.1, 1.15);
    spec.normalization = AmethystLerp(fraction, 2000.0, 2500.0);
    spec.response = AmethystLerp(fraction, 0.444, 0.5);
    spec.dampingRatio = AmethystLerp(fraction, 0.56, 1.0);
    spec.trackingResponse = AmethystLerp(fraction, 0.444, 0.5);
    spec.trackingDampingRatio = AmethystLerp(fraction, 0.56, 0.9);
    return spec;
}

static void AmethystScaleRange(CGFloat dimension, CGFloat points, CGFloat minScale, CGFloat maxScale, CGFloat *outMin, CGFloat *outMax) {
    if (dimension <= 0.0) {
        *outMin = 1.0;
        *outMax = 1.0;
        return;
    }
    *outMin = MAX(minScale, (dimension - points) / dimension);
    *outMax = MIN((dimension + points) / dimension, maxScale);
}

static AmethystFlex AmethystFlexTarget(CGSize size, CGPoint velocity, CGPoint acceleration) {
    AmethystFlexSpec spec = AmethystFlexSpecMake(size);
    CGFloat rangeXMin, rangeXMax, rangeYMin, rangeYMax;
    AmethystScaleRange(size.width, spec.movementScalePoints, spec.movementMinScale, spec.movementMaxScale, &rangeXMin, &rangeXMax);
    AmethystScaleRange(size.height, spec.movementScalePoints, spec.movementMinScale, spec.movementMaxScale, &rangeYMin, &rangeYMax);
    CGFloat normalizedX = acceleration.x / spec.normalization;
    CGFloat normalizedY = acceleration.y / spec.normalization;
    AmethystFlex result = AmethystFlexIdentity();
    if (normalizedX != 0.0 && !isnan(normalizedX)) {
        CGFloat stretch = AmethystSoftClamp(AmethystLerp(normalizedX, 1.0, rangeXMax), rangeXMin, rangeXMax);
        result.scaleX += stretch - 1.0;
        result.driftX += (1.0 - stretch) * 0.5 * size.width * AmethystDirection(velocity.x);
        result.scaleY += AmethystSoftClamp(AmethystLerp(normalizedX, 1.0, rangeYMin), rangeYMin, rangeYMax) - 1.0;
    }
    if (normalizedY != 0.0 && !isnan(normalizedY)) {
        CGFloat stretch = AmethystSoftClamp(AmethystLerp(normalizedY, 1.0, rangeYMax), rangeYMin, rangeYMax);
        result.scaleY += stretch - 1.0;
        result.driftY += (1.0 - stretch) * 0.5 * size.height * AmethystDirection(velocity.y);
        result.scaleX += AmethystSoftClamp(AmethystLerp(normalizedY, 1.0, rangeXMin), rangeXMin, rangeXMax) - 1.0;
    }
    return result;
}

@interface AmethystLensView : UIView {
    CALayer *_sheenClipLayer;
    CAGradientLayer *_sheenLayer;
    CAGradientLayer *_rimLayer;
    CALayer *_rimMaskLayer;
}
- (void)applyAccentColor:(UIColor *)accent dark:(BOOL)dark;
- (void)setLiftProgress:(CGFloat)progress;
@end

@implementation AmethystLensView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.layer.masksToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _sheenClipLayer = [CALayer layer];
        _sheenClipLayer.masksToBounds = YES;
        _sheenClipLayer.cornerCurve = kCACornerCurveContinuous;

        _sheenLayer = [CAGradientLayer layer];
        _sheenLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.20].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.08].CGColor
        ];
        _sheenLayer.locations = @[@0.0, @0.32, @0.58, @0.80, @1.0];
        _sheenLayer.startPoint = CGPointMake(0.5, 0.0);
        _sheenLayer.endPoint = CGPointMake(0.5, 1.0);
        [_sheenClipLayer addSublayer:_sheenLayer];
        [self.layer addSublayer:_sheenClipLayer];

        _rimLayer = [CAGradientLayer layer];
        _rimLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.80].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.12].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.42].CGColor
        ];
        _rimLayer.locations = @[@0.0, @0.55, @1.0];
        _rimLayer.startPoint = CGPointMake(0.3, 0.0);
        _rimLayer.endPoint = CGPointMake(0.7, 1.0);
        _rimMaskLayer = [CALayer layer];
        _rimMaskLayer.cornerCurve = kCACornerCurveContinuous;
        _rimMaskLayer.borderColor = UIColor.blackColor.CGColor;
        _rimMaskLayer.borderWidth = 2.0 / MAX(1.0, UIScreen.mainScreen.scale);
        _rimMaskLayer.contentsScale = UIScreen.mainScreen.scale;
        _rimLayer.mask = _rimMaskLayer;
        [self.layer addSublayer:_rimLayer];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat radius = MIN(bounds.size.width, bounds.size.height) * 0.5;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = radius;
    _sheenClipLayer.frame = bounds;
    _sheenClipLayer.cornerRadius = radius;
    _sheenLayer.frame = bounds;
    _rimLayer.frame = bounds;
    _rimMaskLayer.frame = bounds;
    _rimMaskLayer.cornerRadius = radius;
    [CATransaction commit];
}

- (void)applyAccentColor:(UIColor *)accent dark:(BOOL)dark {
    self.backgroundColor = [accent colorWithAlphaComponent:(dark ? 0.20 : 0.14)];
}

- (void)setLiftProgress:(CGFloat)progress {
}

@end

@interface AmethystDisplayLinkProxy : NSObject
@property (nonatomic, copy) void (^handler)(CADisplayLink *link);
- (void)tick:(CADisplayLink *)link;
@end

@implementation AmethystDisplayLinkProxy
- (void)tick:(CADisplayLink *)link {
    if (self.handler) self.handler(link);
}
@end

@interface SidebarTabItem : UIView
@property (nonatomic) UIImageView *iconView;
@property (nonatomic) UILabel *titleLabel;
@property (nonatomic) UIView *indicatorView;
@property (nonatomic) BOOL isSelected;
@property (nonatomic) BOOL indicatorHorizontal;
@property (nonatomic) BOOL compact;
@property (nonatomic) NSArray<NSLayoutConstraint *> *indicatorConstraints;
@property (nonatomic) NSLayoutConstraint *iconCenterYConstraint;
@property (nonatomic, readonly) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, copy) void (^tapHandler)(void);
@end

@implementation SidebarTabItem

- (instancetype)initWithIcon:(NSString *)iconName title:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = title;
        self.accessibilityTraits = UIAccessibilityTraitButton;

        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:iconName]];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.text = title;
        [self addSubview:_titleLabel];

        _indicatorView = [[UIView alloc] init];
        _indicatorView.translatesAutoresizingMaskIntoConstraints = NO;
        _indicatorView.layer.cornerRadius = 1.5;
        _indicatorView.hidden = YES;
        [self addSubview:_indicatorView];
        [self applyIndicatorConstraints];

        _iconCenterYConstraint = [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-8.0];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            _iconCenterYConstraint,
            [_iconView.widthAnchor constraintEqualToConstant:24],
            [_iconView.heightAnchor constraintEqualToConstant:24],

            [_titleLabel.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:2],
            [_titleLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_titleLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:2],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-2],
        ]];

        _tapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTap)];
        [self addGestureRecognizer:_tapRecognizer];
    }
    return self;
}

- (void)applyIndicatorConstraints {
    if (_indicatorConstraints) [NSLayoutConstraint deactivateConstraints:_indicatorConstraints];
    if (_indicatorHorizontal) {
        _indicatorConstraints = @[
            [_indicatorView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_indicatorView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3],
            [_indicatorView.widthAnchor constraintEqualToConstant:16],
            [_indicatorView.heightAnchor constraintEqualToConstant:3],
        ];
    } else {
        _indicatorConstraints = @[
            [_indicatorView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:2],
            [_indicatorView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_indicatorView.widthAnchor constraintEqualToConstant:3],
            [_indicatorView.heightAnchor constraintEqualToConstant:16],
        ];
    }
    [NSLayoutConstraint activateConstraints:_indicatorConstraints];
}

- (void)setIndicatorHorizontal:(BOOL)indicatorHorizontal {
    if (_indicatorHorizontal == indicatorHorizontal) return;
    _indicatorHorizontal = indicatorHorizontal;
    [self applyIndicatorConstraints];
}

- (void)setCompact:(BOOL)compact {
    if (_compact == compact) return;
    _compact = compact;
    _titleLabel.hidden = compact;
    _iconCenterYConstraint.constant = compact ? 0.0 : -8.0;
}

- (void)didTap {
    if (self.tapHandler) self.tapHandler();
}

- (void)setIsSelected:(BOOL)isSelected {
    _isSelected = isSelected;
    self.indicatorView.hidden = !isSelected;
    self.accessibilityTraits = isSelected ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
}

- (BOOL)accessibilityActivate {
    if (self.tapHandler) {
        self.tapHandler();
        return YES;
    }
    return NO;
}

@end

@interface SidebarViewController ()
@property (nonatomic) NSArray<SidebarTabItem *> *items;
@property (nonatomic) UIView *stackContainer;
@property (nonatomic) UIView *dockBackground;
@property (nonatomic) AmethystLensView *lensView;
@property (nonatomic) NSArray<NSDictionary *> *tabConfig;
@property (nonatomic) NSArray<NSLayoutConstraint *> *itemConstraints;
@property (nonatomic) NSLayoutConstraint *containerWidthConstraint;
@property (nonatomic) NSLayoutConstraint *containerHeightConstraint;
@property (nonatomic) BOOL selectionInitialized;
@property (nonatomic) BOOL layoutHorizontal;
@property (nonatomic) BOOL layoutGlass;
@property (nonatomic) BOOL layoutCompact;
@property (nonatomic) NSInteger displayedTab;
@property (nonatomic) UILongPressGestureRecognizer *selectionGesture;
@property (nonatomic) BOOL ignoringGesture;
@property (nonatomic) BOOL hasTrackedDrag;
@property (nonatomic) CGPoint dragStartTouch;
@property (nonatomic) CGFloat dragStartOrigin;
@property (nonatomic) NSInteger dragIndex;
@property (nonatomic) BOOL isDragging;
@property (nonatomic) BOOL isLifting;
@property (nonatomic) CGFloat liftProgress;
@property (nonatomic) CGFloat liftVelocity;
@property (nonatomic) AmethystFlex flex;
@property (nonatomic) AmethystFlex flexVelocity;
@property (nonatomic) BOOL flexTracking;
@property (nonatomic) CADisplayLink *flexLink;
@property (nonatomic) AmethystDisplayLinkProxy *displayLinkProxy;
@property (nonatomic) CFTimeInterval flexLastTimestamp;
@property (nonatomic) NSTimer *unliftTimer;
@property (nonatomic) BOOL hasMotionPosition;
@property (nonatomic) BOOL hasMotionVelocity;
@property (nonatomic) BOOL hasMotionAcceleration;
@property (nonatomic) CGPoint motionPosition;
@property (nonatomic) double motionTime;
@property (nonatomic) CGPoint motionVelocity;
@property (nonatomic) CGPoint motionAcceleration;
- (void)rebuildItemConstraints;
- (void)applyContainerLayout;
- (void)updateDockChrome;
- (void)updateSelectionAnimated:(BOOL)animated;
- (void)updateItemAppearanceAnimated:(BOOL)animated;
- (void)updateColors;
- (void)selectItemAtIndex:(NSInteger)index;
- (void)pulseLift;
- (NSInteger)itemIndexAtPoint:(CGPoint)point;
- (CGSize)lensSizeForContainerSize:(CGSize)containerSize;
- (void)applyLensGeometryForContainerSize:(CGSize)containerSize;
- (CGPoint)lensCenterForItemAtIndex:(NSUInteger)idx;
- (CGFloat)lensOriginAlongAxisForItemAtIndex:(NSUInteger)idx;
- (CGPoint)lensCenterForOriginAlongAxis:(CGFloat)origin;
- (CGFloat)containerLengthAlongAxis;
- (CGFloat)lensLengthAlongAxis;
- (void)moveLensToOriginAlongAxis:(CGFloat)origin animated:(BOOL)animated;
- (void)handleSelectionGesture:(UILongPressGestureRecognizer *)gesture;
- (void)scheduleUnliftAfterHangTime;
- (void)setLensLifted:(BOOL)lifted;
- (void)cancelActiveInteraction;
- (void)resetLensMotion;
- (void)addLensMotionSample:(CGPoint)sample timestamp:(double)timestamp;
- (void)startFlexLink;
- (void)stopFlexLink;
- (void)flexTick:(CADisplayLink *)link;
- (void)applyFlexTransform;
@end

@implementation SidebarViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.flex = AmethystFlexIdentity();
    self.dragIndex = -1;

    self.stackContainer = [[UIView alloc] init];
    self.stackContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.stackContainer];

    self.selectionGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleSelectionGesture:)];
    self.selectionGesture.minimumPressDuration = 0.0;
    self.selectionGesture.allowableMovement = CGFLOAT_MAX;
    self.selectionGesture.cancelsTouchesInView = NO;
    [self.stackContainer addGestureRecognizer:self.selectionGesture];

    self.dockBackground = [[UIView alloc] init];
    self.dockBackground.translatesAutoresizingMaskIntoConstraints = NO;
    self.dockBackground.userInteractionEnabled = NO;
    self.dockBackground.hidden = YES;
    [self.stackContainer addSubview:self.dockBackground];

    [NSLayoutConstraint activateConstraints:@[
        [self.dockBackground.topAnchor constraintEqualToAnchor:self.stackContainer.topAnchor],
        [self.dockBackground.bottomAnchor constraintEqualToAnchor:self.stackContainer.bottomAnchor],
        [self.dockBackground.leadingAnchor constraintEqualToAnchor:self.stackContainer.leadingAnchor],
        [self.dockBackground.trailingAnchor constraintEqualToAnchor:self.stackContainer.trailingAnchor],
    ]];

    self.lensView = [[AmethystLensView alloc] initWithFrame:CGRectZero];
    self.lensView.hidden = YES;
    [self.stackContainer addSubview:self.lensView];

    NSArray *tabConfig = @[
        @{@"icon": @"gamecontroller", @"title": @"Game"},
        @{@"icon": @"wrench.adjustable", @"title": @"Mod"},
        @{@"icon": @"shippingbox", @"title": @"Modpack"},
        @{@"icon": @"paintpalette", @"title": @"Shader"},
        @{@"icon": @"paintbrush.fill", @"title": @"Resource Pack"},
        @{@"icon": @"map", @"title": @"Maps"},
    ];
    _tabConfig = tabConfig;

    NSMutableArray *itemArray = [NSMutableArray array];
    for (int i = 0; i < tabConfig.count; i++) {
        NSDictionary *config = tabConfig[i];
        SidebarTabItem *item = [[SidebarTabItem alloc] initWithIcon:config[@"icon"] title:config[@"title"]];
        item.tag = i;
        __weak typeof(self) weakSelf = self;
        item.tapHandler = ^{
            [HapticManager.shared play:HapticTypeLight];
            [weakSelf selectItemAtIndex:i];
        };
        [self.stackContainer addSubview:item];
        [itemArray addObject:item];
    }
    self.items = itemArray;

    self.selectedTab = SidebarTabGame;
    _displayedTab = SidebarTabGame;
    self.layoutHorizontal = self.horizontal;
    self.layoutGlass = [UIView lg_isEnabled];
    self.layoutCompact = self.layoutGlass && !self.horizontal;
    [self rebuildItemConstraints];

    [NSLayoutConstraint activateConstraints:@[
        [self.stackContainer.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.stackContainer.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];
    [self applyContainerLayout];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:AmethystBlurIntensityDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:LiquidGlassDidChangeNotification object:nil];
    [self updateColors];
    [self updateSelectionAnimated:NO];
}

- (void)rebuildItemConstraints {
    if (_itemConstraints) [NSLayoutConstraint deactivateConstraints:_itemConstraints];
    NSMutableArray *c = [NSMutableArray array];
    NSUInteger n = self.items.count;
    if (_layoutHorizontal) {
        SidebarTabItem *prev = nil;
        CGFloat inset = _layoutGlass ? 4.0 : 0.0;
        for (SidebarTabItem *item in self.items) {
            [c addObjectsFromArray:@[
                [item.topAnchor constraintEqualToAnchor:self.stackContainer.topAnchor constant:inset],
                [item.bottomAnchor constraintEqualToAnchor:self.stackContainer.bottomAnchor constant:-inset],
                [item.widthAnchor constraintEqualToAnchor:self.stackContainer.widthAnchor multiplier:1.0 / n],
            ]];
            if (prev) [c addObject:[item.leadingAnchor constraintEqualToAnchor:prev.trailingAnchor]];
            else [c addObject:[item.leadingAnchor constraintEqualToAnchor:self.stackContainer.leadingAnchor]];
            prev = item;
        }
        if (prev) [c addObject:[prev.trailingAnchor constraintEqualToAnchor:self.stackContainer.trailingAnchor]];
    } else if (_layoutCompact) {
        SidebarTabItem *prev = nil;
        for (SidebarTabItem *item in self.items) {
            [c addObjectsFromArray:@[
                [item.leadingAnchor constraintEqualToAnchor:self.stackContainer.leadingAnchor],
                [item.trailingAnchor constraintEqualToAnchor:self.stackContainer.trailingAnchor],
                [item.heightAnchor constraintEqualToConstant:56.0],
            ]];
            if (prev) [c addObject:[item.topAnchor constraintEqualToAnchor:prev.bottomAnchor]];
            else [c addObject:[item.topAnchor constraintEqualToAnchor:self.stackContainer.topAnchor constant:4.0]];
            prev = item;
        }
        if (prev) [c addObject:[prev.bottomAnchor constraintEqualToAnchor:self.stackContainer.bottomAnchor constant:-4.0]];
    } else {
        SidebarTabItem *prev = nil;
        for (SidebarTabItem *item in self.items) {
            [c addObjectsFromArray:@[
                [item.leadingAnchor constraintEqualToAnchor:self.stackContainer.leadingAnchor],
                [item.trailingAnchor constraintEqualToAnchor:self.stackContainer.trailingAnchor],
                [item.heightAnchor constraintEqualToAnchor:self.stackContainer.heightAnchor multiplier:1.0 / n],
            ]];
            if (prev) [c addObject:[item.topAnchor constraintEqualToAnchor:prev.bottomAnchor]];
            else [c addObject:[item.topAnchor constraintEqualToAnchor:self.stackContainer.topAnchor]];
            prev = item;
        }
        if (prev) [c addObject:[prev.bottomAnchor constraintEqualToAnchor:self.stackContainer.bottomAnchor]];
    }
    _itemConstraints = c;
    [NSLayoutConstraint activateConstraints:c];
    for (SidebarTabItem *item in self.items) {
        item.indicatorHorizontal = _layoutHorizontal;
        item.compact = _layoutCompact;
    }
}

- (void)applyContainerLayout {
    if (!self.stackContainer) return;
    BOOL glass = [UIView lg_isEnabled];
    BOOL compact = glass && !_horizontal;
    BOOL needsRebuild = (_layoutGlass != glass || _layoutCompact != compact || _layoutHorizontal != _horizontal) && self.items.count > 0;
    _layoutGlass = glass;
    _layoutCompact = compact;
    _layoutHorizontal = _horizontal;
    if (needsRebuild) [self rebuildItemConstraints];
    if (self.containerWidthConstraint) self.containerWidthConstraint.active = NO;
    if (self.containerHeightConstraint) self.containerHeightConstraint.active = NO;

    NSUInteger n = MAX((NSUInteger)1, self.items.count);
    if (glass) {
        if (_horizontal) {
            self.containerWidthConstraint = [self.stackContainer.widthAnchor constraintEqualToAnchor:self.view.widthAnchor constant:-16.0];
            self.containerHeightConstraint = [self.stackContainer.heightAnchor constraintEqualToAnchor:self.view.heightAnchor constant:-8.0];
        } else {
            self.containerWidthConstraint = [self.stackContainer.widthAnchor constraintEqualToAnchor:self.view.widthAnchor constant:-8.0];
            self.containerHeightConstraint = [self.stackContainer.heightAnchor constraintEqualToConstant:(8.0 + 56.0 * n)];
        }
    } else {
        self.containerWidthConstraint = [self.stackContainer.widthAnchor constraintEqualToAnchor:self.view.widthAnchor];
        self.containerHeightConstraint = [self.stackContainer.heightAnchor constraintEqualToAnchor:self.view.heightAnchor multiplier:0.85];
    }
    self.containerWidthConstraint.active = YES;
    self.containerHeightConstraint.active = YES;
    [self.view setNeedsLayout];
}

- (UIView *)witchTourTabViewForTab:(SidebarTab)tab {
    if ((NSUInteger)tab >= self.items.count) return nil;
    return self.items[(NSUInteger)tab];
}

- (void)setHorizontal:(BOOL)horizontal {
    if (_horizontal == horizontal && self.itemConstraints.count > 0) return;
    _horizontal = horizontal;
    if (!self.items) return;
    [self applyContainerLayout];
    [self updateItemAppearanceAnimated:NO];
    if ([UIView lg_isEnabled]) {
        [self.stackContainer layoutIfNeeded];
        if (!self.isDragging) [self updateSelectionAnimated:NO];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if ([UIView lg_isEnabled]) {
        [self updateDockChrome];
        [self updateSelectionAnimated:NO];
    }
}

- (void)updateDockChrome {
    if (![UIView lg_isEnabled] || !self.dockBackground) return;
    self.dockBackground.hidden = NO;
    CGFloat w = self.stackContainer.bounds.size.width;
    CGFloat h = self.stackContainer.bounds.size.height;
    if (w <= 0.0 || h <= 0.0) return;
    CGFloat radius = MIN(w, h) / 2.0;
    CACornerMask allCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    [self.dockBackground lg_addGlassEffectWithTint:nil cornerRadius:radius maskedCorners:allCorners];
    self.dockBackground.layer.cornerRadius = radius;
    self.dockBackground.layer.maskedCorners = allCorners;
    self.dockBackground.layer.masksToBounds = YES;
    self.dockBackground.layer.borderWidth = 0.75;
    self.dockBackground.layer.borderColor = [ThemeManager.shared.uiBorderColor colorWithAlphaComponent:0.35].CGColor;
}

- (CGSize)lensSizeForContainerSize:(CGSize)containerSize {
    NSUInteger n = MAX((NSUInteger)1, self.items.count);
    if (self.horizontal) {
        CGFloat itemWidth = containerSize.width / n;
        CGFloat width = MIN(itemWidth + 8.0, MAX(0.0, containerSize.width - 4.0));
        CGFloat height = MAX(0.0, containerSize.height - 4.0);
        return CGSizeMake(width, height);
    }
    CGFloat itemHeight = 56.0;
    if (self.items.count > 0 && self.items.firstObject.bounds.size.height > 0.0) {
        itemHeight = self.items.firstObject.bounds.size.height;
    }
    CGFloat width = MAX(0.0, containerSize.width - 4.0);
    CGFloat height = MIN(itemHeight + 8.0, MAX(0.0, containerSize.height - 4.0));
    return CGSizeMake(width, height);
}

- (void)applyLensGeometryForContainerSize:(CGSize)containerSize {
    CGSize size = [self lensSizeForContainerSize:containerSize];
    if (size.width <= 0.0 || size.height <= 0.0) return;
    if (CGSizeEqualToSize(self.lensView.bounds.size, size)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.lensView.bounds = CGRectMake(0.0, 0.0, size.width, size.height);
    [CATransaction commit];
    [self.lensView setNeedsLayout];
    [self.lensView layoutIfNeeded];
}

- (CGPoint)lensCenterForItemAtIndex:(NSUInteger)idx {
    SidebarTabItem *item = self.items[idx];
    CGSize containerSize = self.stackContainer.bounds.size;
    if (self.horizontal) {
        return CGPointMake(CGRectGetMidX(item.frame), containerSize.height * 0.5);
    }
    return CGPointMake(containerSize.width * 0.5, CGRectGetMidY(item.frame));
}

- (CGFloat)lensOriginAlongAxisForItemAtIndex:(NSUInteger)idx {
    CGPoint center = [self lensCenterForItemAtIndex:idx];
    CGSize lensSize = self.lensView.bounds.size;
    return self.horizontal ? center.x - lensSize.width * 0.5 : center.y - lensSize.height * 0.5;
}

- (CGPoint)lensCenterForOriginAlongAxis:(CGFloat)origin {
    CGSize containerSize = self.stackContainer.bounds.size;
    CGSize lensSize = self.lensView.bounds.size;
    if (self.horizontal) {
        return CGPointMake(origin + lensSize.width * 0.5, containerSize.height * 0.5);
    }
    return CGPointMake(containerSize.width * 0.5, origin + lensSize.height * 0.5);
}

- (CGFloat)containerLengthAlongAxis {
    CGSize containerSize = self.stackContainer.bounds.size;
    return self.horizontal ? containerSize.width : containerSize.height;
}

- (CGFloat)lensLengthAlongAxis {
    CGSize lensSize = self.lensView.bounds.size;
    return self.horizontal ? lensSize.width : lensSize.height;
}

- (void)updateSelectionAnimated:(BOOL)animated {
    if (!self.lensView || !self.items.count) return;
    if (![UIView lg_isEnabled]) {
        self.lensView.hidden = YES;
        return;
    }
    self.lensView.hidden = NO;
    [self.stackContainer layoutIfNeeded];
    CGSize containerSize = self.stackContainer.bounds.size;
    if (containerSize.width <= 0.0 || containerSize.height <= 0.0) return;
    [self applyLensGeometryForContainerSize:containerSize];
    if (self.isDragging) return;
    NSInteger idx = self.displayedTab;
    if (idx < 0 || idx >= (NSInteger)self.items.count) idx = 0;
    CGPoint target = [self lensCenterForItemAtIndex:(NSUInteger)idx];
    BOOL changed = !CGPointEqualToPoint(self.lensView.center, target);
    if (animated && self.selectionInitialized && changed) {
        [UIView animateWithDuration:0.4
                              delay:0.0
             usingSpringWithDamping:0.8
              initialSpringVelocity:0.5
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.lensView.center = target;
        } completion:nil];
    } else if (changed || !self.selectionInitialized) {
        [self.lensView.layer removeAllAnimations];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.lensView.center = target;
        [CATransaction commit];
    }
    self.selectionInitialized = YES;
}

- (void)moveLensToOriginAlongAxis:(CGFloat)origin animated:(BOOL)animated {
    CGPoint center = [self lensCenterForOriginAlongAxis:origin];
    if (animated) {
        [UIView animateWithDuration:0.4
                              delay:0.0
             usingSpringWithDamping:0.8
              initialSpringVelocity:0.5
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.lensView.center = center;
        } completion:nil];
    } else {
        [self.lensView.layer removeAllAnimations];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.lensView.center = center;
        [CATransaction commit];
    }
    self.selectionInitialized = YES;
}

- (NSInteger)itemIndexAtPoint:(CGPoint)point {
    NSInteger containingIndex = NSNotFound;
    CGFloat containingDistance = CGFLOAT_MAX;
    NSInteger closestIndex = NSNotFound;
    CGFloat closestDistance = CGFLOAT_MAX;
    for (NSUInteger i = 0; i < self.items.count; i++) {
        SidebarTabItem *item = self.items[i];
        CGRect frame = item.frame;
        CGFloat distance = self.horizontal ? fabs(point.x - CGRectGetMidX(frame)) : fabs(point.y - CGRectGetMidY(frame));
        if (CGRectContainsPoint(frame, point) && distance < containingDistance) {
            containingDistance = distance;
            containingIndex = (NSInteger)i;
        }
        if (distance < closestDistance) {
            closestDistance = distance;
            closestIndex = (NSInteger)i;
        }
    }
    return containingIndex != NSNotFound ? containingIndex : closestIndex;
}

- (void)updateItemAppearanceAnimated:(BOOL)animated {
    ThemeManager *theme = ThemeManager.shared;
    BOOL glass = [UIView lg_isEnabled];
    BOOL compact = glass && !_horizontal;
    NSInteger displayIndex = self.displayedTab;
    if (displayIndex < 0 || displayIndex >= (NSInteger)self.items.count) displayIndex = 0;
    CGFloat selectedScale = self.isLifting ? 1.15 : 1.05;
    void (^changes)(void) = ^{
        for (NSUInteger i = 0; i < self.items.count; i++) {
            SidebarTabItem *item = self.items[i];
            BOOL selected = ((NSInteger)i == displayIndex);
            item.isSelected = selected;
            item.compact = compact;
            item.iconView.tintColor = selected ? theme.accentColor : theme.secondaryTextColor;
            item.titleLabel.textColor = selected ? theme.accentColor : theme.secondaryTextColor;
            item.titleLabel.font = [UIFont systemFontOfSize:(compact ? 10.0 : 9.5) weight:(selected ? UIFontWeightSemibold : UIFontWeightMedium)];
            item.indicatorView.backgroundColor = theme.accentColor;
            item.indicatorView.hidden = glass ? YES : !selected;
            CGFloat scale = glass ? (selected ? selectedScale : 1.0) : 1.0;
            CGAffineTransform transform = CGAffineTransformMakeScale(scale, scale);
            item.iconView.transform = transform;
            item.titleLabel.transform = transform;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.25
                              delay:0.0
             usingSpringWithDamping:0.78
              initialSpringVelocity:0.3
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:changes
                         completion:nil];
    } else {
        changes();
    }
}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    BOOL glass = [UIView lg_isEnabled];
    for (UIView *sub in self.view.subviews) {
        if ([sub isKindOfClass:AmethystBlurView.class]) sub.hidden = glass;
    }
    if (glass) {
        self.view.backgroundColor = UIColor.clearColor;
    } else if ([AmethystBlurView blurEnabledForKey:@"amethyst_sidebar_blur"]) {
        self.view.backgroundColor = [theme.sidebarBackgroundColor colorWithAlphaComponent:0.25 * theme.uiOpacity];
    } else {
        self.view.backgroundColor = theme.sidebarBackgroundColor;
    }

    if (glass) {
        if (!self.isDragging) {
            self.displayedTab = self.selectedTab;
        }
    } else {
        [self cancelActiveInteraction];
    }

    [self applyContainerLayout];
    self.dockBackground.hidden = !glass;
    if (!glass) {
        [self.dockBackground lg_removeGlassEffect];
        self.dockBackground.layer.masksToBounds = NO;
        self.dockBackground.layer.borderWidth = 0.0;
    } else {
        [self updateDockChrome];
        [self.lensView applyAccentColor:theme.accentColor dark:[theme isDarkMode]];
    }
    self.lensView.hidden = !glass;
    self.selectionGesture.enabled = glass;
    for (SidebarTabItem *item in self.items) {
        item.tapRecognizer.enabled = !glass;
    }
    [self updateItemAppearanceAnimated:NO];
    if (glass && !self.isDragging) {
        [self updateSelectionAnimated:NO];
    }
}

- (void)selectItemAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.items.count) return;
    BOOL glass = [UIView lg_isEnabled];
    if (index == self.selectedTab) {
        if (glass) {
            [self pulseLift];
        }
        return;
    }
    if (self.isDragging) [self cancelActiveInteraction];
    _selectedTab = (SidebarTab)index;
    self.displayedTab = index;
    [self updateItemAppearanceAnimated:YES];
    [self updateSelectionAnimated:YES];
    if (glass) {
        [self.unliftTimer invalidate];
        self.unliftTimer = nil;
        if (!self.isLifting) {
            [self resetLensMotion];
            self.flexTracking = NO;
            self.isLifting = YES;
            [self updateItemAppearanceAnimated:YES];
        }
        [self startFlexLink];
        [self scheduleUnliftAfterHangTime];
    }
    if (self.delegate) {
        [self.delegate sidebarDidSelectTab:index];
    }
}

- (void)pulseLift {
    if (![UIView lg_isEnabled]) return;
    [self.unliftTimer invalidate];
    self.unliftTimer = nil;
    if (!self.isLifting) {
        [self resetLensMotion];
        self.flexTracking = NO;
        self.isLifting = YES;
        [self updateItemAppearanceAnimated:YES];
    }
    [self startFlexLink];
    [self scheduleUnliftAfterHangTime];
}

- (void)setSelectedTab:(SidebarTab)tab {
    if (self.isDragging) [self cancelActiveInteraction];
    _selectedTab = tab;
    self.displayedTab = tab;
    if (!self.items) return;
    [self updateItemAppearanceAnimated:NO];
    [self updateSelectionAnimated:NO];
}

- (void)setSelectedTab:(SidebarTab)tab animated:(BOOL)animated {
    if (tab == _selectedTab && self.items.count > 0) {
        [self updateSelectionAnimated:animated];
        return;
    }
    if (self.isDragging) [self cancelActiveInteraction];
    _selectedTab = tab;
    self.displayedTab = tab;
    if (!self.items) return;
    [self updateItemAppearanceAnimated:animated];
    [self updateSelectionAnimated:animated];
}

- (void)handleSelectionGesture:(UILongPressGestureRecognizer *)gesture {
    if (![UIView lg_isEnabled]) return;
    CGPoint location = [gesture locationInView:self.stackContainer];
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan: {
            [self.unliftTimer invalidate];
            self.unliftTimer = nil;
            NSInteger idx = [self itemIndexAtPoint:location];
            if (idx == NSNotFound || ![self.items[idx] isUserInteractionEnabled]) {
                self.ignoringGesture = YES;
                return;
            }
            self.ignoringGesture = NO;
            self.hasTrackedDrag = NO;
            self.dragIndex = idx;
            self.displayedTab = idx;
            self.isDragging = YES;
            self.isLifting = YES;
            self.flexTracking = YES;
            self.dragStartTouch = location;
            [self.stackContainer layoutIfNeeded];
            [self applyLensGeometryForContainerSize:self.stackContainer.bounds.size];
            self.dragStartOrigin = [self lensOriginAlongAxisForItemAtIndex:(NSUInteger)idx];
            [self resetLensMotion];
            [self updateItemAppearanceAnimated:YES];
            [self startFlexLink];
            [self moveLensToOriginAlongAxis:self.dragStartOrigin animated:YES];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            if (self.ignoringGesture || !self.isDragging) return;
            CGFloat delta = self.horizontal ? location.x - self.dragStartTouch.x : location.y - self.dragStartTouch.y;
            if (!self.hasTrackedDrag) {
                if (fabs(delta) < 2.0) return;
                self.hasTrackedDrag = YES;
                [self.lensView.layer removeAllAnimations];
            }
            CGFloat origin = self.dragStartOrigin + delta;
            CGFloat maxOrigin = MAX(0.0, [self containerLengthAlongAxis] - [self lensLengthAlongAxis]);
            origin = MIN(MAX(0.0, origin), maxOrigin);
            CGPoint center = [self lensCenterForOriginAlongAxis:origin];
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self.lensView.center = center;
            [CATransaction commit];
            NSInteger candidate = [self itemIndexAtPoint:location];
            if (candidate != NSNotFound && candidate != self.dragIndex && [self.items[candidate] isUserInteractionEnabled]) {
                self.dragIndex = candidate;
                self.displayedTab = candidate;
                [HapticManager.shared play:HapticTypeSelection];
                [self updateItemAppearanceAnimated:YES];
            }
            break;
        }
        case UIGestureRecognizerStateEnded: {
            if (self.ignoringGesture) {
                self.ignoringGesture = NO;
                return;
            }
            if (!self.isDragging) return;
            self.isDragging = NO;
            self.flexTracking = NO;
            NSInteger target = self.dragIndex;
            if (target < 0 || target >= (NSInteger)self.items.count || ![self.items[target] isUserInteractionEnabled]) {
                target = self.selectedTab;
            }
            BOOL changed = (target != self.selectedTab);
            _selectedTab = (SidebarTab)target;
            self.displayedTab = target;
            [HapticManager.shared play:HapticTypeLight];
            [self updateItemAppearanceAnimated:YES];
            [self updateSelectionAnimated:YES];
            [self startFlexLink];
            [self scheduleUnliftAfterHangTime];
            if (changed && self.delegate) {
                [self.delegate sidebarDidSelectTab:target];
            }
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            if (self.ignoringGesture) {
                self.ignoringGesture = NO;
                return;
            }
            if (!self.isDragging) return;
            self.isDragging = NO;
            self.flexTracking = NO;
            self.displayedTab = self.selectedTab;
            [self updateItemAppearanceAnimated:YES];
            [self updateSelectionAnimated:YES];
            [self startFlexLink];
            [self scheduleUnliftAfterHangTime];
            break;
        }
        default:
            break;
    }
}

- (void)scheduleUnliftAfterHangTime {
    [self.unliftTimer invalidate];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.22 repeats:NO block:^(NSTimer *t) {
        SidebarViewController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.unliftTimer != t) return;
        strongSelf.unliftTimer = nil;
        if (strongSelf.isDragging) return;
        [strongSelf setLensLifted:NO];
    }];
    self.unliftTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)setLensLifted:(BOOL)lifted {
    if (self.isLifting == lifted) {
        if (lifted) [self startFlexLink];
        return;
    }
    if (lifted) {
        [self.unliftTimer invalidate];
        self.unliftTimer = nil;
        [self resetLensMotion];
        self.flexTracking = self.isDragging;
    } else {
        self.flexTracking = NO;
    }
    self.isLifting = lifted;
    [self updateItemAppearanceAnimated:YES];
    [self startFlexLink];
}

- (void)cancelActiveInteraction {
    [self.unliftTimer invalidate];
    self.unliftTimer = nil;
    self.ignoringGesture = NO;
    self.hasTrackedDrag = NO;
    self.isDragging = NO;
    self.flexTracking = NO;
    self.isLifting = NO;
    self.dragIndex = -1;
    [self stopFlexLink];
    self.flex = AmethystFlexIdentity();
    self.flexVelocity = AmethystFlexMake(0.0, 0.0, 0.0, 0.0);
    self.liftProgress = 0.0;
    self.liftVelocity = 0.0;
    [self resetLensMotion];
    if (self.lensView) {
        [self applyFlexTransform];
    }
    self.displayedTab = self.selectedTab;
}

- (void)resetLensMotion {
    self.hasMotionPosition = NO;
    self.hasMotionVelocity = NO;
    self.hasMotionAcceleration = NO;
    self.motionPosition = CGPointZero;
    self.motionTime = 0.0;
    self.motionVelocity = CGPointZero;
    self.motionAcceleration = CGPointZero;
}

- (void)addLensMotionSample:(CGPoint)sample timestamp:(double)timestamp {
    if (!self.hasMotionPosition) {
        self.motionPosition = sample;
        self.motionTime = timestamp;
        self.hasMotionPosition = YES;
        return;
    }
    double deltaTime = timestamp - self.motionTime;
    if (deltaTime <= 0.0) return;
    CGFloat weight = 1.0 - pow(0.7, deltaTime * 120.0);
    CGPoint previousPosition = self.motionPosition;
    CGPoint filteredPosition = CGPointMake(
        previousPosition.x + (sample.x - previousPosition.x) * weight,
        previousPosition.y + (sample.y - previousPosition.y) * weight
    );
    CGPoint sampleVelocity = CGPointMake(
        (filteredPosition.x - previousPosition.x) / deltaTime,
        (filteredPosition.y - previousPosition.y) / deltaTime
    );
    CGPoint velocity;
    if (self.hasMotionVelocity) {
        velocity = CGPointMake(
            self.motionVelocity.x + (sampleVelocity.x - self.motionVelocity.x) * weight,
            self.motionVelocity.y + (sampleVelocity.y - self.motionVelocity.y) * weight
        );
    } else {
        velocity = sampleVelocity;
    }
    CGPoint sampleAcceleration = CGPointMake(
        (fabs(velocity.x) - fabs(self.motionVelocity.x)) / deltaTime,
        (fabs(velocity.y) - fabs(self.motionVelocity.y)) / deltaTime
    );
    CGPoint acceleration;
    if (self.hasMotionAcceleration) {
        acceleration = CGPointMake(
            self.motionAcceleration.x + (sampleAcceleration.x - self.motionAcceleration.x) * weight,
            self.motionAcceleration.y + (sampleAcceleration.y - self.motionAcceleration.y) * weight
        );
    } else {
        acceleration = sampleAcceleration;
    }
    self.motionPosition = filteredPosition;
    self.motionTime = timestamp;
    self.motionVelocity = velocity;
    self.motionAcceleration = acceleration;
    self.hasMotionVelocity = YES;
    self.hasMotionAcceleration = YES;
}

- (void)startFlexLink {
    if (self.flexLink) return;
    AmethystDisplayLinkProxy *proxy = [[AmethystDisplayLinkProxy alloc] init];
    __weak typeof(self) weakSelf = self;
    proxy.handler = ^(CADisplayLink *link) {
        [weakSelf flexTick:link];
    };
    self.displayLinkProxy = proxy;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
    self.flexLastTimestamp = 0.0;
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.flexLink = link;
}

- (void)stopFlexLink {
    [self.flexLink invalidate];
    self.flexLink = nil;
    self.displayLinkProxy = nil;
    self.flexLastTimestamp = 0.0;
}

- (void)flexTick:(CADisplayLink *)link {
    if (![UIView lg_isEnabled] || !self.lensView || self.lensView.hidden) {
        [self stopFlexLink];
        return;
    }
    double now = link.timestamp;
    double deltaTime = self.flexLastTimestamp > 0.0 ? MAX(0.0, MIN(0.1, now - self.flexLastTimestamp)) : 1.0 / 60.0;
    self.flexLastTimestamp = now;
    if (deltaTime <= 0.0) return;

    if (self.flexTracking && self.isDragging) {
        [self addLensMotionSample:self.lensView.center timestamp:now];
    }

    CGSize lensSize = self.lensView.bounds.size;
    AmethystFlexSpec spec = AmethystFlexSpecMake(lensSize);
    AmethystFlex target = self.flexTracking ? AmethystFlexTarget(lensSize, self.motionVelocity, self.motionAcceleration) : AmethystFlexIdentity();
    CGFloat response = self.flexTracking ? spec.trackingResponse : spec.response;
    CGFloat dampingRatio = self.flexTracking ? spec.trackingDampingRatio : spec.dampingRatio;
    CGFloat stiffness = pow(2.0 * M_PI / MAX(0.001, response), 2.0);
    CGFloat damping = 4.0 * M_PI * dampingRatio / MAX(0.001, response);

    AmethystFlex flex = self.flex;
    AmethystFlex flexVelocity = self.flexVelocity;
    double remaining = deltaTime;
    while (remaining > 0.0) {
        CGFloat step = (CGFloat)MIN(remaining, 1.0 / 480.0);
        remaining -= step;
        AmethystSpringStep(&flex.scaleX, &flexVelocity.scaleX, target.scaleX, stiffness, damping, step);
        AmethystSpringStep(&flex.scaleY, &flexVelocity.scaleY, target.scaleY, stiffness, damping, step);
        AmethystSpringStep(&flex.driftX, &flexVelocity.driftX, target.driftX, stiffness, damping, step);
        AmethystSpringStep(&flex.driftY, &flexVelocity.driftY, target.driftY, stiffness, damping, step);
    }
    self.flex = flex;
    self.flexVelocity = flexVelocity;

    CGFloat liftResponse = 0.25;
    CGFloat liftStiffness = pow(2.0 * M_PI / liftResponse, 2.0);
    CGFloat liftDamping = 4.0 * M_PI / liftResponse;
    CGFloat liftTarget = self.isLifting ? 1.0 : 0.0;
    CGFloat liftProgress = self.liftProgress;
    CGFloat liftVelocity = self.liftVelocity;
    remaining = deltaTime;
    while (remaining > 0.0) {
        CGFloat step = (CGFloat)MIN(remaining, 1.0 / 480.0);
        remaining -= step;
        AmethystSpringStep(&liftProgress, &liftVelocity, liftTarget, liftStiffness, liftDamping, step);
    }
    self.liftProgress = liftProgress;
    self.liftVelocity = liftVelocity;
    [self applyFlexTransform];

    BOOL flexSettled = fabs(flex.scaleX - 1.0) < 0.0005 && fabs(flex.scaleY - 1.0) < 0.0005 &&
        fabs(flex.driftX) < 0.01 && fabs(flex.driftY) < 0.01 &&
        fabs(flexVelocity.scaleX) < 0.005 && fabs(flexVelocity.scaleY) < 0.005 &&
        fabs(flexVelocity.driftX) < 0.1 && fabs(flexVelocity.driftY) < 0.1;
    BOOL liftSettled = fabs(liftProgress - liftTarget) < 0.0008 && fabs(liftVelocity) < 0.02;
    if (!self.flexTracking && !self.isDragging && flexSettled && liftSettled) {
        self.flex = AmethystFlexIdentity();
        self.flexVelocity = AmethystFlexMake(0.0, 0.0, 0.0, 0.0);
        self.liftProgress = liftTarget;
        self.liftVelocity = 0.0;
        [self applyFlexTransform];
        [self stopFlexLink];
    }
}

- (void)applyFlexTransform {
    if (!self.lensView) return;
    CGFloat liftScale = 1.0 + 0.035 * self.liftProgress;
    AmethystFlex flex = self.flex;
    CATransform3D transform = CATransform3DTranslate(CATransform3DMakeScale(flex.scaleX * liftScale, flex.scaleY * liftScale, 1.0), flex.driftX, flex.driftY, 0.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.lensView.layer.transform = transform;
    [self.lensView setLiftProgress:self.liftProgress];
    [CATransaction commit];
}

- (void)updateTabAvailabilityForLoader:(NSString *)loader {
    BOOL isVanilla = !loader || [loader isEqualToString:@"Vanilla"] || loader.length == 0;
    for (NSUInteger i = 0; i < self.items.count; i++) {
        SidebarTabItem *item = self.items[i];
        if (i == SidebarTabMod || i == SidebarTabShader) {
            item.alpha = isVanilla ? 0.35 : 1.0;
            item.userInteractionEnabled = !isVanilla;
        } else {
            item.alpha = 1.0;
            item.userInteractionEnabled = YES;
        }
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_unliftTimer invalidate];
    [_flexLink invalidate];
}

@end

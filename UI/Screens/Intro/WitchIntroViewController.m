#import "WitchIntroViewController.h"
#import "WitchLegalService.h"
#import "WitchChangelogService.h"
#import "LauncherPreferences.h"
#import <QuartzCore/QuartzCore.h>

static const CFTimeInterval kWitchIntroHold = 0.30;
static const CFTimeInterval kWitchIntroMove = 1.10;
static const CFTimeInterval kWitchIntroReveal = kWitchIntroHold + kWitchIntroMove * 0.9;
static const CFTimeInterval kWitchIntroRevealDuration = 0.60;
static const CFTimeInterval kWitchIntroTotal = kWitchIntroReveal + kWitchIntroRevealDuration;
static const CFTimeInterval kWitchIntroReadyHold = 0.90;

static double WitchClamp01(double v) {
    return MAX(0.0, MIN(1.0, v));
}

static double WitchInOutQuart(double p) {
    return p < 0.5 ? 8.0 * p * p * p * p : 1.0 - pow(-2.0 * p + 2.0, 4.0) / 2.0;
}

static double WitchOutQuart(double p) {
    return 1.0 - pow(1.0 - p, 4.0);
}

static CGPathRef WitchCreatePolygon(const CGPoint *points, size_t count) {
    CGMutablePathRef path = CGPathCreateMutable();
    if (count == 0) return path;
    CGPathMoveToPoint(path, NULL, points[0].x, points[0].y);
    for (size_t i = 1; i < count; i++) {
        CGPathAddLineToPoint(path, NULL, points[i].x, points[i].y);
    }
    CGPathCloseSubpath(path);
    return path;
}

// Block-glyph table from the reference SVG: char -> advance width + rects.
static NSDictionary<NSString *, id> *WitchGlyphTable(void) {
    static NSDictionary *table;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            @"i": @{@"w": @2, @"rects": @[@[@0, @0, @2, @2], @[@0, @3, @2, @3]]},
            @"t": @{@"w": @5, @"rects": @[@[@1, @0, @2, @6], @[@0, @1.5, @5, @1.5], @[@3, @4.5, @2, @1.5]]},
            @"c": @{@"w": @5, @"rects": @[@[@0, @0, @5, @2], @[@0, @2, @2, @2], @[@0, @4, @5, @2]]},
            @"h": @{@"w": @5, @"rects": @[@[@0, @0, @2, @6], @[@2, @2, @3, @2], @[@3, @4, @2, @2]]},
            @"a": @{@"w": @6, @"rects": @[@[@0, @0, @6, @2], @[@0, @2, @2, @4], @[@4, @2, @2, @4], @[@2, @3, @2, @2]]},
            @"u": @{@"w": @6, @"rects": @[@[@0, @0, @2, @6], @[@4, @0, @2, @6], @[@2, @4, @2, @2]]},
            @"n": @{@"w": @6, @"rects": @[@[@0, @0, @2, @6], @[@4, @0, @2, @6], @[@2, @0, @2, @2]]},
            @"e": @{@"w": @5, @"rects": @[@[@0, @0, @5, @2], @[@0, @2, @2, @4], @[@3, @2, @2, @2], @[@2, @3, @3, @1], @[@2, @5, @3, @1]]},
            @"r": @{@"w": @5, @"rects": @[@[@0, @0, @2, @6], @[@2, @0, @3, @2], @[@3, @2, @2, @1]]},
        };
    });
    return table;
}

@interface WitchIntroAnimationView : UIView
@property (nonatomic, copy, nullable) void (^onAnimationFinished)(void);
- (void)start;
- (void)finishImmediately;
- (void)revealVersionLabel;
@end

@interface WitchIntroAnimationView ()
@property (nonatomic) CALayer *stage;
@property (nonatomic) CALayer *wGroup;
@property (nonatomic) CALayer *lGroup;
@property (nonatomic) CALayer *wMask;
@property (nonatomic) CALayer *lMask;
@property (nonatomic) UILabel *versionLabel;
@property (nonatomic) CADisplayLink *displayLink;
@property (nonatomic) CFTimeInterval startTimestamp;
@property (nonatomic) BOOL animationFinished;
@end

@implementation WitchIntroAnimationView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.backgroundColor = UIColor.blackColor;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;

    _stage = [CALayer layer];
    _stage.bounds = CGRectMake(-48, -16, 96, 32);
    _stage.anchorPoint = CGPointMake(0.5, 0.5);
    [self.layer addSublayer:_stage];

    UIColor *wColor = [UIColor colorWithWhite:0x55 / 255.0 alpha:1.0];
    UIColor *lColor = UIColor.whiteColor;

    static const CGPoint wPoints[] = {
        {0, 0}, {2.17, 0}, {2.17, 2.95}, {3.33, 2.95}, {3.33, 1.59},
        {4.63, 1.59}, {4.63, 2.95}, {5.86, 2.95}, {5.86, 0}, {8, 0},
        {8, 4.38}, {7.15, 4.38}, {7.15, 6}, {5.11, 6}, {5.11, 5.25},
        {4.63, 5.25}, {4.63, 4.38}, {3.33, 4.38}, {3.33, 5.25},
        {2.9, 5.25}, {2.9, 6}, {0.86, 6}, {0.86, 4.38}, {0, 4.38},
    };
    static const CGPoint lPoints[] = {
        {0, 0}, {2.02, 0}, {2.02, 3.95}, {5, 3.95}, {5, 6}, {0, 6},
    };

    CGPathRef wPath = WitchCreatePolygon(wPoints, sizeof(wPoints) / sizeof(wPoints[0]));
    CGPathRef lPath = WitchCreatePolygon(lPoints, sizeof(lPoints) / sizeof(lPoints[0]));

    _wGroup = [self makeGroupWithPath:wPath fill:wColor glyphs:@"itch" textX:9 textWidth:20];
    _lGroup = [self makeGroupWithPath:lPath fill:lColor glyphs:@"auncher" textX:6 textWidth:44];
    CGPathRelease(wPath);
    CGPathRelease(lPath);

    [_stage addSublayer:_wGroup];
    [_stage addSublayer:_lGroup];

    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"";
    _versionLabel = [[UILabel alloc] init];
    _versionLabel.text = version.length > 0 ? [NSString stringWithFormat:@"v%@", version] : @"";
    _versionLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _versionLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    _versionLabel.textAlignment = NSTextAlignmentCenter;
    _versionLabel.alpha = 0;
    [self addSubview:_versionLabel];

    [self renderAtTime:0];

    return self;
}

- (CALayer *)makeGroupWithPath:(CGPathRef)path
                          fill:(UIColor *)fill
                        glyphs:(NSString *)glyphs
                         textX:(CGFloat)textX
                     textWidth:(CGFloat)textWidth {
    CALayer *group = [CALayer layer];
    group.anchorPoint = CGPointZero;
    group.bounds = CGRectMake(0, 0, textX + textWidth, 6);
    group.position = CGPointMake(0, -3);

    CAShapeLayer *shape = [CAShapeLayer layer];
    shape.path = path;
    shape.fillColor = fill.CGColor;
    shape.frame = group.bounds;
    [group addSublayer:shape];

    CALayer *text = [CALayer layer];
    text.anchorPoint = CGPointZero;
    text.bounds = CGRectMake(0, 0, textWidth, 6);
    text.position = CGPointMake(textX, 0);
    [group addSublayer:text];

    NSDictionary<NSString *, id> *table = WitchGlyphTable();
    CGFloat x = 0;
    for (NSUInteger i = 0; i < glyphs.length; i++) {
        NSString *ch = [glyphs substringWithRange:NSMakeRange(i, 1)];
        NSDictionary *glyph = table[ch];
        if (!glyph) continue;
        for (NSArray *r in glyph[@"rects"]) {
            CALayer *rect = [CALayer layer];
            rect.frame = CGRectMake(x + [r[0] doubleValue],
                                    [r[1] doubleValue],
                                    [r[2] doubleValue],
                                    [r[3] doubleValue]);
            rect.backgroundColor = fill.CGColor;
            [text addSublayer:rect];
        }
        x += [glyph[@"w"] doubleValue] + 1.0;
    }

    CALayer *mask = [CALayer layer];
    mask.backgroundColor = UIColor.blackColor.CGColor;
    mask.frame = CGRectMake(0, -1, 0, 8);
    text.mask = mask;

    if (textX == 9) {
        _wMask = mask;
    } else {
        _lMask = mask;
    }
    return group;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale = MIN(CGRectGetWidth(self.bounds) / 96.0, CGRectGetHeight(self.bounds) / 32.0);
    if (scale <= 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.stage.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    self.stage.transform = CATransform3DMakeScale(scale, scale, 1);
    [CATransaction commit];

    CGSize versionSize = [self.versionLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat wordmarkBottom = CGRectGetMidY(self.bounds) + 3.0 * scale;
    CGFloat gap = MAX(10.0, 1.5 * scale);
    CGFloat centerY = wordmarkBottom + gap + versionSize.height / 2.0;
    self.versionLabel.bounds = CGRectMake(0, 0, versionSize.width + 8, versionSize.height);
    self.versionLabel.center = CGPointMake(CGRectGetMidX(self.bounds), centerY);
}

- (void)revealVersionLabel {
    if (self.versionLabel.alpha >= 1.0) return;
    [UIView animateWithDuration:0.25
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        self.versionLabel.alpha = 1.0;
    } completion:nil];
}

- (void)renderAtTime:(CFTimeInterval)t {
    double move = WitchInOutQuart(WitchClamp01((t - kWitchIntroHold) / kWitchIntroMove));
    double reveal = WitchOutQuart(WitchClamp01((t - kWitchIntroReveal) / kWitchIntroRevealDuration));

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.wGroup.position = CGPointMake(-6.815 + (-41.0 + 6.815) * move, -3);
    self.lGroup.position = CGPointMake(1.8 + (-9.0 - 1.8) * move, -3);
    self.wMask.frame = CGRectMake(0, -1, 20.0 * reveal, 8);
    self.lMask.frame = CGRectMake(0, -1, 44.0 * reveal, 8);
    [CATransaction commit];
}

- (void)start {
    if (self.displayLink || self.animationFinished) return;
    self.startTimestamp = 0;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)tick:(CADisplayLink *)link {
    if (self.startTimestamp == 0) {
        self.startTimestamp = link.timestamp;
    }
    CFTimeInterval t = link.timestamp - self.startTimestamp;
    if (t >= kWitchIntroTotal) {
        [self renderAtTime:kWitchIntroTotal];
        [self finishAnimation];
        return;
    }
    [self renderAtTime:t];
}

- (void)finishImmediately {
    if (self.animationFinished) return;
    [self renderAtTime:kWitchIntroTotal];
    [self finishAnimation];
}

- (void)finishAnimation {
    [self.displayLink invalidate];
    self.displayLink = nil;
    if (self.animationFinished) return;
    self.animationFinished = YES;
    if (self.onAnimationFinished) self.onAnimationFinished();
}

@end

@interface WitchIntroViewController ()
@property (nonatomic) WitchIntroAnimationView *animationView;
@property (nonatomic) BOOL started;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL animationDone;
@property (nonatomic) BOOL loadingDone;
@property (nonatomic) BOOL versionRevealed;
@property (nonatomic) BOOL finishScheduled;
@property (nonatomic) NSInteger totalLoads;
@property (nonatomic) NSInteger completedLoads;
@end

@implementation WitchIntroViewController

+ (NSString *)currentVersion {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"";
}

+ (BOOL)shouldShowIntro {
    NSString *version = [self currentVersion];
    if (version.length == 0) return NO;
    NSString *seen = getPrefObject(@"witch.intro_version");
    return ![seen isKindOfClass:[NSString class]] || ![(NSString *)seen isEqualToString:version];
}

+ (void)markIntroShown {
    NSString *version = [self currentVersion];
    if (version.length > 0) {
        setPrefObject(@"witch.intro_version", version);
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.animationView = [[WitchIntroAnimationView alloc] initWithFrame:self.view.bounds];
    self.animationView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.animationView];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(skipTapped)];
    [self.view addGestureRecognizer:tap];

    __weak typeof(self) weakSelf = self;
    self.animationView.onAnimationFinished = ^{
        [weakSelf animationDidFinish];
    };
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.started) return;
    self.started = YES;
    [self beginLoading];
    [self.animationView start];
}

- (void)beginLoading {
    BOOL needsLegal = !WitchLegalService.shared.accepted;
    self.totalLoads = needsLegal ? 2 : 1;
    self.completedLoads = 0;

    __weak typeof(self) weakSelf = self;
    if (needsLegal) {
        [WitchLegalService.shared loadDocumentsWithCompletion:^{
            [weakSelf loadTaskDidComplete];
        }];
    }
    [WitchChangelogService.shared loadForCurrentVersionWithCompletion:^(NSString *markdown) {
        [weakSelf loadTaskDidComplete];
    }];
}

- (void)loadTaskDidComplete {
    if (self.loadingDone) return;
    self.completedLoads += 1;
    if (self.completedLoads >= self.totalLoads) {
        self.loadingDone = YES;
        [self revealVersionIfReady];
    }
}

- (void)animationDidFinish {
    self.animationDone = YES;
    [self revealVersionIfReady];
}

- (void)revealVersionIfReady {
    if (self.finished || !self.animationDone || !self.loadingDone || self.versionRevealed) return;
    self.versionRevealed = YES;
    [self.animationView revealVersionLabel];
    [self scheduleFinish];
}

- (void)scheduleFinish {
    if (self.finished || self.finishScheduled) return;
    self.finishScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kWitchIntroReadyHold * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf finishIntro];
    });
}

- (void)skipTapped {
    [self.animationView finishImmediately];
}

- (void)finishIntro {
    if (self.finished) return;
    self.finished = YES;
    if (self.completion) self.completion();
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation {
    return UIStatusBarAnimationFade;
}

@end

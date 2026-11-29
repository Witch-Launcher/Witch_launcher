#import "TapIndicatorView.h"
#import "LauncherPreferences.h"

static const CGFloat kTapMarkerCanvasSize = 56.0;

@interface TapMarkerView : UIView
@property (nonatomic, copy) NSString *styleIdentifier;
- (instancetype)initWithStyleIdentifier:(NSString *)styleIdentifier;
- (void)playAppearAnimation;
- (void)playDisappearAnimation;
@end

@implementation TapMarkerView {
    CALayer *_dotLayer;
    CAShapeLayer *_ringLayer;
    CAShapeLayer *_crosshairLayer;
}

- (instancetype)initWithStyleIdentifier:(NSString *)styleIdentifier {
    self = [super initWithFrame:CGRectMake(0, 0, kTapMarkerCanvasSize, kTapMarkerCanvasSize)];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.layer.masksToBounds = NO;

        _dotLayer = [CALayer layer];
        _dotLayer.backgroundColor = UIColor.whiteColor.CGColor;
        _dotLayer.borderColor = [UIColor colorWithWhite:0 alpha:0.28].CGColor;
        _dotLayer.borderWidth = 0.5;
        _dotLayer.shadowColor = UIColor.blackColor.CGColor;
        _dotLayer.shadowOpacity = 0.35;
        _dotLayer.shadowRadius = 2.0;
        _dotLayer.shadowOffset = CGSizeMake(0, 1);
        [self.layer addSublayer:_dotLayer];

        _ringLayer = [CAShapeLayer layer];
        _ringLayer.frame = self.bounds;
        _ringLayer.fillColor = UIColor.clearColor.CGColor;
        _ringLayer.strokeColor = UIColor.whiteColor.CGColor;
        _ringLayer.lineWidth = 2.5;
        _ringLayer.shadowColor = UIColor.blackColor.CGColor;
        _ringLayer.shadowOpacity = 0.35;
        _ringLayer.shadowRadius = 2.0;
        _ringLayer.shadowOffset = CGSizeZero;
        [self.layer addSublayer:_ringLayer];

        _crosshairLayer = [CAShapeLayer layer];
        _crosshairLayer.frame = self.bounds;
        _crosshairLayer.fillColor = UIColor.clearColor.CGColor;
        _crosshairLayer.strokeColor = UIColor.whiteColor.CGColor;
        _crosshairLayer.lineWidth = 2.0;
        _crosshairLayer.lineCap = kCALineCapRound;
        _crosshairLayer.shadowColor = UIColor.blackColor.CGColor;
        _crosshairLayer.shadowOpacity = 0.4;
        _crosshairLayer.shadowRadius = 2.0;
        _crosshairLayer.shadowOffset = CGSizeZero;
        [self.layer addSublayer:_crosshairLayer];

        _styleIdentifier = [[TapIndicatorView normalizedStyleIdentifier:styleIdentifier] copy];
        [self applyStyle];
    }
    return self;
}

- (void)setStyleIdentifier:(NSString *)styleIdentifier {
    NSString *normalized = [TapIndicatorView normalizedStyleIdentifier:styleIdentifier];
    if ([_styleIdentifier isEqualToString:normalized]) return;
    _styleIdentifier = [normalized copy];
    [self applyStyle];
}

- (void)applyStyle {
    [_ringLayer removeAnimationForKey:@"ripple"];
    _dotLayer.hidden = YES;
    _ringLayer.hidden = YES;
    _crosshairLayer.hidden = YES;

    _dotLayer.transform = CATransform3DIdentity;
    _dotLayer.borderWidth = 0.5;
    _dotLayer.shadowColor = UIColor.blackColor.CGColor;
    _dotLayer.shadowOpacity = 0.35;
    _dotLayer.shadowRadius = 2.0;
    _dotLayer.shadowOffset = CGSizeMake(0, 1);
    _ringLayer.opacity = 1.0;

    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    if ([self.styleIdentifier isEqualToString:@"ring"]) {
        _ringLayer.hidden = NO;
        _ringLayer.path = [UIBezierPath bezierPathWithArcCenter:center radius:13
                                                      startAngle:0 endAngle:M_PI * 2 clockwise:YES].CGPath;
        _ringLayer.lineWidth = 2.5;
    } else if ([self.styleIdentifier isEqualToString:@"crosshair"]) {
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(center.x - 13, center.y)];
        [path addLineToPoint:CGPointMake(center.x + 13, center.y)];
        [path moveToPoint:CGPointMake(center.x, center.y - 13)];
        [path addLineToPoint:CGPointMake(center.x, center.y + 13)];
        _crosshairLayer.hidden = NO;
        _crosshairLayer.path = path.CGPath;

        _dotLayer.hidden = NO;
        _dotLayer.frame = CGRectMake(center.x - 3, center.y - 3, 6, 6);
        _dotLayer.cornerRadius = 3;
    } else if ([self.styleIdentifier isEqualToString:@"ripple"]) {
        _dotLayer.hidden = NO;
        _dotLayer.frame = CGRectMake(center.x - 5, center.y - 5, 10, 10);
        _dotLayer.cornerRadius = 5;

        _ringLayer.hidden = NO;
        _ringLayer.path = [UIBezierPath bezierPathWithArcCenter:center radius:9
                                                      startAngle:0 endAngle:M_PI * 2 clockwise:YES].CGPath;
        _ringLayer.lineWidth = 2.0;
        [self startRippleAnimation];
    } else if ([self.styleIdentifier isEqualToString:@"glow"]) {
        _dotLayer.hidden = NO;
        _dotLayer.frame = CGRectMake(center.x - 7, center.y - 7, 14, 14);
        _dotLayer.cornerRadius = 7;
        _dotLayer.shadowColor = UIColor.whiteColor.CGColor;
        _dotLayer.shadowOpacity = 0.95;
        _dotLayer.shadowRadius = 11.0;
        _dotLayer.shadowOffset = CGSizeZero;
    } else {
        _dotLayer.hidden = NO;
        _dotLayer.frame = CGRectMake(center.x - 11, center.y - 11, 22, 22);
        _dotLayer.cornerRadius = 11;
    }
}

- (void)startRippleAnimation {
    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @0.55;
    scale.toValue = @2.1;

    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.85;
    fade.toValue = @0.0;

    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[scale, fade];
    group.duration = 1.0;
    group.repeatCount = HUGE_VALF;
    group.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_ringLayer addAnimation:group forKey:@"ripple"];
}

- (void)playAppearAnimation {
    self.alpha = 0;
    self.transform = CGAffineTransformMakeScale(0.7, 0.7);
    [UIView animateWithDuration:0.12 delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.alpha = 1;
        self.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)playDisappearAnimation {
    [UIView animateWithDuration:0.18 delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.alpha = 0;
        self.transform = CGAffineTransformMakeScale(1.15, 1.15);
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

@end

@implementation TapIndicatorView {
    NSMapTable<UITouch *, TapMarkerView *> *_markers;
}

+ (NSArray<NSString *> *)styleIdentifiers {
    return @[@"dot", @"ring", @"crosshair", @"ripple", @"glow"];
}

+ (NSString *)normalizedStyleIdentifier:(NSString *)style {
    if (![style isKindOfClass:NSString.class] || style.length == 0) return @"dot";
    return [[self styleIdentifiers] containsObject:style] ? style : @"dot";
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.layer.masksToBounds = NO;
        _styleIdentifier = @"dot";
        _markers = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                        valueOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPersonality];
    }
    return self;
}

- (void)setStyleIdentifier:(NSString *)styleIdentifier {
    NSString *normalized = [[self class] normalizedStyleIdentifier:styleIdentifier];
    if ([_styleIdentifier isEqualToString:normalized]) return;
    _styleIdentifier = [normalized copy];
    for (TapMarkerView *marker in _markers.objectEnumerator) {
        marker.styleIdentifier = _styleIdentifier;
    }
}

- (void)beginTouch:(UITouch *)touch atPoint:(CGPoint)point {
    if (!touch) return;
    TapMarkerView *marker = [_markers objectForKey:touch];
    if (marker) {
        marker.center = point;
        return;
    }
    marker = [[TapMarkerView alloc] initWithStyleIdentifier:self.styleIdentifier];
    marker.center = point;
    [self addSubview:marker];
    [_markers setObject:marker forKey:touch];
    [marker playAppearAnimation];
    [self.superview bringSubviewToFront:self];
}

- (void)moveTouch:(UITouch *)touch toPoint:(CGPoint)point {
    TapMarkerView *marker = [_markers objectForKey:touch];
    if (!marker) return;
    marker.center = point;
}

- (void)endTouch:(UITouch *)touch atPoint:(CGPoint)point {
    TapMarkerView *marker = [_markers objectForKey:touch];
    if (!marker) return;
    marker.center = point;
    [_markers removeObjectForKey:touch];
    [marker playDisappearAnimation];
}

- (void)cancelTouch:(UITouch *)touch {
    TapMarkerView *marker = [_markers objectForKey:touch];
    if (!marker) return;
    [_markers removeObjectForKey:touch];
    [marker playDisappearAnimation];
}

- (void)endAllTouches {
    NSArray<TapMarkerView *> *markers = _markers.objectEnumerator.allObjects;
    [_markers removeAllObjects];
    for (TapMarkerView *marker in markers) {
        [marker playDisappearAnimation];
    }
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (!newWindow) {
        [self endAllTouches];
    }
}

@end

@interface TapObserverGestureRecognizer () <UIGestureRecognizerDelegate>
@end

static BOOL TapShouldTrackTouch(UITouch *touch) {
    return touch.type != UITouchTypeIndirectPointer;
}

@implementation TapObserverGestureRecognizer

- (instancetype)initWithTarget:(id)target action:(SEL)action {
    self = [super initWithTarget:target action:action];
    if (self) {
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
        self.allowedTouchTypes = @[@(UITouchTypeDirect), @(UITouchTypeStylus)];
        self.requiresExclusiveTouchType = NO;
        self.delegate = self;
    }
    return self;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (!self.overlay || !getPrefBool(@"control.show_taps")) return;
    self.overlay.styleIdentifier = getPrefObject(@"control.show_taps_style");
    for (UITouch *touch in touches) {
        if (!TapShouldTrackTouch(touch)) continue;
        [self.overlay beginTouch:touch atPoint:[touch locationInView:self.overlay]];
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (!self.overlay) return;
    for (UITouch *touch in touches) {
        if (!TapShouldTrackTouch(touch)) continue;
        [self.overlay moveTouch:touch toPoint:[touch locationInView:self.overlay]];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    if (!self.overlay) return;
    for (UITouch *touch in touches) {
        if (!TapShouldTrackTouch(touch)) continue;
        [self.overlay endTouch:touch atPoint:[touch locationInView:self.overlay]];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (!self.overlay) return;
    for (UITouch *touch in touches) {
        if (!TapShouldTrackTouch(touch)) continue;
        [self.overlay cancelTouch:touch];
    }
}

@end

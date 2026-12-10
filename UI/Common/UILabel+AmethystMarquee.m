#import "UILabel+AmethystMarquee.h"
#import "LauncherPreferences.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <math.h>

NSNotificationName const AmethystMarqueeSettingDidChangeNotification = @"AmethystMarqueeSettingDidChangeNotification";

static const CGFloat kMarqueePointsPerSecond = 34.0;
// Blank space between two passes of the text. Keep it short so the repeat is
// easy to follow instead of leaving the label empty for several seconds.
static const CGFloat kMarqueeLoopGap = 40.0;
static const NSTimeInterval kMarqueeStartPause = 0.9;

#pragma mark - Per-label state

@interface AmethystMarqueeState : NSObject
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL measurementValid;
@property (nonatomic) CGFloat textWidth;
@property (nonatomic) CGFloat textHeight;
@property (nonatomic) CGFloat offset;
@property (nonatomic) NSTimeInterval pausedUntil;
@end

@implementation AmethystMarqueeState
@end

static void *kAmethystMarqueeStateKey = &kAmethystMarqueeStateKey;

#pragma mark - Private UILabel hooks

@interface UILabel (AmethystMarqueePrivate)
- (AmethystMarqueeState *)am_state;
- (AmethystMarqueeState *)am_existingState;
- (void)am_evaluateMarquee;
- (void)am_stopMarquee;
- (void)am_textDidChange;
- (CGFloat)am_availableTextWidth;
- (CGSize)am_naturalTextSize;
- (CGSize)am_renderTextSize;
- (BOOL)am_hasTextAttachment;
@end

#pragma mark - Driver

@interface AmethystMarqueeDriver : NSObject
@property (nonatomic, readonly) NSHashTable<UILabel *> *activeLabels;
@property (nonatomic, readonly) NSHashTable<UILabel *> *knownLabels;
+ (instancetype)shared;
- (void)trackLabel:(UILabel *)label;
- (void)activateLabel:(UILabel *)label;
- (void)deactivateLabel:(UILabel *)label;
- (void)reevaluateAllLabels;
@end

@implementation AmethystMarqueeDriver {
    CADisplayLink *_displayLink;
    CFTimeInterval _lastTick;
}

+ (instancetype)shared {
    static AmethystMarqueeDriver *driver;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        driver = [[AmethystMarqueeDriver alloc] init];
    });
    return driver;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeLabels = [NSHashTable weakObjectsHashTable];
        _knownLabels = [NSHashTable weakObjectsHashTable];
    }
    return self;
}

- (void)trackLabel:(UILabel *)label {
    if (label) [self.knownLabels addObject:label];
}

- (void)activateLabel:(UILabel *)label {
    if (!label) return;
    [self.knownLabels addObject:label];
    [self.activeLabels addObject:label];
    [self startIfNeeded];
}

- (void)deactivateLabel:(UILabel *)label {
    if (!label) return;
    [self.activeLabels removeObject:label];
    if (self.activeLabels.count == 0) [self stop];
}

- (void)reevaluateAllLabels {
    for (UILabel *label in self.knownLabels.allObjects) {
        [label am_evaluateMarquee];
    }
}

- (void)startIfNeeded {
    if (_displayLink) return;
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    _displayLink.preferredFramesPerSecond = 30;
    _lastTick = 0;
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stop {
    [_displayLink invalidate];
    _displayLink = nil;
    _lastTick = 0;
}

- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval delta = (_lastTick > 0) ? MIN(MAX(now - _lastTick, 0.0), 0.12) : 0.0;
    _lastTick = now;

    for (UILabel *label in self.activeLabels.allObjects) {
        AmethystMarqueeState *state = [label am_existingState];
        if (!state.active || label.window == nil || label.hidden || label.alpha <= 0.01) {
            [label am_stopMarquee];
            continue;
        }
        if (now < state.pausedUntil) continue;

        CGFloat period = state.textWidth + kMarqueeLoopGap;
        if (period <= 0.5) {
            [label am_stopMarquee];
            continue;
        }

        state.offset += kMarqueePointsPerSecond * delta;
        if (state.offset >= period) {
            state.offset = fmod(state.offset, period);
        }
        [label setNeedsDisplay];
    }

    if (self.activeLabels.count == 0) [self stop];
}

@end

#pragma mark - Swizzled selector declarations

@interface UILabel (AmethystMarqueeSwizzle)
- (void)am_layoutSubviews;
- (void)am_drawTextInRect:(CGRect)rect;
- (void)am_setText:(NSString *)text;
- (void)am_setAttributedText:(NSAttributedString *)attributedText;
- (void)am_setFont:(UIFont *)font;
- (void)am_setNumberOfLines:(NSInteger)numberOfLines;
- (void)am_setAdjustsFontSizeToFitWidth:(BOOL)adjustsFontSizeToFitWidth;
- (void)am_setHidden:(BOOL)hidden;
- (void)am_setAlpha:(CGFloat)alpha;
- (void)am_didMoveToWindow;
@end

static void AmethystSwapMethods(Class cls, SEL original, SEL replacement) {
    Method originalMethod = class_getInstanceMethod(cls, original);
    Method replacementMethod = class_getInstanceMethod(cls, replacement);
    if (!originalMethod || !replacementMethod) {
        return;
    }
    // layoutSubviews, didMoveToWindow, setHidden: and setAlpha: are inherited
    // from UIView. Exchanging the inherited Method in place rewrites UIView's
    // method table, so every view (UITransitionView, UIButton, ...) starts
    // running the UILabel replacement and crashes on the am_* selector.
    // Install a class-local copy on UILabel first, then swap that copy.
    if (class_addMethod(cls, original,
                        method_getImplementation(replacementMethod),
                        method_getTypeEncoding(replacementMethod))) {
        class_replaceMethod(cls, replacement,
                            method_getImplementation(originalMethod),
                            method_getTypeEncoding(originalMethod));
    } else {
        method_exchangeImplementations(originalMethod, replacementMethod);
    }
}

static BOOL AmethystMarqueeSettingEnabled(void) {
    @try {
        id value = getPrefObject(@"general.marquee_enabled");
        if (value) return [value boolValue];
    } @catch (__unused NSException *exception) {
    }
    NSNumber *stored = [[NSUserDefaults standardUserDefaults] objectForKey:@"general.marquee_enabled"];
    return stored ? stored.boolValue : NO;
}

@implementation UILabel (AmethystMarquee)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = [UILabel class];
        AmethystSwapMethods(cls, @selector(layoutSubviews), @selector(am_layoutSubviews));
        AmethystSwapMethods(cls, @selector(drawTextInRect:), @selector(am_drawTextInRect:));
        AmethystSwapMethods(cls, @selector(setText:), @selector(am_setText:));
        AmethystSwapMethods(cls, @selector(setAttributedText:), @selector(am_setAttributedText:));
        AmethystSwapMethods(cls, @selector(setFont:), @selector(am_setFont:));
        AmethystSwapMethods(cls, @selector(setNumberOfLines:), @selector(am_setNumberOfLines:));
        AmethystSwapMethods(cls, @selector(setAdjustsFontSizeToFitWidth:), @selector(am_setAdjustsFontSizeToFitWidth:));
        AmethystSwapMethods(cls, @selector(setHidden:), @selector(am_setHidden:));
        AmethystSwapMethods(cls, @selector(setAlpha:), @selector(am_setAlpha:));
        AmethystSwapMethods(cls, @selector(didMoveToWindow), @selector(am_didMoveToWindow));

        static id observer;
        observer = [[NSNotificationCenter defaultCenter] addObserverForName:AmethystMarqueeSettingDidChangeNotification
                                                                     object:nil
                                                                      queue:[NSOperationQueue mainQueue]
                                                                 usingBlock:^(__unused NSNotification *note) {
            [[AmethystMarqueeDriver shared] reevaluateAllLabels];
        }];
    });
}

+ (BOOL)amethyst_marqueeEnabled {
    return AmethystMarqueeSettingEnabled();
}

@end

#pragma mark - Evaluation and drawing

@implementation UILabel (AmethystMarqueePrivate)

- (AmethystMarqueeState *)am_existingState {
    return objc_getAssociatedObject(self, kAmethystMarqueeStateKey);
}

- (AmethystMarqueeState *)am_state {
    AmethystMarqueeState *state = [self am_existingState];
    if (!state) {
        state = [[AmethystMarqueeState alloc] init];
        objc_setAssociatedObject(self, kAmethystMarqueeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

- (void)am_textDidChange {
    AmethystMarqueeState *state = [self am_existingState];
    if (!state) return;
    state.measurementValid = NO;
    state.textWidth = 0;
    state.textHeight = 0;
    state.offset = 0;
    state.pausedUntil = CACurrentMediaTime() + kMarqueeStartPause;
}

- (BOOL)am_hasTextAttachment {
    NSAttributedString *attributed = self.attributedText;
    if (attributed.length == 0) return NO;
    __block BOOL found = NO;
    [attributed enumerateAttribute:NSAttachmentAttributeName
                           inRange:NSMakeRange(0, attributed.length)
                           options:0
                        usingBlock:^(id value, NSRange range, BOOL *stop) {
        if (value) {
            found = YES;
            *stop = YES;
        }
    }];
    return found;
}

- (CGFloat)am_availableTextWidth {
    CGRect rect = [self textRectForBounds:self.bounds limitedToNumberOfLines:1];
    CGFloat width = CGRectGetWidth(rect);
    return width > 0.5 ? width : CGRectGetWidth(self.bounds);
}

- (CGSize)am_naturalTextSize {
    // Ask UILabel for the space its text needs when width is not constrained.
    // This honours attributed text, kerning, tightening, line height and any
    // label subclass sizing, so it matches what the label considers truncation
    // instead of relying on a rough string measurement.
    CGSize size = [self sizeThatFits:CGSizeMake(1.0e7, 1.0e7)];
    if (size.width > 0.5 && size.height > 0.5) {
        return size;
    }

    // Fallback for subclasses that do not answer sizeThatFits:.
    NSAttributedString *attributed = self.attributedText;
    if (attributed.length > 0) {
        CGRect rect = [attributed boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                               options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                               context:nil];
        return rect.size;
    }
    UIFont *font = self.font ?: [UIFont systemFontOfSize:17.0];
    CGRect rect = [self.text boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                          options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                       attributes:@{NSFontAttributeName: font}
                                          context:nil];
    return CGSizeMake(rect.size.width, MAX(rect.size.height, font.lineHeight));
}

- (CGSize)am_renderTextSize {
    AmethystMarqueeState *state = [self am_existingState];
    if (state.measurementValid && state.textWidth > 0 && state.textHeight > 0) {
        return CGSizeMake(state.textWidth, state.textHeight);
    }
    return [self am_naturalTextSize];
}

- (void)am_evaluateMarquee {
    if (![NSThread isMainThread]) return;
    AmethystMarqueeDriver *driver = [AmethystMarqueeDriver shared];
    [driver trackLabel:self];

    BOOL canScroll = [UILabel amethyst_marqueeEnabled] &&
                     !self.hidden &&
                     self.alpha > 0.01 &&
                     self.window != nil &&
                     self.numberOfLines == 1 &&
                     !self.adjustsFontSizeToFitWidth &&
                     CGRectGetWidth(self.bounds) > 1.0;
    if (!canScroll) {
        [self am_stopMarquee];
        return;
    }

    BOOL hasText = self.text.length > 0 || self.attributedText.length > 0;
    if (!hasText || [self am_hasTextAttachment]) {
        [self am_stopMarquee];
        return;
    }

    NSString *plainText = self.text ?: self.attributedText.string;
    if ([[plainText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length] == 0) {
        [self am_stopMarquee];
        return;
    }

    CGFloat available = [self am_availableTextWidth];
    if (available <= 1.0) {
        [self am_stopMarquee];
        return;
    }

    CGSize naturalSize = [self am_naturalTextSize];
    if (naturalSize.width <= available + 1.0) {
        [self am_stopMarquee];
        return;
    }

    AmethystMarqueeState *state = [self am_state];
    state.textWidth = naturalSize.width;
    state.textHeight = naturalSize.height;
    state.measurementValid = YES;

    CGFloat period = naturalSize.width + kMarqueeLoopGap;
    if (state.offset >= period) {
        state.offset = fmod(state.offset, period);
    }
    if (!state.active) {
        state.active = YES;
        state.offset = 0;
        state.pausedUntil = CACurrentMediaTime() + kMarqueeStartPause;
        [self setNeedsDisplay];
    }
    [driver activateLabel:self];
}

- (void)am_stopMarquee {
    AmethystMarqueeState *state = [self am_existingState];
    if (!state) return;
    BOOL wasActive = state.active;
    state.active = NO;
    state.offset = 0;
    [[AmethystMarqueeDriver shared] deactivateLabel:self];
    if (wasActive) [self setNeedsDisplay];
}

@end

#pragma mark - Swizzled implementations

@implementation UILabel (AmethystMarqueeSwizzle)

- (void)am_layoutSubviews {
    [self am_layoutSubviews];
    [self am_evaluateMarquee];
}

- (void)am_setText:(NSString *)text {
    [self am_setText:text];
    [self am_textDidChange];
    [self am_evaluateMarquee];
    [self setNeedsDisplay];
}

- (void)am_setAttributedText:(NSAttributedString *)attributedText {
    [self am_setAttributedText:attributedText];
    [self am_textDidChange];
    [self am_evaluateMarquee];
    [self setNeedsDisplay];
}

- (void)am_setFont:(UIFont *)font {
    [self am_setFont:font];
    [self am_textDidChange];
    [self am_evaluateMarquee];
}

- (void)am_setNumberOfLines:(NSInteger)numberOfLines {
    [self am_setNumberOfLines:numberOfLines];
    [self am_evaluateMarquee];
}

- (void)am_setAdjustsFontSizeToFitWidth:(BOOL)adjustsFontSizeToFitWidth {
    [self am_setAdjustsFontSizeToFitWidth:adjustsFontSizeToFitWidth];
    [self am_evaluateMarquee];
}

- (void)am_setHidden:(BOOL)hidden {
    [self am_setHidden:hidden];
    [self am_evaluateMarquee];
}

- (void)am_setAlpha:(CGFloat)alpha {
    [self am_setAlpha:alpha];
    [self am_evaluateMarquee];
}

- (void)am_didMoveToWindow {
    [self am_didMoveToWindow];
    [self am_evaluateMarquee];
}

- (void)am_drawTextInRect:(CGRect)rect {
    AmethystMarqueeState *state = [self am_existingState];
    if (!state.active) {
        [self am_drawTextInRect:rect];
        return;
    }

    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) {
        [self am_drawTextInRect:rect];
        return;
    }

    CGSize textSize = [self am_renderTextSize];
    if (textSize.width <= 0 || rect.size.height <= 0) {
        [self am_drawTextInRect:rect];
        return;
    }

    BOOL rightToLeft = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = rightToLeft ? NSTextAlignmentRight : NSTextAlignmentLeft;
    paragraph.lineBreakMode = NSLineBreakByClipping;

    CGFloat textWidth = MAX(textSize.width, state.textWidth) + 1.0;
    CGFloat period = state.textWidth + kMarqueeLoopGap;
    CGFloat direction = rightToLeft ? -1.0 : 1.0;
    CGFloat originX = rightToLeft
        ? CGRectGetMaxX(self.bounds) - textWidth + state.offset
        : CGRectGetMinX(rect) - state.offset;
    CGFloat originY = CGRectGetMidY(rect) - textSize.height / 2.0;

    NSMutableAttributedString *attributed = nil;
    if (self.attributedText.length > 0) {
        attributed = [self.attributedText mutableCopy];
        [attributed addAttribute:NSParagraphStyleAttributeName value:paragraph range:NSMakeRange(0, attributed.length)];
    }
    NSMutableDictionary *attributes = nil;
    if (!attributed) {
        UIColor *textColor = (self.highlighted && self.highlightedTextColor) ? self.highlightedTextColor : self.textColor;
        if (!textColor) textColor = [UIColor labelColor];

        attributes = [NSMutableDictionary dictionary];
        attributes[NSFontAttributeName] = self.font ?: [UIFont systemFontOfSize:17.0];
        attributes[NSForegroundColorAttributeName] = textColor;
        attributes[NSParagraphStyleAttributeName] = paragraph;
        if (self.shadowColor) {
            NSShadow *shadow = [[NSShadow alloc] init];
            shadow.shadowColor = self.shadowColor;
            shadow.shadowOffset = self.shadowOffset;
            attributes[NSShadowAttributeName] = shadow;
        }
    }

    CGContextSaveGState(context);
    CGContextClipToRect(context, self.bounds);

    // Draw two copies separated by a long gap so the end of the text is
    // followed seamlessly by its beginning when the loop wraps.
    for (NSInteger copy = 0; copy < 2; copy++) {
        CGFloat x = originX + direction * period * copy;
        CGRect drawRect = CGRectMake(x, originY, textWidth, textSize.height);
        if (CGRectGetMaxX(drawRect) <= CGRectGetMinX(self.bounds) ||
            CGRectGetMinX(drawRect) >= CGRectGetMaxX(self.bounds)) {
            continue;
        }
        if (attributed) {
            [attributed drawInRect:drawRect];
        } else {
            [self.text drawWithRect:drawRect
                            options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                         attributes:attributes
                            context:nil];
        }
    }

    CGContextRestoreGState(context);
}

@end

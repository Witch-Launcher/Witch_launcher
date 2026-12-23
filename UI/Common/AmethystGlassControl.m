#import "AmethystGlassControl.h"
#import "UIView+LiquidGlass.h"
#import <LiquidGlassKit/LiquidGlassKit-Swift.h>

@implementation AmethystSwitch {
    LiquidGlassSwitch *_glass;
    BOOL _active;
    BOOL _lastUseCPU;
    BOOL _updatingNativeOn;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) [self lg_commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) [self lg_commonInit];
    return self;
}

- (void)lg_commonInit {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(lg_updateGlassMode)
                                                 name:LiquidGlassDidChangeNotification
                                               object:nil];
    [self lg_updateGlassMode];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)lg_updateGlassMode {
    BOOL shouldUseGlass = [UIView lg_isFallbackGlassActive];
    BOOL useCPU = [UIView lg_usesCPURenderer];
    if (_glass && useCPU != _lastUseCPU) {
        [_glass removeFromSuperview];
        _glass = nil;
    }
    if (shouldUseGlass == _active && (!shouldUseGlass || _glass)) {
        _lastUseCPU = useCPU;
        return;
    }

    _active = shouldUseGlass;
    _lastUseCPU = useCPU;
    if (shouldUseGlass) {
        if (!_glass) {
            _glass = [[LiquidGlassSwitch alloc] init];
            [_glass addTarget:self
                       action:@selector(lg_glassValueChanged:)
             forControlEvents:UIControlEventValueChanged];
            [self addSubview:_glass];
        }
        _glass.hidden = NO;
        _glass.userInteractionEnabled = YES;
        [self lg_syncGlass];
        [self bringSubviewToFront:_glass];
    } else {
        _glass.hidden = YES;
        _glass.userInteractionEnabled = NO;
    }

    [self lg_updateNativeVisibility];
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)lg_syncGlass {
    if (!_glass) return;
    [_glass setOn:self.isOn animated:NO];
    _glass.onTintColor = self.onTintColor;
    _glass.thumbTintColor = self.thumbTintColor;
    _glass.enabled = self.enabled;
}

- (void)lg_updateNativeVisibility {
    for (UIView *subview in self.subviews) {
        if (subview == _glass) continue;
        subview.hidden = _active;
        subview.userInteractionEnabled = !_active;
    }
}

- (void)lg_glassValueChanged:(LiquidGlassSwitch *)sender {
    [super setOn:sender.isOn animated:NO];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self lg_updateNativeVisibility];
    if (_active && _glass) {
        CGSize size = _glass.intrinsicContentSize;
        _glass.frame = CGRectMake((self.bounds.size.width - size.width) / 2.0,
                                  (self.bounds.size.height - size.height) / 2.0,
                                  size.width,
                                  size.height);
    }
}

- (CGSize)intrinsicContentSize {
    if (_active && _glass) return _glass.intrinsicContentSize;
    return [super intrinsicContentSize];
}

- (void)setOn:(BOOL)on animated:(BOOL)animated {
    if (_updatingNativeOn) return;
    _updatingNativeOn = YES;
    [super setOn:on animated:animated];
    _updatingNativeOn = NO;
    if (_active && _glass) [_glass setOn:on animated:animated];
}

- (void)setOn:(BOOL)on {
    [self setOn:on animated:NO];
}

- (void)setOnTintColor:(UIColor *)onTintColor {
    [super setOnTintColor:onTintColor];
    _glass.onTintColor = onTintColor;
}

- (void)setThumbTintColor:(UIColor *)thumbTintColor {
    [super setThumbTintColor:thumbTintColor];
    _glass.thumbTintColor = thumbTintColor;
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    _glass.enabled = enabled;
}

@end


@implementation AmethystSlider {
    LiquidGlassSlider *_glass;
    BOOL _active;
    BOOL _lastUseCPU;
    BOOL _syncingFromGlass;
    BOOL _syncingToGlass;
    BOOL _updatingNativeValue;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) [self lg_commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) [self lg_commonInit];
    return self;
}

- (void)lg_commonInit {
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(lg_updateGlassMode)
                                                 name:LiquidGlassDidChangeNotification
                                               object:nil];
    [self lg_updateGlassMode];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)lg_updateGlassMode {
    BOOL shouldUseGlass = [UIView lg_isFallbackGlassActive];
    BOOL useCPU = [UIView lg_usesCPURenderer];
    if (_glass && useCPU != _lastUseCPU) {
        [_glass removeFromSuperview];
        _glass = nil;
    }
    if (shouldUseGlass == _active && (!shouldUseGlass || _glass)) {
        _lastUseCPU = useCPU;
        return;
    }

    _active = shouldUseGlass;
    _lastUseCPU = useCPU;
    if (shouldUseGlass) {
        if (!_glass) {
            _glass = [[LiquidGlassSlider alloc] initWithFrame:self.bounds];
            _glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [_glass addTarget:self
                       action:@selector(lg_glassValueChanged:)
             forControlEvents:UIControlEventValueChanged];
            [_glass addTarget:self
                       action:@selector(lg_glassTouchUpInside:)
             forControlEvents:UIControlEventTouchUpInside];
            [_glass addTarget:self
                       action:@selector(lg_glassTouchUpOutside:)
             forControlEvents:UIControlEventTouchUpOutside];
            [_glass addTarget:self
                       action:@selector(lg_glassTouchCancel:)
             forControlEvents:UIControlEventTouchCancel];
            [self addSubview:_glass];
        }
        _glass.hidden = NO;
        _glass.userInteractionEnabled = YES;
        [self lg_syncGlassFromNative];
        [self bringSubviewToFront:_glass];
    } else {
        _glass.hidden = YES;
        _glass.userInteractionEnabled = NO;
    }

    [self lg_updateNativeVisibility];
    [self setNeedsLayout];
}

- (void)lg_syncGlassFromNative {
    if (!_glass) return;
    _syncingToGlass = YES;
    _glass.minimumValue = self.minimumValue;
    _glass.maximumValue = self.maximumValue;
    _glass.minimumTrackTintColor = self.minimumTrackTintColor;
    _glass.maximumTrackTintColor = self.maximumTrackTintColor;
    _glass.thumbTintColor = self.thumbTintColor;
    _glass.isContinuous = self.continuous;
    _glass.enabled = self.enabled;
    _glass.value = self.value;
    _syncingToGlass = NO;
}

- (void)lg_updateNativeVisibility {
    for (UIView *subview in self.subviews) {
        if (subview == _glass) continue;
        subview.hidden = _active;
        subview.userInteractionEnabled = !_active;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self lg_updateNativeVisibility];
    if (_active && _glass) _glass.frame = self.bounds;
}

- (void)lg_setNativeValue:(float)value animated:(BOOL)animated {
    if (_updatingNativeValue) return;
    _updatingNativeValue = YES;
    [super setValue:value animated:animated];
    _updatingNativeValue = NO;
}

- (void)lg_pushValueToGlass:(float)value animated:(BOOL)animated {
    if (!_glass) return;
    _syncingToGlass = YES;
    [_glass setValue:value animated:animated];
    _syncingToGlass = NO;
}

- (void)setValue:(float)value {
    [self lg_setNativeValue:value animated:NO];
    if (!_syncingFromGlass && !_updatingNativeValue) {
        [self lg_pushValueToGlass:value animated:NO];
    }
}

- (void)setValue:(float)value animated:(BOOL)animated {
    [self lg_setNativeValue:value animated:animated];
    if (!_syncingFromGlass && !_updatingNativeValue) {
        [self lg_pushValueToGlass:value animated:animated];
    }
}

- (void)setMinimumValue:(float)minimumValue {
    [super setMinimumValue:minimumValue];
    if (_glass && !_syncingFromGlass) {
        _syncingToGlass = YES;
        _glass.minimumValue = minimumValue;
        _syncingToGlass = NO;
    }
}

- (void)setMaximumValue:(float)maximumValue {
    [super setMaximumValue:maximumValue];
    if (_glass && !_syncingFromGlass) {
        _syncingToGlass = YES;
        _glass.maximumValue = maximumValue;
        _syncingToGlass = NO;
    }
}

- (void)setMinimumTrackTintColor:(UIColor *)minimumTrackTintColor {
    [super setMinimumTrackTintColor:minimumTrackTintColor];
    _glass.minimumTrackTintColor = minimumTrackTintColor;
}

- (void)setMaximumTrackTintColor:(UIColor *)maximumTrackTintColor {
    [super setMaximumTrackTintColor:maximumTrackTintColor];
    _glass.maximumTrackTintColor = maximumTrackTintColor;
}

- (void)setThumbTintColor:(UIColor *)thumbTintColor {
    [super setThumbTintColor:thumbTintColor];
    _glass.thumbTintColor = thumbTintColor;
}

- (void)setContinuous:(BOOL)continuous {
    [super setContinuous:continuous];
    _glass.isContinuous = continuous;
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    _glass.enabled = enabled;
}

- (void)lg_glassValueChanged:(LiquidGlassSlider *)sender {
    if (_syncingToGlass) return;
    _syncingFromGlass = YES;
    [self lg_setNativeValue:sender.value animated:NO];
    _syncingFromGlass = NO;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)lg_glassTouchUpInside:(id)sender {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
}

- (void)lg_glassTouchUpOutside:(id)sender {
    [self sendActionsForControlEvents:UIControlEventTouchUpOutside];
}

- (void)lg_glassTouchCancel:(id)sender {
    [self sendActionsForControlEvents:UIControlEventTouchCancel];
}

@end

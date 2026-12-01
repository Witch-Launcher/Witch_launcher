#import "SurfaceViewController+Widget.h"
#import "LauncherPreferences.h"
#import "ThemeManager.h"
#import "utils.h"
#import "system_monitor.h"
#import "frame_timing.h"

#import <mach/mach.h>
#import <QuartzCore/QuartzCore.h>
#import <float.h>
#import <math.h>
#import <string.h>

@interface SurfaceViewController (WidgetNavigationItems)
- (void)refreshMenuItems;
@end

// FidelityFX frame generation stats (ffx_bridge.cpp, C linkage).
extern void ffxfg_get_frame_stats(float *outFps);

static NSTimer *widgetTimer;
static BOOL widgetLastMenuOn;
static uint64_t widgetLastSwapCount;
static double widgetLastFpsTime;
static CGPoint widgetDragStartCenter;
static double widgetNormX = 0.5;
static double widgetNormY = 0.12;

static const CGFloat kWarnThreshold = 75.0;
static const CGFloat kCriticalThreshold = 90.0;
// Temperature thresholds are deliberately source-specific. SoC die sensors
// sit far above ambient and are expected to reach the 70s under load; the
// battery gauge lives near ambient and Apple throttles charging at ~45 °C.
static const CGFloat kSoCTempWarnC = 75.0;
static const CGFloat kSoCTempCriticalC = 90.0;
static const CGFloat kBatteryTempWarnC = 38.0;
static const CGFloat kBatteryTempCriticalC = 42.0;
static const CGFloat kBatWarnPct = 20.0;
static const CGFloat kBatCriticalPct = 10.0;
static const CGFloat kWidgetMinW = 170;
static double widgetCpuAvg = -1.0;
static double widgetGpuUsage = -1.0;
static double widgetTempC = -1.0;
static tm_temp_source_t widgetTempSource = TM_TEMP_SOURCE_NONE;
static BOOL widgetTempSupported;
static double widgetBattPct = -1.0;
static double widgetCores[TM_MAX_CORES];
static int widgetCoreCount = 0;
static double widgetSampleAt = 0;
static int widgetBattCharging = -1;
static tm_frame_stats_t widgetFrameStats;
static BOOL widgetHasFrameStats;
static tm_frame_stats_t widgetLowStats;
static BOOL widgetHasLowStats;
static double widgetPingMs = -1.0;
static double widgetNetDownBps = -1.0;
static double widgetNetUpBps = -1.0;
static double widgetLastPingAt = 0.0;
static BOOL widgetPingInFlight;
static double widgetLastNetAt = 0.0;
static uint64_t widgetMemUsedBytes;
static uint64_t widgetMemAppBytes;
static uint64_t widgetMemFreeBytes;
static uint64_t widgetMemTotalBytes;

static const NSInteger kWidgetGraphLine = 0;
static const NSInteger kWidgetGraphBars = 1;
static const NSInteger kWidgetGraphOff = 2;

static NSString *widgetPrefString(NSString *key, NSString *fallback);
static double widgetPrefDouble(NSString *key, double fallback);

typedef NS_ENUM(NSInteger, TMWidgetDesign) {
    TMWidgetDesignSleekCompact = 0,
    TMWidgetDesignSimpleSleek,
    TMWidgetDesignSleek,
    TMWidgetDesignSleekMeters,
    TMWidgetDesignSleekRings,
    TMWidgetDesignSleekSide,
    TMWidgetDesignPerformance,
    TMWidgetDesignMinibar,
    TMWidgetDesignIsland,
    TMWidgetDesignIslandTime,
    TMWidgetDesignCard,
    TMWidgetDesignNotch,
    TMWidgetDesignTVPill,
    TMWidgetDesignTVLine,
    TMWidgetDesignTVBox,
    TMWidgetDesignTVSide,
};

static TMWidgetDesign widgetCurrentDesign(void) {
    NSString *value = widgetPrefString(@"general.widget_design", @"sleek-compact");
    if ([value isEqualToString:@"simple-sleek"]) return TMWidgetDesignSimpleSleek;
    if ([value isEqualToString:@"sleek"]) return TMWidgetDesignSleek;
    if ([value isEqualToString:@"sleek-meters"]) return TMWidgetDesignSleekMeters;
    if ([value isEqualToString:@"sleek-rings"]) return TMWidgetDesignSleekRings;
    if ([value isEqualToString:@"sleek-side"]) return TMWidgetDesignSleekSide;
    if ([value isEqualToString:@"performance"]) return TMWidgetDesignPerformance;
    if ([value isEqualToString:@"minibar"]) return TMWidgetDesignMinibar;
    if ([value isEqualToString:@"island"]) return TMWidgetDesignIsland;
    if ([value isEqualToString:@"island-time"]) return TMWidgetDesignIslandTime;
    if ([value isEqualToString:@"card"]) return TMWidgetDesignCard;
    if ([value isEqualToString:@"notch"]) return TMWidgetDesignNotch;
    if ([value isEqualToString:@"tv-pill"]) return TMWidgetDesignTVPill;
    if ([value isEqualToString:@"tv-line"]) return TMWidgetDesignTVLine;
    if ([value isEqualToString:@"tv-box"]) return TMWidgetDesignTVBox;
    if ([value isEqualToString:@"tv-side"]) return TMWidgetDesignTVSide;
    return TMWidgetDesignSleekCompact;
}

static BOOL widgetDesignIsHorizontal(TMWidgetDesign design) {
    switch (design) {
        case TMWidgetDesignSimpleSleek:
        case TMWidgetDesignSleek:
        case TMWidgetDesignSleekRings:
        case TMWidgetDesignMinibar:
        case TMWidgetDesignIsland:
        case TMWidgetDesignIslandTime:
        case TMWidgetDesignCard:
        case TMWidgetDesignNotch:
        case TMWidgetDesignTVPill:
        case TMWidgetDesignTVLine:
        case TMWidgetDesignTVBox:
            return YES;
        default:
            return NO;
    }
}

static BOOL widgetDesignIsLine(TMWidgetDesign design) {
    return design == TMWidgetDesignIsland || design == TMWidgetDesignIslandTime ||
           design == TMWidgetDesignTVLine;
}

static BOOL widgetDesignUsesRings(TMWidgetDesign design) {
    switch (design) {
        case TMWidgetDesignSimpleSleek:
        case TMWidgetDesignSleek:
        case TMWidgetDesignSleekRings:
        case TMWidgetDesignMinibar:
        case TMWidgetDesignNotch:
        case TMWidgetDesignTVPill:
        case TMWidgetDesignTVBox:
            return YES;
        default:
            return NO;
    }
}

static BOOL widgetDesignIsBig(TMWidgetDesign design) {
    return design == TMWidgetDesignSleek || design == TMWidgetDesignTVPill ||
           design == TMWidgetDesignTVLine || design == TMWidgetDesignTVBox;
}

static BOOL widgetDesignIsGraphHeavy(TMWidgetDesign design) {
    return design == TMWidgetDesignSleekMeters || design == TMWidgetDesignSleekSide ||
           design == TMWidgetDesignPerformance || design == TMWidgetDesignTVSide;
}

static UIColor *widgetCpuColor(void);
static UIColor *widgetGpuColor(void);
static UIColor *widgetBattColor(void);

static CGFloat widgetPrefScale(void) {
    id v = getPrefObject(@"general.widget_scale");
    double s = 100.0;
    if ([v respondsToSelector:@selector(doubleValue)]) s = [v doubleValue];
    if (!isfinite(s) || s <= 0.0) s = 100.0;
    return MAX(0.5, MIN(2.0, s / 100.0));
}

static double widgetPrefDouble(NSString *key, double fallback) {
    id v = getPrefObject(key);
    if (![v respondsToSelector:@selector(doubleValue)]) return fallback;
    double d = [v doubleValue];
    return isfinite(d) ? d : fallback;
}

static NSString *widgetPrefString(NSString *key, NSString *fallback) {
    id v = getPrefObject(key);
    return [v isKindOfClass:[NSString class]] && [v length] > 0 ? v : fallback;
}

static NSInteger widgetGraphStyle(void) {
    NSString *style = widgetPrefString(@"general.widget_graph_style", @"line");
    if ([style isEqualToString:@"bars"]) return kWidgetGraphBars;
    if ([style isEqualToString:@"off"]) return kWidgetGraphOff;
    return kWidgetGraphLine;
}

static double widgetWindowSeconds(void) {
    double w = widgetPrefDouble(@"general.widget_window", 30.0);
    return MAX(5.0, MIN(120.0, w));
}

static double widgetLowWindowSeconds(void) {
    double w = widgetPrefDouble(@"general.widget_low_window", 30.0);
    return MAX(5.0, MIN(120.0, w));
}

static double widgetThreshold(NSString *key, double fallback, double minimum, double maximum) {
    double value = widgetPrefDouble(key, fallback);
    return MAX(minimum, MIN(maximum, value));
}

static double widgetUsageWarn(void) {
    return widgetThreshold(@"general.widget_usage_warn", kWarnThreshold, 1.0, 99.0);
}

static double widgetUsageCritical(void) {
    return widgetThreshold(@"general.widget_usage_critical", kCriticalThreshold, 2.0, 100.0);
}

static double widgetFpsWarn(void) {
    return widgetThreshold(@"general.widget_fps_warn", 55.0, 2.0, 240.0);
}

static double widgetFpsCritical(void) {
    return widgetThreshold(@"general.widget_fps_critical", 30.0, 1.0, 239.0);
}

static double widgetSoCTempWarn(void) {
    return widgetThreshold(@"general.widget_soc_temp_warn", kSoCTempWarnC, 20.0, 120.0);
}

static double widgetSoCTempCritical(void) {
    return widgetThreshold(@"general.widget_soc_temp_critical", kSoCTempCriticalC, 21.0, 125.0);
}

static double widgetBatteryTempWarn(void) {
    return widgetThreshold(@"general.widget_batt_temp_warn", kBatteryTempWarnC, 20.0, 80.0);
}

static double widgetBatteryTempCritical(void) {
    return widgetThreshold(@"general.widget_batt_temp_critical", kBatteryTempCriticalC, 21.0, 85.0);
}

static double widgetBatteryWarn(void) {
    return widgetThreshold(@"general.widget_batt_warn", kBatWarnPct, 1.0, 99.0);
}

static double widgetBatteryCritical(void) {
    return widgetThreshold(@"general.widget_batt_critical", kBatCriticalPct, 0.0, 98.0);
}

static double widgetPingGood(void) {
    return widgetThreshold(@"general.widget_ping_good", 50.0, 1.0, 1000.0);
}

static double widgetPingWarn(void) {
    return widgetThreshold(@"general.widget_ping_warn", 100.0, 2.0, 2000.0);
}

static int widgetIncludeGenerated(void) {
    return getPrefBool(@"general.widget_include_fg") ? 1 : 0;
}

static void widgetPingTarget(char *host, size_t hostLen, int *port) {
    if (!host || hostLen == 0) return;
    NSString *target = widgetPrefString(@"general.widget_ping_target", @"1.1.1.1:443");
    target = [target stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (target.length == 0) target = @"1.1.1.1:443";
    NSString *hostPart = target;
    NSInteger portPart = 443;
    NSRange colon = [target rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound) {
        hostPart = [target substringToIndex:colon.location];
        NSString *portString = [target substringFromIndex:colon.location + 1];
        NSInteger parsed = portString.integerValue;
        if (parsed > 0 && parsed <= 65535) portPart = parsed;
    }
    if (hostPart.length == 0) hostPart = @"1.1.1.1";
    if (![hostPart getCString:host maxLength:hostLen encoding:NSUTF8StringEncoding]) {
        host[0] = '\0';
    }
    if (port) *port = (int)portPart;
}

static double widgetLowFps(void) {
    if (!widgetHasLowStats) return -1.0;
    double avg = widgetLowStats.low1_avg_fps;
    double pct = widgetLowStats.low1_percentile_fps;
    NSString *mode = widgetPrefString(@"general.widget_low_mode", @"average");
    return [mode isEqualToString:@"percentile"] ? pct : avg;
}

static double widgetLow01Fps(void) {
    if (!widgetHasLowStats) return -1.0;
    double avg = widgetLowStats.low01_avg_fps;
    double pct = widgetLowStats.low01_percentile_fps;
    NSString *mode = widgetPrefString(@"general.widget_low_mode", @"average");
    return [mode isEqualToString:@"percentile"] ? pct : avg;
}

static NSString *widgetThermalName(NSProcessInfoThermalState state) {
    switch (state) {
        case NSProcessInfoThermalStateNominal: return @"NOMINAL";
        case NSProcessInfoThermalStateFair: return @"FAIR";
        case NSProcessInfoThermalStateSerious: return @"SERIOUS";
        case NSProcessInfoThermalStateCritical: return @"CRITICAL";
    }
    return @"\u2013";
}

static UIColor *widgetThermalColor(NSProcessInfoThermalState state) {
    switch (state) {
        case NSProcessInfoThermalStateNominal: return UIColor.systemGreenColor;
        case NSProcessInfoThermalStateFair: return UIColor.systemYellowColor;
        case NSProcessInfoThermalStateSerious: return UIColor.systemOrangeColor;
        case NSProcessInfoThermalStateCritical: return UIColor.systemRedColor;
    }
    return UIColor.whiteColor;
}

static CGFloat widgetGraphHue(NSString *key) {
    if ([key isEqualToString:@"fps"] || [key isEqualToString:@"frametime"]) return 0.38;
    if ([key isEqualToString:@"cpu"]) return 0.56;
    if ([key isEqualToString:@"gpu"]) return 0.09;
    if ([key isEqualToString:@"ram"]) return 0.63;
    if ([key isEqualToString:@"temp"]) return 0.08;
    if ([key isEqualToString:@"batt"]) return 0.32;
    if ([key isEqualToString:@"ping"]) return 0.50;
    if ([key isEqualToString:@"net"]) return 0.60;
    return 0.0;
}

static UIColor *widgetBlendColor(UIColor *from, UIColor *to, CGFloat t) {
    CGFloat r1 = 1, g1 = 1, b1 = 1, a1 = 1;
    CGFloat r2 = 1, g2 = 1, b2 = 1, a2 = 1;
    [from getRed:&r1 green:&g1 blue:&b1 alpha:&a1];
    [to getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
    t = MAX(0.0, MIN(1.0, t));
    return [UIColor colorWithRed:r1 + (r2 - r1) * t
                           green:g1 + (g2 - g1) * t
                            blue:b1 + (b2 - b1) * t
                           alpha:a1 + (a2 - a1) * t];
}

static UIColor *widgetCpuColor(void) {
    return [UIColor colorWithHue:0.56 saturation:0.85 brightness:1 alpha:1];
}

static UIColor *widgetGpuColor(void) {
    return [UIColor colorWithHue:0.09 saturation:0.85 brightness:1 alpha:1];
}

static UIColor *widgetBattColor(void) {
    return [UIColor colorWithHue:0.32 saturation:0.9 brightness:1 alpha:1];
}

// Monitoring overlays conventionally use a three-tier semantic palette:
// the metric colour while healthy, amber for a warning, red for critical.
static UIColor *widgetUsageColor(double usage, UIColor *base) {
    if (usage >= widgetUsageCritical()) return UIColor.systemRedColor;
    if (usage >= widgetUsageWarn()) return UIColor.systemYellowColor;
    return base;
}

static UIColor *widgetFpsColor(double fps) {
    if (fps < widgetFpsCritical()) return UIColor.systemRedColor;
    if (fps < widgetFpsWarn()) return UIColor.systemYellowColor;
    return UIColor.systemGreenColor;
}

static UIColor *widgetBatteryColor(double percent, int charging) {
    if (charging > 0) return UIColor.systemGreenColor;
    if (percent <= widgetBatteryCritical()) return UIColor.systemRedColor;
    if (percent <= widgetBatteryWarn()) return UIColor.systemYellowColor;
    return widgetBattColor();
}

static UIColor *widgetTemperatureColor(double celsius, tm_temp_source_t source) {
    // A battery reading of 40 °C is a different situation from a die
    // reading of 40 °C, so the two sources use their own thresholds.
    BOOL isBattery = (source == TM_TEMP_SOURCE_BATTERY);
    double warn = isBattery ? widgetBatteryTempWarn() : widgetSoCTempWarn();
    double critical = isBattery ? widgetBatteryTempCritical() : widgetSoCTempCritical();
    if (celsius >= critical) return UIColor.systemRedColor;
    if (celsius >= warn) return UIColor.systemYellowColor;
    return UIColor.whiteColor;
}

static NSString *widgetFormatBytes(uint64_t bytes) {
    if (bytes >= 1024ULL * 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.1f GB", bytes / 1073741824.0];
    }
    return [NSString stringWithFormat:@"%.0f MB", bytes / 1048576.0];
}

static NSString *widgetShortBytes(uint64_t bytes) {
    double gb = bytes / 1073741824.0;
    if (gb >= 1.0) {
        return [NSString stringWithFormat:gb >= 10.0 ? @"%.0fG" : @"%.1fG", gb];
    }
    return [NSString stringWithFormat:@"%.0fM", bytes / 1048576.0];
}

static NSString *widgetRateText(double bytesPerSecond) {
    if (bytesPerSecond < 0.0) return @"\u2013";
    if (bytesPerSecond >= 1048576.0) {
        return [NSString stringWithFormat:@"%.1fM", bytesPerSecond / 1048576.0];
    }
    if (bytesPerSecond >= 1024.0) {
        return [NSString stringWithFormat:@"%.0fK", bytesPerSecond / 1024.0];
    }
    return [NSString stringWithFormat:@"%.0fB", bytesPerSecond];
}

static UIColor *widgetPingColor(double ms) {
    if (ms < 0.0) return [UIColor colorWithWhite:1 alpha:0.5];
    if (ms < widgetPingGood()) return UIColor.systemGreenColor;
    if (ms < widgetPingWarn()) return UIColor.systemYellowColor;
    return UIColor.systemRedColor;
}

@interface TMWaveView : UIView
@property(nonatomic) CGFloat startHue;
@property(nonatomic) CGFloat endHue;
@property(nonatomic) double minValue;
@property(nonatomic) double maxValue;
@property(nonatomic) BOOL autoScale;
@property(nonatomic) BOOL useUsageThresholds;
@property(nonatomic) BOOL baselineZero;
@property(nonatomic) BOOL showTarget;
@property(nonatomic) double targetValue;
@property(nonatomic) NSInteger graphStyle;
@property(nonatomic) NSInteger visibleSamples;
- (void)addSample:(double)value;
- (void)clearSamples;
@end

@implementation TMWaveView {
    NSMutableArray<NSNumber *> *_samples;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _samples = [NSMutableArray arrayWithCapacity:240];
        _minValue = 0.0;
        _maxValue = 100.0;
        _autoScale = YES;
        _baselineZero = NO;
        _graphStyle = 0;
        _visibleSamples = 0;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
    }
    return self;
}

- (void)addSample:(double)value {
    if (!isfinite(value)) return;
    [_samples addObject:@(value)];
    if (_samples.count > 240) {
        [_samples removeObjectAtIndex:0];
    }
    [self setNeedsDisplay];
}

- (void)clearSamples {
    [_samples removeAllObjects];
    [self setNeedsDisplay];
}

- (void)setGraphStyle:(NSInteger)graphStyle {
    _graphStyle = graphStyle;
    [self setNeedsDisplay];
}

- (void)setVisibleSamples:(NSInteger)visibleSamples {
    _visibleSamples = MAX(0, visibleSamples);
    [self setNeedsDisplay];
}

- (void)setShowTarget:(BOOL)showTarget {
    _showTarget = showTarget;
    [self setNeedsDisplay];
}

- (void)setTargetValue:(double)targetValue {
    _targetValue = targetValue;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    NSUInteger count = _samples.count;
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    if (count < 1 || W < 8 || H < 4) return;

    NSUInteger visible = _visibleSamples > 0 ? MIN((NSUInteger)_visibleSamples, count) : count;
    if (visible < 1) return;
    NSUInteger startIndex = count - visible;

    double lo = _minValue;
    double hi = _maxValue;
    if (_autoScale) {
        lo = DBL_MAX;
        hi = -DBL_MAX;
        for (NSUInteger i = startIndex; i < count; i++) {
            double v = _samples[i].doubleValue;
            if (v < lo) lo = v;
            if (v > hi) hi = v;
        }
        if (hi < lo) {
            lo = 0.0;
            hi = 1.0;
        }
        double range = hi - lo;
        if (range < 0.0001) {
            range = MAX(1.0, fabs(hi) * 0.15);
            lo -= range * 0.5;
            hi += range * 0.5;
        } else {
            lo -= range * 0.08;
            hi += range * 0.08;
        }
        if (_baselineZero && lo > 0.0) lo = 0.0;
    }
    if (_showTarget && _targetValue > 0.0) {
        if (_targetValue > hi) hi = _targetValue * 1.05;
        if (_targetValue < lo) lo = _targetValue * 0.95;
    }
    if (hi <= lo) hi = lo + 1.0;

    CGFloat top = 1.0;
    CGFloat bottom = H - 1.0;
    CGFloat plotH = MAX(1.0, bottom - top);
    CGFloat (^mapY)(double) = ^CGFloat(double v) {
        double frac = (v - lo) / (hi - lo);
        frac = MAX(0.0, MIN(1.0, frac));
        return bottom - (CGFloat)frac * plotH;
    };

    CGContextRef ctx = UIGraphicsGetCurrentContext();
    UIColor *base = [UIColor colorWithHue:_startHue saturation:0.82 brightness:1 alpha:1];
    UIColor *accent = [UIColor colorWithHue:_endHue saturation:0.82 brightness:1 alpha:1];

    // Quiet horizontal guides keep small sparklines readable without turning
    // them into a chart-heavy card.
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.07].CGColor);
    CGContextSetLineWidth(ctx, 0.5);
    for (int i = 1; i < 3; i++) {
        CGFloat gy = top + plotH * ((CGFloat)i / 3.0);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, 0, gy);
        CGContextAddLineToPoint(ctx, W, gy);
        CGContextStrokePath(ctx);
    }

    if (_showTarget && _targetValue > 0.0 && _targetValue >= lo && _targetValue <= hi) {
        CGFloat ty = mapY(_targetValue);
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.42].CGColor);
        CGContextSetLineWidth(ctx, 0.8);
        CGContextSetLineDash(ctx, 0, (CGFloat[]){3, 3}, 2);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, 0, ty);
        CGContextAddLineToPoint(ctx, W, ty);
        CGContextStrokePath(ctx);
        CGContextSetLineDash(ctx, 0, NULL, 0);
    }

    if (_graphStyle == 1) {
        CGFloat slot = W / (CGFloat)visible;
        CGFloat barW = MAX(1.0, slot * 0.62);
        for (NSUInteger i = 0; i < visible; i++) {
            double v = _samples[startIndex + i].doubleValue;
            CGFloat x = (CGFloat)i * slot + (slot - barW) * 0.5;
            CGFloat y = mapY(v);
            CGFloat h = MAX(1.0, bottom - y);
            UIColor *color = base;
            if (_useUsageThresholds) {
                color = v >= widgetUsageCritical() ? UIColor.systemRedColor
                      : (v >= widgetUsageWarn() ? UIColor.systemYellowColor : base);
            }
            CGContextSetFillColorWithColor(ctx, [color colorWithAlphaComponent:0.82].CGColor);
            CGContextFillRect(ctx, CGRectMake(x, y, barW, h));
        }
        return;
    }

    CGFloat step = visible > 1 ? W / (CGFloat)(visible - 1) : W;
    CGFloat ys[240];
    CGFloat xs[240];
    for (NSUInteger i = 0; i < visible; i++) {
        double v = _samples[startIndex + i].doubleValue;
        xs[i] = (CGFloat)i * step;
        ys[i] = mapY(v);
    }

    if (visible > 1) {
        UIBezierPath *area = [UIBezierPath bezierPath];
        [area moveToPoint:CGPointMake(xs[0], bottom)];
        for (NSUInteger i = 0; i < visible; i++) {
            [area addLineToPoint:CGPointMake(xs[i], ys[i])];
        }
        [area addLineToPoint:CGPointMake(xs[visible - 1], bottom)];
        [area closePath];
        [[base colorWithAlphaComponent:0.16] setFill];
        [area fill];

        CGContextSetLineWidth(ctx, 1.6);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        for (NSUInteger i = 0; i + 1 < visible; i++) {
            UIColor *color = base;
            if (_useUsageThresholds) {
                double peak = MAX(_samples[startIndex + i].doubleValue,
                                  _samples[startIndex + i + 1].doubleValue);
                color = peak >= widgetUsageCritical() ? UIColor.systemRedColor
                      : (peak >= widgetUsageWarn() ? UIColor.systemYellowColor : base);
            } else {
                color = widgetBlendColor(base, accent,
                                          (CGFloat)i / (CGFloat)(visible - 1));
            }
            CGContextSetStrokeColorWithColor(ctx, color.CGColor);
            CGContextBeginPath(ctx);
            CGContextMoveToPoint(ctx, xs[i], ys[i]);
            CGContextAddLineToPoint(ctx, xs[i + 1], ys[i + 1]);
            CGContextStrokePath(ctx);
        }
    }

    if (visible > 0) {
        CGContextSetFillColorWithColor(ctx, UIColor.whiteColor.CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(xs[visible - 1] - 1.4, ys[visible - 1] - 1.4, 2.8, 2.8));
    }
}

@end

@interface TMCoreBarsView : UIView
- (void)setCoreValues:(const double *)values count:(int)count;
@end

@implementation TMCoreBarsView {
    double _values[TM_MAX_CORES];
    int _count;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
    }
    return self;
}

- (void)setCoreValues:(const double *)values count:(int)count {
    _count = MAX(0, MIN(count, TM_MAX_CORES));
    for (int i = 0; i < _count; i++) {
        _values[i] = values ? values[i] : -1.0;
    }
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    if (_count <= 0) return;
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    if (W < 8 || H < 4) return;

    CGFloat gap = 1.0;
    CGFloat barW = MAX(1.0, (W - gap * (_count - 1)) / (CGFloat)_count);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    for (int i = 0; i < _count; i++) {
        double value = _values[i];
        CGFloat x = (CGFloat)i * (barW + gap);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.10].CGColor);
        CGContextFillRect(ctx, CGRectMake(x, 0, barW, H));
        if (value < 0.0) continue;
        CGFloat frac = MAX(0.0, MIN(1.0, (CGFloat)value / 100.0));
        CGFloat h = MAX(1.0, H * frac);
        UIColor *color = widgetUsageColor(value, [UIColor colorWithHue:0.55 saturation:0.75 brightness:1 alpha:1]);
        CGContextSetFillColorWithColor(ctx, color.CGColor);
        CGContextFillRect(ctx, CGRectMake(x, H - h, barW, h));
    }
}

@end

@interface TMMetricRowView : UIView
@property(nonatomic, copy) NSString *metricKey;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UILabel *valueLabel;
@property(nonatomic, strong) UILabel *detailLabel;
@property(nonatomic, strong) TMWaveView *graphView;
@property(nonatomic, strong) TMCoreBarsView *coresView;
@property(nonatomic) BOOL showGraph;
@property(nonatomic) BOOL showCores;
- (instancetype)initWithTitle:(NSString *)title metricKey:(NSString *)key;
- (void)prepareGraphStyle:(NSInteger)style hue:(CGFloat)hue thresholds:(BOOL)thresholds visible:(NSInteger)visible;
- (void)updateValue:(NSString *)value color:(UIColor *)color detail:(NSString *)detail detailColor:(UIColor *)detailColor;
- (void)addGraphSample:(double)value target:(double)target showTarget:(BOOL)showTarget baselineZero:(BOOL)baselineZero min:(double)min max:(double)max;
- (void)selectRangeWithMin:(double)min max:(double)max;
- (CGFloat)preferredHeight;
@end

@implementation TMMetricRowView

- (instancetype)initWithTitle:(NSString *)title metricKey:(NSString *)key {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _metricKey = [key copy];
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:8 weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor colorWithWhite:1 alpha:0.58];
        _titleLabel.text = title;
        [self addSubview:_titleLabel];

        _valueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
        _valueLabel.textColor = UIColor.whiteColor;
        _valueLabel.textAlignment = NSTextAlignmentRight;
        _valueLabel.adjustsFontSizeToFitWidth = YES;
        _valueLabel.minimumScaleFactor = 0.55;
        [self addSubview:_valueLabel];

        _detailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _detailLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightMedium];
        _detailLabel.textColor = [UIColor colorWithWhite:1 alpha:0.62];
        _detailLabel.adjustsFontSizeToFitWidth = YES;
        _detailLabel.minimumScaleFactor = 0.5;
        [self addSubview:_detailLabel];

        _graphView = [[TMWaveView alloc] initWithFrame:CGRectZero];
        _graphView.hidden = YES;
        [self addSubview:_graphView];

        _coresView = [[TMCoreBarsView alloc] initWithFrame:CGRectZero];
        _coresView.hidden = YES;
        [self addSubview:_coresView];
    }
    return self;
}

- (void)prepareGraphStyle:(NSInteger)style hue:(CGFloat)hue thresholds:(BOOL)thresholds visible:(NSInteger)visible {
    _showGraph = style != kWidgetGraphOff;
    _graphView.hidden = !_showGraph;
    _graphView.graphStyle = style == kWidgetGraphBars ? 1 : 0;
    _graphView.startHue = hue;
    _graphView.endHue = hue;
    _graphView.useUsageThresholds = thresholds;
    _graphView.visibleSamples = visible;
    _graphView.autoScale = YES;
    [self setNeedsLayout];
}

- (void)updateValue:(NSString *)value color:(UIColor *)color detail:(NSString *)detail detailColor:(UIColor *)detailColor {
    _valueLabel.text = value ?: @"\u2013";
    _valueLabel.textColor = color ?: UIColor.whiteColor;
    _detailLabel.text = detail ?: @"";
    _detailLabel.textColor = detailColor ?: [UIColor colorWithWhite:1 alpha:0.62];
    [self setNeedsLayout];
}

- (void)addGraphSample:(double)value target:(double)target showTarget:(BOOL)showTarget baselineZero:(BOOL)baselineZero min:(double)min max:(double)max {
    _graphView.showTarget = showTarget;
    _graphView.targetValue = target;
    _graphView.baselineZero = baselineZero;
    [_graphView addSample:value];
    (void)min;
    (void)max;
}

- (void)selectRangeWithMin:(double)min max:(double)max {
    _graphView.minValue = min;
    _graphView.maxValue = max;
    _graphView.autoScale = YES;
}

- (CGFloat)preferredHeight {
    CGFloat height = 14.0;
    if (_detailLabel.text.length > 0) height += 11.0;
    if (_showGraph) height += 24.0;
    if (_showCores) height += 19.0;
    return height + 2.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat y = 0.0;
    _titleLabel.frame = CGRectMake(0, y, MAX(W * 0.42, 36), 13);
    _valueLabel.frame = CGRectMake(MAX(W * 0.35, 60), y, W - MAX(W * 0.35, 60), 14);
    y += 14.0;
    if (_detailLabel.text.length > 0) {
        _detailLabel.frame = CGRectMake(0, y, W, 10);
        y += 11.0;
    } else {
        _detailLabel.frame = CGRectZero;
    }
    if (_showGraph) {
        _graphView.frame = CGRectMake(0, y, W, 22);
        y += 24.0;
    } else {
        _graphView.frame = CGRectZero;
    }
    if (_showCores) {
        _coresView.frame = CGRectMake(0, y, W, 17);
    } else {
        _coresView.frame = CGRectZero;
    }
}

@end

@interface TMUsageRingView : UIView
@property(nonatomic) CGFloat usage;     // 0..1
@property(nonatomic) CGFloat startHue;
@property(nonatomic) CGFloat endHue;
@end

@implementation TMUsageRingView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
    }
    return self;
}

- (void)setUsage:(CGFloat)usage {
    if (!isfinite(usage)) usage = 0.0;
    _usage = MAX(0.0, MIN(1.0, usage));
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    if (side < 8) return;
    CGFloat center = side / 2;
    CGFloat radius = center - 2;
    CGFloat thickness = 2.5;

    // Subtle track so the ring is always visible even at 0%
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.16].CGColor);
    CGContextSetLineWidth(ctx, thickness);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextBeginPath(ctx);
    CGContextAddArc(ctx, center, center, radius, 0, M_PI * 2, 0);
    CGContextStrokePath(ctx);

    if (!isfinite(_usage) || _usage <= 0.001) return;

    static const int kSegments = 24;
    CGFloat startAngle = -M_PI * 0.5;
    for (int i = 0; i < kSegments; i++) {
        CGFloat fracStart = (CGFloat)i / kSegments;
        if (fracStart >= _usage) break;
        CGFloat fracEnd = MIN((CGFloat)(i + 1) / kSegments, _usage);
        CGFloat fracMid = (fracStart + fracEnd) / 2;
        CGFloat a1 = startAngle + fracStart * M_PI * 2;
        CGFloat a2 = startAngle + fracEnd * M_PI * 2;

        UIColor *color;
        if (fracMid >= widgetUsageCritical() / 100.0) {
            color = UIColor.systemRedColor;
        } else if (fracMid >= widgetUsageWarn() / 100.0) {
            color = UIColor.systemYellowColor;
        } else {
            CGFloat hue = _startHue + (_endHue - _startHue) * fracMid;
            color = [UIColor colorWithHue:hue saturation:0.85 brightness:1 alpha:1];
        }
        CGContextSetStrokeColorWithColor(ctx, color.CGColor);
        CGContextSetLineWidth(ctx, thickness);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextBeginPath(ctx);
        CGContextAddArc(ctx, center, center, radius, a1, a2, 0);
        CGContextStrokePath(ctx);
    }
}

@end

@implementation SurfaceViewController(Widget)

- (void)setupCategory_Widget {
    widgetLastMenuOn = getPrefBool(@"general.widget_menu");
    self.savedEdgeGestureEnabled = self.edgeGesture.enabled;
    // Probe once per game session. The settings screen uses the same probe,
    // so devices without a readable sensor never offer the temperature row.
    widgetTempSupported = tm_temperature_available() != 0;

    if (!self.widgetView) {
        self.widgetView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kWidgetMinW, 44)];
        self.widgetView.backgroundColor = UIColor.clearColor;
        self.widgetView.layer.cornerRadius = 14;
        self.widgetView.clipsToBounds = YES;
        self.widgetView.userInteractionEnabled = YES;
        [self.view addSubview:self.widgetView];

        self.widgetEmptyIcon = [[UIImageView alloc] initWithFrame:CGRectZero];
        self.widgetEmptyIcon.contentMode = UIViewContentModeScaleAspectFit;
        self.widgetEmptyIcon.image = [UIImage imageNamed:@"AppLogo-Vector"];
        if (!self.widgetEmptyIcon.image) {
            self.widgetEmptyIcon.image = [UIImage systemImageNamed:@"gauge"];
            self.widgetEmptyIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.75];
        }
        self.widgetEmptyIcon.hidden = YES;
        [self.widgetView addSubview:self.widgetEmptyIcon];


        self.widgetFpsLabel = [self widgetMakeLabelWithFontSize:14 weight:UIFontWeightSemibold];
        [self.widgetView addSubview:self.widgetFpsLabel];

        self.widgetLowLabel = [self widgetMakeLabelWithFontSize:9 weight:UIFontWeightMedium];
        self.widgetLowLabel.textColor = [UIColor colorWithWhite:1 alpha:0.78];
        [self.widgetView addSubview:self.widgetLowLabel];

        self.widgetFrametimeLabel = [self widgetMakeLabelWithFontSize:9 weight:UIFontWeightMedium];
        self.widgetFrametimeLabel.textColor = [UIColor colorWithWhite:1 alpha:0.78];
        [self.widgetView addSubview:self.widgetFrametimeLabel];

        TMWaveView *fpsGraph = [[TMWaveView alloc] initWithFrame:CGRectZero];
        fpsGraph.startHue = 0.34;
        fpsGraph.endHue = 0.46;
        fpsGraph.baselineZero = YES;
        self.widgetFpsGraph = fpsGraph;
        [self.widgetView addSubview:fpsGraph];

        self.widgetFgFpsLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightMedium];
        self.widgetFgFpsLabel.textColor = [UIColor colorWithHue:0.75 saturation:0.85 brightness:1 alpha:1];
        [self.widgetView addSubview:self.widgetFgFpsLabel];

        self.widgetRamLabel = [self widgetMakeLabelWithFontSize:12 weight:UIFontWeightMedium];
        self.widgetRamLabel.textColor = [UIColor colorWithWhite:1 alpha:0.92];
        [self.widgetView addSubview:self.widgetRamLabel];

        self.widgetTempLabel = [self widgetMakeLabelWithFontSize:12 weight:UIFontWeightMedium];
        self.widgetTempLabel.textColor = UIColor.whiteColor;
        [self.widgetView addSubview:self.widgetTempLabel];

        self.widgetBattLabel = [self widgetMakeLabelWithFontSize:12 weight:UIFontWeightMedium];
        self.widgetBattLabel.textColor = widgetBattColor();
        [self.widgetView addSubview:self.widgetBattLabel];

        self.widgetThermalLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightMedium];
        self.widgetThermalLabel.textColor = UIColor.whiteColor;
        [self.widgetView addSubview:self.widgetThermalLabel];

        self.widgetPingLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightMedium];
        self.widgetPingLabel.textColor = UIColor.whiteColor;
        [self.widgetView addSubview:self.widgetPingLabel];

        self.widgetNetworkLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightMedium];
        self.widgetNetworkLabel.textColor = UIColor.whiteColor;
        [self.widgetView addSubview:self.widgetNetworkLabel];

        // B5: Clock label
        self.widgetClockLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightRegular];
        self.widgetClockLabel.textColor = [UIColor colorWithWhite:1 alpha:0.75];
        [self.widgetView addSubview:self.widgetClockLabel];

        // B4: Low power mode label
        self.widgetLowPowerLabel = [self widgetMakeLabelWithFontSize:11 weight:UIFontWeightMedium];
        self.widgetLowPowerLabel.textColor = [UIColor systemYellowColor];
        [self.widgetView addSubview:self.widgetLowPowerLabel];

        self.widgetBarView = [[UIView alloc] initWithFrame:CGRectZero];
        self.widgetBarView.layer.cornerRadius = 5;
        self.widgetBarView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
        self.widgetBarView.clipsToBounds = YES;
        [self.widgetView addSubview:self.widgetBarView];

        self.widgetBarSegLauncher = [[UIView alloc] initWithFrame:CGRectZero];
        self.widgetBarSegLauncher.layer.cornerRadius = 4;
        [self.widgetBarView addSubview:self.widgetBarSegLauncher];

        self.widgetBarSegDevice = [[UIView alloc] initWithFrame:CGRectZero];
        self.widgetBarSegDevice.layer.cornerRadius = 4;
        [self.widgetBarView addSubview:self.widgetBarSegDevice];

        self.widgetBarSegLauncherLabel = [self widgetMakeBarLabel];
        [self.widgetBarView addSubview:self.widgetBarSegLauncherLabel];

        self.widgetBarSegDeviceLabel = [self widgetMakeBarLabel];
        [self.widgetBarView addSubview:self.widgetBarSegDeviceLabel];

        self.widgetBarSegFreeLabel = [self widgetMakeBarLabel];
        self.widgetBarSegFreeLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        [self.widgetBarView addSubview:self.widgetBarSegFreeLabel];

        self.widgetCpuPercentLabel = [self widgetMakeLabelWithFontSize:12 weight:UIFontWeightSemibold];
        [self.widgetView addSubview:self.widgetCpuPercentLabel];
        self.widgetGpuPercentLabel = [self widgetMakeLabelWithFontSize:12 weight:UIFontWeightSemibold];
        [self.widgetView addSubview:self.widgetGpuPercentLabel];

        self.widgetCpuNameLabel = [self widgetMakeMiniNameLabel];
        [self.widgetView addSubview:self.widgetCpuNameLabel];
        TMWaveView *cpuWave = [[TMWaveView alloc] initWithFrame:CGRectZero];
        cpuWave.startHue = 0.54;
        cpuWave.endHue = 0.68;
        self.widgetCpuBar = cpuWave;
        [self.widgetView addSubview:self.widgetCpuBar];
        self.widgetCpuBarLabel = [self widgetMakeChipLabel];
        self.widgetCpuBarLabel.textAlignment = NSTextAlignmentRight;
        [self.widgetCpuBar addSubview:self.widgetCpuBarLabel];

        self.widgetGpuNameLabel = [self widgetMakeMiniNameLabel];
        [self.widgetView addSubview:self.widgetGpuNameLabel];
        TMWaveView *gpuWave = [[TMWaveView alloc] initWithFrame:CGRectZero];
        gpuWave.startHue = 0.07;
        gpuWave.endHue = 0.12;
        self.widgetGpuBar = gpuWave;
        [self.widgetView addSubview:self.widgetGpuBar];
        self.widgetGpuBarLabel = [self widgetMakeChipLabel];
        self.widgetGpuBarLabel.textAlignment = NSTextAlignmentRight;
        [self.widgetGpuBar addSubview:self.widgetGpuBarLabel];

        TMUsageRingView *cpuRing = [[TMUsageRingView alloc] initWithFrame:CGRectZero];
        cpuRing.startHue = 0.54;
        cpuRing.endHue = 0.68;
        self.widgetCpuRing = cpuRing;
        [self.widgetView addSubview:self.widgetCpuRing];
        self.widgetCpuRingLabel = [self widgetMakeMiniNameLabel];
        self.widgetCpuRingLabel.textAlignment = NSTextAlignmentCenter;
        [self.widgetView addSubview:self.widgetCpuRingLabel];
        self.widgetCpuRingPercentLabel = [self widgetMakeRingPercentLabel];
        [self.widgetView addSubview:self.widgetCpuRingPercentLabel];

        TMUsageRingView *gpuRing = [[TMUsageRingView alloc] initWithFrame:CGRectZero];
        gpuRing.startHue = 0.07;
        gpuRing.endHue = 0.12;
        self.widgetGpuRing = gpuRing;
        [self.widgetView addSubview:self.widgetGpuRing];
        self.widgetGpuRingLabel = [self widgetMakeMiniNameLabel];
        self.widgetGpuRingLabel.textAlignment = NSTextAlignmentCenter;
        [self.widgetView addSubview:self.widgetGpuRingLabel];
        self.widgetGpuRingPercentLabel = [self widgetMakeRingPercentLabel];
        [self.widgetView addSubview:self.widgetGpuRingPercentLabel];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(widgetTapped:)];
        [self.widgetView addGestureRecognizer:tap];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(widgetDragged:)];
        [self.widgetView addGestureRecognizer:pan];

        [self buildWidgetPanel];
        [self buildWidgetDetailRows];
    }

    [self widgetRepositionFromDefaults];
    [self updateWidgetMode];

    [self widgetStopTimer];
    __weak typeof(self) weakSelf = self;
    widgetTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        [weakSelf widgetTick];
    }];
    [[NSRunLoop mainRunLoop] addTimer:widgetTimer forMode:NSRunLoopCommonModes];
    [self widgetTick];
}

- (void)buildWidgetPanel {
    CGFloat panelW = MIN(220, self.view.bounds.size.width * 0.6);

    self.widgetPanelBackdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    self.widgetPanelBackdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.widgetPanelBackdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.15];
    self.widgetPanelBackdrop.hidden = YES;
    UITapGestureRecognizer *backdropTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(widgetClosePanel)];
    [self.widgetPanelBackdrop addGestureRecognizer:backdropTap];
    [self.view addSubview:self.widgetPanelBackdrop];

    self.widgetPanelView = [[UIView alloc] initWithFrame:CGRectMake(-panelW, 0, panelW, 58)];
    self.widgetPanelView.backgroundColor = [UIColor colorWithWhite:0.09 alpha:0.85];
    self.widgetPanelView.layer.cornerRadius = 16;
    self.widgetPanelView.clipsToBounds = YES;
    self.widgetPanelView.hidden = YES;
    [self.view addSubview:self.widgetPanelView];

    [self widgetPanelReloadItems];
}

- (void)buildWidgetDetailRows {
    self.widgetDetailRows = [NSMutableArray array];
    NSArray<NSArray<NSString *> *> *specs = @[
        @[@"fps", @"FRAME"],
        @[@"frametime", @"FRAMETIME"],
        @[@"cpu", @"CPU"],
        @[@"cores", @"CORES"],
        @[@"gpu", @"GPU"],
        @[@"ram", @"RAM"],
        @[@"temp", @"TEMP"],
        @[@"batt", @"BATTERY"],
        @[@"thermal", @"THERMAL"],
        @[@"ping", @"PING"],
        @[@"net", @"NETWORK"],
    ];
    for (NSArray<NSString *> *spec in specs) {
        TMMetricRowView *row = [[TMMetricRowView alloc] initWithTitle:spec[1] metricKey:spec[0]];
        row.hidden = YES;
        [self.widgetView addSubview:row];
        [self.widgetDetailRows addObject:row];
    }
}

- (TMMetricRowView *)widgetDetailRowForKey:(NSString *)key {
    for (TMMetricRowView *row in self.widgetDetailRows) {
        if ([row.metricKey isEqualToString:key]) return row;
    }
    return nil;
}

// The action list is not static: performance recording flips between
// "start" and "stop" while the game runs. Rebuild the buttons from the
// current menuArray every time the panel opens instead of freezing the
// snapshot taken at setup time (which never showed the perf entry).
- (void)widgetPanelReloadItems {
    if (!self.widgetPanelView) return;
    CGFloat panelW = self.widgetPanelView.bounds.size.width;
    for (UIView *sub in self.widgetPanelView.subviews.copy) {
        [sub removeFromSuperview];
    }
    NSInteger count = self.menuArray.count;
    CGRect frame = self.widgetPanelView.frame;
    frame.size.height = 6 + count * 46 + 6;
    self.widgetPanelView.frame = frame;

    CGFloat py = 6;
    for (NSInteger i = 0; i < count; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = i;
        btn.frame = CGRectMake(6, py, panelW - 12, 40);
        [btn setTitle:localize(self.menuArray[i], nil) forState:UIControlStateNormal];
        [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        btn.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 0);
        btn.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
        btn.layer.cornerRadius = 10;
        [btn addTarget:self action:@selector(widgetPanelSelect:) forControlEvents:UIControlEventTouchUpInside];
        [self.widgetPanelView addSubview:btn];
        py += 46;
    }
    if (self.widgetPanelView.hidden) [self widgetLayoutPanel:YES];
}

- (UILabel *)widgetMakeLabelWithFontSize:(CGFloat)size weight:(UIFontWeight)weight {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentLeft;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.6;
    [self widgetApplyTextShadow:label];
    return label;
}

- (UILabel *)widgetMakeBarLabel {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.5;
    [self widgetApplyTextShadow:label];
    return label;
}

- (UILabel *)widgetMakeChipLabel {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont monospacedDigitSystemFontOfSize:7.5 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.5;
    [self widgetApplyTextShadow:label];
    return label;
}

- (UILabel *)widgetMakeMiniNameLabel {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont systemFontOfSize:7 weight:UIFontWeightBold];
    label.textColor = UIColor.whiteColor;
    [self widgetApplyTextShadow:label];
    return label;
}

- (UILabel *)widgetMakeRingPercentLabel {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.6;
    [self widgetApplyTextShadow:label];
    return label;
}

- (void)widgetApplyTextShadow:(UILabel *)label {
    label.shadowColor = [UIColor colorWithWhite:0 alpha:0.85];
    label.shadowOffset = CGSizeMake(0, 1);
}

- (void)widgetStopTimer {
    [widgetTimer invalidate];
    widgetTimer = nil;
}

- (void)widgetSetCenter:(CGPoint)center {
    UIView *parent = self.view;
    CGSize s = self.widgetView.frame.size;
    CGFloat minX = s.width / 2 + 4;
    CGFloat maxX = parent.bounds.size.width - s.width / 2 - 4;
    CGFloat minY = s.height / 2 + 4;
    CGFloat maxY = parent.bounds.size.height - s.height / 2 - 4;
    self.widgetView.center = CGPointMake(
        MAX(minX, MIN(maxX, center.x)),
        MAX(minY, MIN(maxY, center.y)));
    if (parent.bounds.size.width > 0 && parent.bounds.size.height > 0) {
        widgetNormX = self.widgetView.center.x / parent.bounds.size.width;
        widgetNormY = self.widgetView.center.y / parent.bounds.size.height;
    }
}

- (void)widgetSavePosition {
    CGSize b = self.view.bounds.size;
    if (b.width > 0 && b.height > 0) {
        NSString *pos = [NSString stringWithFormat:@"%.3f,%.3f",
            self.widgetView.center.x / b.width, self.widgetView.center.y / b.height];
        setPrefObject(@"general.widget_position", pos);
    }
}

- (void)widgetLayoutPanel:(BOOL)offscreen {
    CGFloat panelW = self.widgetPanelView.bounds.size.width;
    CGFloat cx = self.view.bounds.size.width / 2;
    CGFloat cy = self.view.bounds.size.height / 2;
    self.widgetPanelView.center = CGPointMake(offscreen ? -panelW / 2 : panelW / 2 + 12, cy);
}

- (void)widgetRepositionFromDefaults {
    if (!self.widgetView || self.view.bounds.size.width == 0) return;

    CGPoint p = CGPointMake(0.5, 0.12);
    NSString *saved = getPrefObject(@"general.widget_position");
    if ([saved isKindOfClass:[NSString class]] && saved.length > 0) {
        NSArray<NSString *> *parts = [saved componentsSeparatedByString:@","];
        if (parts.count == 2) {
            p = CGPointMake([parts[0] doubleValue], [parts[1] doubleValue]);
        }
    }
    CGSize b = self.view.bounds.size;
    [self widgetSetCenter:CGPointMake(
        b.width * MAX(0.02, MIN(0.98, p.x)),
        b.height * MAX(0.02, MIN(0.98, p.y)))];

    if (self.widgetPanelView) {
        self.widgetPanelBackdrop.frame = self.view.bounds;
        [self widgetLayoutPanel:self.widgetPanelView.hidden];
    }
}

#pragma mark - Panel

- (void)widgetOpenPanel {
    if (!self.widgetPanelView.hidden) return;
    // Recompute the action list first (start/stop recording depends on the
    // live recorder state) and rebuild the buttons to match it.
    [self refreshMenuItems];
    [self widgetPanelReloadItems];
    self.widgetPanelView.hidden = NO;
    self.widgetPanelBackdrop.hidden = NO;
    [self widgetLayoutPanel:YES];
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.5
        options:UIViewAnimationOptionCurveEaseOut animations:^{
        [self widgetLayoutPanel:NO];
    } completion:nil];
}

- (void)widgetClosePanel {
    [self widgetClosePanelWithCompletion:nil];
}

- (void)widgetClosePanelWithCompletion:(void (^)(void))completion {
    if (self.widgetPanelView.hidden) {
        self.widgetPanelBackdrop.hidden = YES;
        if (completion) completion();
        return;
    }
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        [self widgetLayoutPanel:YES];
    } completion:^(BOOL finished) {
        self.widgetPanelView.hidden = YES;
        self.widgetPanelBackdrop.hidden = YES;
        if (completion) completion();
    }];
}

- (void)widgetPanelSelect:(UIButton *)btn {
    NSInteger idx = btn.tag;
    [self widgetClosePanelWithCompletion:^{
        [self didSelectMenuItem:(int)idx];
    }];
}

- (void)widgetTapped:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateRecognized) return;
    if (self.menuView && !self.menuView.hidden) return;
    if (self.widgetPanelView.hidden) {
        [self widgetOpenPanel];
    } else {
        [self widgetClosePanel];
    }
}

- (void)widgetDragged:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        widgetDragStartCenter = self.widgetView.center;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:self.view];
        [self widgetSetCenter:CGPointMake(widgetDragStartCenter.x + t.x, widgetDragStartCenter.y + t.y)];
    } else if (pan.state == UIGestureRecognizerStateEnded ||
               pan.state == UIGestureRecognizerStateCancelled) {
        [self widgetSavePosition];
    }
}

- (void)updateWidgetMode {
    BOOL on = getPrefBool(@"general.widget_menu");

    // Switching modes must always bring the game back to its neutral
    // full-screen state: if the edge-swipe menu (menuView) is stuck open or
    // the root view is mid-scale, restore it. Otherwise the user is left
    // stranded on the scaled "edge swipe" screen with no way to close it.
    if (self.menuView && !self.menuView.hidden) {
        [self animateMenuScale:1 duration:0.25];
    }
    if (self.widgetPanelView) {
        self.widgetPanelView.hidden = YES;
        self.widgetPanelBackdrop.hidden = YES;
        [self widgetLayoutPanel:YES];
    }

    if (on) {
        self.edgeGesture.enabled = NO;
        [self setEdgeSwipeUIHidden:YES];
    } else {
        self.edgeGesture.enabled = self.savedEdgeGestureEnabled;
        [self setEdgeSwipeUIHidden:NO];
    }
}

#pragma mark - Data

- (void)widgetTick {
    if (!self.widgetView) return;

    BOOL widgetOn = getPrefBool(@"general.widget_menu");
    if (widgetOn != widgetLastMenuOn) {
        widgetLastMenuOn = widgetOn;
        [self updateWidgetMode];
    }

    BOOL menuOpen = self.menuView != nil && !self.menuView.hidden;
    if (widgetOn) {
        // The navigation menu has no close strip in widget mode, so an edge
        // swipe used to leave the game stuck at 0.7x scale. Keep the edge
        // recognizer off and snap the game back if it was already shifted.
        self.edgeGesture.enabled = NO;
        if (menuOpen || fabs(self.rootView.transform.a - 1.0) > 0.001) {
            [self animateMenuScale:1 duration:0.25];
        }
    }
    self.widgetView.hidden = !widgetOn || menuOpen;
    if (!widgetOn || menuOpen) return;

    // Adjustable backdrop: 0 = fully transparent, 80 = fairly dark
    CGFloat bgAlpha = MAX(0.0, MIN(0.8, getPrefFloat(@"general.widget_bg_opacity") / 100.0));
    self.widgetView.backgroundColor = [UIColor colorWithWhite:0 alpha:bgAlpha];

    TMWidgetDesign design = widgetCurrentDesign();
    BOOL horizontalDesign = widgetDesignIsHorizontal(design);
    BOOL lineDesign = widgetDesignIsLine(design);
    BOOL ringDesign = widgetDesignUsesRings(design);
    BOOL graphHeavyDesign = widgetDesignIsGraphHeavy(design);
    double graphWindow = widgetWindowSeconds();
    NSInteger visibleSamples = (NSInteger)MAX(6.0, MIN(240.0, lround(graphWindow / 0.5)));

    BOOL fpsOn = getPrefBool(@"general.widget_show_fps");
    BOOL low1On = getPrefBool(@"general.widget_show_low1");
    BOOL low01On = getPrefBool(@"general.widget_show_low01");
    BOOL frameTimeOn = getPrefBool(@"general.widget_show_frametime");
    BOOL fpsGraphOn = getPrefBool(@"general.widget_show_fps_graph");
    BOOL showTarget = getPrefBool(@"general.widget_show_target");
    double targetFps = MAX(1.0, widgetPrefDouble(@"general.widget_target_fps", 60.0));
    NSString *ramStyle = getPrefObject(@"general.widget_ram_style");
    if (![ramStyle isKindOfClass:[NSString class]]) ramStyle = @"none";

    widgetHasFrameStats = (tm_frame_timing_snapshot(graphWindow, 1, &widgetFrameStats) == 0);
    widgetHasLowStats = (tm_frame_timing_snapshot(widgetLowWindowSeconds(), widgetIncludeGenerated(), &widgetLowStats) == 0);

    double now = CACurrentMediaTime();

    // Network throughput is sampled at 1 Hz; ping is a background TCP probe.
    BOOL pingOn = getPrefBool(@"general.widget_show_ping");
    BOOL netOn = getPrefBool(@"general.widget_show_network");
    if (netOn && (widgetLastNetAt == 0.0 || now - widgetLastNetAt >= 1.0)) {
        tm_network_speed_t netStats;
        if (tm_network_speed(&netStats) == 0) {
            widgetNetDownBps = netStats.download_bps;
            widgetNetUpBps = netStats.upload_bps;
            widgetLastNetAt = now;
        }
    }
    if (pingOn && !widgetPingInFlight && (widgetLastPingAt == 0.0 || now - widgetLastPingAt >= 5.0)) {
        char host[256];
        int port = 443;
        widgetPingTarget(host, sizeof(host), &port);
        NSString *hostString = [NSString stringWithUTF8String:host] ?: @"1.1.1.1";
        widgetPingInFlight = YES;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            char target[256];
            if (![hostString getCString:target maxLength:sizeof(target) encoding:NSUTF8StringEncoding]) {
                strlcpy(target, "1.1.1.1", sizeof(target));
            }
            double ms = tm_network_ping_ms(target, port, 1200);
            dispatch_async(dispatch_get_main_queue(), ^{
                widgetPingMs = ms;
                widgetLastPingAt = CACurrentMediaTime();
                widgetPingInFlight = NO;
            });
        });
    }

    // FPS: frame-timing history is the source of truth; swap count is a
    // fallback while the ring buffer is still warming up.
    uint64_t swapCount = pojavSwapCount();
    double fps = -1.0;
    if (widgetHasFrameStats && widgetFrameStats.fps > 0.0) {
        fps = widgetFrameStats.fps;
    } else if (widgetLastFpsTime > 0) {
        double dt = now - widgetLastFpsTime;
        if (dt > 0.05) fps = (swapCount - widgetLastSwapCount) / dt;
    }
    widgetLastSwapCount = swapCount;
    widgetLastFpsTime = now;
    if (fpsOn && fps >= 0.0) {
        double shownFps = (double)lround(fps);
        self.widgetFpsLabel.text = [NSString stringWithFormat:@"FPS: %lu", (unsigned long)lround(fps)];
        self.widgetFpsLabel.textColor = widgetFpsColor(shownFps);
    }

    self.widgetLowLabel.hidden = !(low1On || low01On);
    if (!self.widgetLowLabel.hidden) {
        NSString *lowText = nil;
        double low1 = widgetLowFps();
        double low01 = widgetLow01Fps();
        if (low1On && low01On && low1 >= 0.0 && low01 >= 0.0) {
            lowText = [NSString stringWithFormat:@"1%% %lu  \u00B7  0.1%% %lu",
                       (unsigned long)lround(low1), (unsigned long)lround(low01)];
        } else if (low1On && low1 >= 0.0) {
            lowText = [NSString stringWithFormat:@"1%% low %lu", (unsigned long)lround(low1)];
        } else if (low01On && low01 >= 0.0) {
            lowText = [NSString stringWithFormat:@"0.1%% low %lu", (unsigned long)lround(low01)];
        }
        self.widgetLowLabel.text = lowText ?: @"1% low \u2013";
    }

    BOOL frametimeInRows = graphHeavyDesign || design == TMWidgetDesignCard || design == TMWidgetDesignTVBox;
    self.widgetFrametimeLabel.hidden = !(frameTimeOn && widgetHasFrameStats && !frametimeInRows);
    if (!self.widgetFrametimeLabel.hidden) {
        double ms = widgetFrameStats.last_frame_ms;
        if (ms > 0.0) {
            self.widgetFrametimeLabel.text = [NSString stringWithFormat:@"%.1f ms", ms];
            self.widgetFrametimeLabel.textColor = widgetFpsColor(ms > 0.0 ? 1000.0 / ms : 0.0);
        } else {
            self.widgetFrametimeLabel.text = @"FT \u2013";
            self.widgetFrametimeLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        }
    }

    BOOL graphOff = widgetGraphStyle() == kWidgetGraphOff;
    self.widgetFpsGraph.hidden = !(fpsOn && fpsGraphOn && !graphOff);
    if (!self.widgetFpsGraph.hidden) {
        self.widgetFpsGraph.graphStyle = widgetGraphStyle() == kWidgetGraphBars ? 1 : 0;
        self.widgetFpsGraph.useUsageThresholds = NO;
        self.widgetFpsGraph.visibleSamples = visibleSamples;
        self.widgetFpsGraph.baselineZero = YES;
        self.widgetFpsGraph.autoScale = YES;
        self.widgetFpsGraph.showTarget = showTarget;
        self.widgetFpsGraph.targetValue = targetFps;
        if (widgetHasFrameStats) [self.widgetFpsGraph addSample:fps];
    }

    // FG FPS: generated-frame rate reported by the FidelityFX bridge
    // (0 while frame generation is off or not yet producing frames).
    BOOL fgFpsOn = getPrefBool(@"general.widget_show_fgfps");
    if (fgFpsOn) {
        float fgStats[2] = {0.0f, 0.0f};
        ffxfg_get_frame_stats(fgStats);
        unsigned long genFps = fgStats[1] > 0.5f ? (unsigned long)lround(fgStats[1]) : 0;
        if (genFps > 0) {
            self.widgetFgFpsLabel.text = [NSString stringWithFormat:@"FG: +%lu", genFps];
            self.widgetFgFpsLabel.hidden = NO;
        } else {
            self.widgetFgFpsLabel.text = nil;
            self.widgetFgFpsLabel.hidden = YES;
        }
    } else {
        self.widgetFgFpsLabel.hidden = YES;
    }

    // CPU/GPU/temperature/battery: sample at ~1Hz when any unit is enabled
    BOOL cpuOn = getPrefBool(@"general.widget_show_cpu");
    BOOL gpuOn = getPrefBool(@"general.widget_show_gpu");
    BOOL tempOn = widgetTempSupported && getPrefBool(@"general.widget_show_temp");
    BOOL battOn = getPrefBool(@"general.widget_show_batt");
    NSString *cgStyle = getPrefObject(@"general.widget_cpu_style");
    if (![cgStyle isKindOfClass:[NSString class]]) cgStyle = @"percent";
    BOOL cgBars = [cgStyle isEqualToString:@"bars"];
    BOOL cgRing = [cgStyle isEqualToString:@"ring"];
    if (lineDesign) {
        cgBars = NO;
        cgRing = NO;
    } else if (horizontalDesign && ringDesign) {
        cgBars = NO;
        cgRing = YES;
    }

    if (cpuOn || gpuOn || tempOn || battOn) {
        double nowSys = CACurrentMediaTime();
        if (widgetSampleAt == 0 || nowSys - widgetSampleAt >= 0.9) {
            [self widgetSampleSystemUsage];
            widgetSampleAt = nowSys;
        }
    } else {
        widgetSampleAt = 0;
        widgetCpuAvg = -1.0;
        widgetGpuUsage = -1.0;
        widgetTempC = -1.0;
        widgetTempSource = TM_TEMP_SOURCE_NONE;
        widgetBattPct = -1.0;
        widgetBattCharging = -1;
        widgetCoreCount = 0;
    }

    // RAM: device used, launcher (app) used, total, free
    uint64_t totalBytes = NSProcessInfo.processInfo.physicalMemory;
    uint64_t usedBytes = 0;
    uint64_t appBytes = 0;
    vm_size_t pageSize = 0;
    host_page_size(mach_host_self(), &pageSize);
    if (pageSize > 0) {
        vm_statistics64_data_t vmStats;
        mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
        if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vmStats, &count) == KERN_SUCCESS) {
            uint64_t availableBytes = (vmStats.free_count + vmStats.inactive_count + vmStats.speculative_count) * pageSize;
            usedBytes = totalBytes > availableBytes ? totalBytes - availableBytes : 0;
        }
        task_vm_info_data_t taskInfo;
        mach_msg_type_number_t tcount = TASK_VM_INFO_COUNT;
        if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&taskInfo, &tcount) == KERN_SUCCESS) {
            appBytes = taskInfo.phys_footprint;
        }
    }
    uint64_t freeBytes = totalBytes > usedBytes ? totalBytes - usedBytes : 0;
    widgetMemTotalBytes = totalBytes;
    widgetMemUsedBytes = usedBytes;
    widgetMemAppBytes = appBytes;
    widgetMemFreeBytes = freeBytes;

    BOOL ramTextOn = [ramStyle isEqualToString:@"text"];
    BOOL ramBarOn = [ramStyle isEqualToString:@"bar"];
    self.widgetFpsLabel.hidden = !fpsOn;
    self.widgetRamLabel.hidden = !ramTextOn;
    self.widgetBarView.hidden = !ramBarOn;

    if (cpuOn || gpuOn) {
        if (!cgBars && !cgRing) {
            [self widgetUpdatePercentLabel:self.widgetCpuPercentLabel name:@"CPU" usage:widgetCpuAvg color:widgetCpuColor()];
            [self widgetUpdatePercentLabel:self.widgetGpuPercentLabel name:@"GPU" usage:widgetGpuUsage color:widgetGpuColor()];
        } else if (cgBars) {
            self.widgetCpuNameLabel.text = @"CPU";
            self.widgetGpuNameLabel.text = @"GPU";
            self.widgetCpuNameLabel.textColor = widgetUsageColor(widgetCpuAvg, widgetCpuColor());
            self.widgetGpuNameLabel.textColor = widgetUsageColor(widgetGpuUsage, widgetGpuColor());
            if (cpuOn) {
                if (widgetCpuAvg >= 0) {
                    [(TMWaveView *)self.widgetCpuBar addSample:widgetCpuAvg];
                    self.widgetCpuBarLabel.text = [NSString stringWithFormat:@"%d%%", (int)lround(widgetCpuAvg)];
                    self.widgetCpuBarLabel.textColor = widgetUsageColor(widgetCpuAvg, UIColor.whiteColor);
                } else {
                    [(TMWaveView *)self.widgetCpuBar clearSamples];
                    self.widgetCpuBarLabel.text = @"\u2013";
                    self.widgetCpuBarLabel.textColor = UIColor.whiteColor;
                }
            } else {
                [(TMWaveView *)self.widgetCpuBar clearSamples];
            }
            if (gpuOn) {
                if (widgetGpuUsage >= 0) {
                    [(TMWaveView *)self.widgetGpuBar addSample:widgetGpuUsage];
                    self.widgetGpuBarLabel.text = [NSString stringWithFormat:@"%d%%", (int)lround(widgetGpuUsage)];
                    self.widgetGpuBarLabel.textColor = widgetUsageColor(widgetGpuUsage, UIColor.whiteColor);
                } else {
                    [(TMWaveView *)self.widgetGpuBar clearSamples];
                    self.widgetGpuBarLabel.text = @"\u2013";
                    self.widgetGpuBarLabel.textColor = UIColor.whiteColor;
                }
            } else {
                [(TMWaveView *)self.widgetGpuBar clearSamples];
            }
        } else {
            [(TMUsageRingView *)self.widgetCpuRing setUsage:widgetCpuAvg >= 0 ? (CGFloat)(widgetCpuAvg / 100.0) : 0];
            [(TMUsageRingView *)self.widgetGpuRing setUsage:widgetGpuUsage >= 0 ? (CGFloat)(widgetGpuUsage / 100.0) : 0];
            self.widgetCpuRingLabel.text = @"CPU";
            self.widgetGpuRingLabel.text = @"GPU";
            self.widgetCpuRingLabel.textColor = widgetUsageColor(widgetCpuAvg, widgetCpuColor());
            self.widgetGpuRingLabel.textColor = widgetUsageColor(widgetGpuUsage, widgetGpuColor());
            self.widgetCpuRingPercentLabel.text = widgetCpuAvg >= 0
                ? [NSString stringWithFormat:@"%d%%", (int)lround(widgetCpuAvg)]
                : @"\u2013";
            self.widgetGpuRingPercentLabel.text = widgetGpuUsage >= 0
                ? [NSString stringWithFormat:@"%d%%", (int)lround(widgetGpuUsage)]
                : @"\u2013";
            self.widgetCpuRingPercentLabel.textColor = widgetUsageColor(widgetCpuAvg, UIColor.whiteColor);
            self.widgetGpuRingPercentLabel.textColor = widgetUsageColor(widgetGpuUsage, UIColor.whiteColor);
        }
    }
    self.widgetCpuPercentLabel.hidden = !(cpuOn && !cgBars && !cgRing);
    self.widgetGpuPercentLabel.hidden = !(gpuOn && !cgBars && !cgRing);
    self.widgetCpuNameLabel.hidden = !(cpuOn && cgBars);
    self.widgetCpuBar.hidden = !(cpuOn && cgBars);
    self.widgetGpuNameLabel.hidden = !(gpuOn && cgBars);
    self.widgetGpuBar.hidden = !(gpuOn && cgBars);
    self.widgetCpuRing.hidden = !(cpuOn && cgRing);
    self.widgetCpuRingLabel.hidden = !(cpuOn && cgRing);
    self.widgetCpuRingPercentLabel.hidden = !(cpuOn && cgRing);
    self.widgetGpuRing.hidden = !(gpuOn && cgRing);
    self.widgetGpuRingLabel.hidden = !(gpuOn && cgRing);
    self.widgetGpuRingPercentLabel.hidden = !(gpuOn && cgRing);

    if (ramTextOn) {
        self.widgetRamLabel.text = [NSString stringWithFormat:@"RAM %@ / %@",
            widgetFormatBytes(usedBytes), widgetFormatBytes(totalBytes)];
    }

    self.widgetTempLabel.hidden = !tempOn;
    if (tempOn) {
        id unitObj = getPrefObject(@"general.widget_temp_unit");
        BOOL useF = [unitObj isKindOfClass:[NSString class]] && [unitObj isEqualToString:@"f"];
        if (widgetTempC >= 0) {
            double v = useF ? widgetTempC * 9.0 / 5.0 + 32.0 : widgetTempC;
            NSString *prefix = widgetTempSource == TM_TEMP_SOURCE_BATTERY ? @"BAT TEMP" : @"TEMP";
            self.widgetTempLabel.text = [NSString stringWithFormat:@"%@ %.1f\u00B0%@", prefix, v, useF ? @"F" : @"C"];
            self.widgetTempLabel.textColor = widgetTemperatureColor(widgetTempC, widgetTempSource);
        } else {
            self.widgetTempLabel.text = @"TEMP \u2013";
            self.widgetTempLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        }
    }

    self.widgetBattLabel.hidden = !battOn;
    if (battOn) {
        if (widgetBattPct >= 0) {
            const char *plug = widgetBattCharging > 0 ? " \u26A1" : "";
            self.widgetBattLabel.text = [NSString stringWithFormat:@"BAT %d%%%s", (int)lround(widgetBattPct), plug];
            self.widgetBattLabel.textColor = widgetBatteryColor(widgetBattPct, widgetBattCharging);
        } else {
            self.widgetBattLabel.text = @"BAT \u2013";
            self.widgetBattLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        }
    }

    BOOL thermalOn = getPrefBool(@"general.widget_show_thermal");
    self.widgetThermalLabel.hidden = !thermalOn;
    if (thermalOn) {
        NSProcessInfoThermalState state = NSProcessInfo.processInfo.thermalState;
        self.widgetThermalLabel.text = [NSString stringWithFormat:@"THERMAL %@", widgetThermalName(state)];
        self.widgetThermalLabel.textColor = widgetThermalColor(state);
    }

    self.widgetPingLabel.hidden = !pingOn;
    if (pingOn) {
        if (widgetPingMs >= 0.0) {
            self.widgetPingLabel.text = [NSString stringWithFormat:@"PING %.0f ms", widgetPingMs];
            self.widgetPingLabel.textColor = widgetPingColor(widgetPingMs);
        } else {
            self.widgetPingLabel.text = @"PING \u2013";
            self.widgetPingLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
        }
    }

    self.widgetNetworkLabel.hidden = !netOn;
    if (netOn) {
        self.widgetNetworkLabel.text = [NSString stringWithFormat:@"\u2193%@  \u2191%@",
                                        widgetRateText(widgetNetDownBps), widgetRateText(widgetNetUpBps)];
        self.widgetNetworkLabel.textColor = [UIColor colorWithWhite:1 alpha:0.8];
    }

    // B4: Power saving mode
    BOOL lowPowerOn = getPrefBool(@"general.widget_show_lowpower");
    BOOL isLowPower = NSProcessInfo.processInfo.lowPowerModeEnabled;
    self.widgetLowPowerLabel.hidden = !lowPowerOn || !isLowPower;
    if (lowPowerOn && isLowPower) {
        self.widgetLowPowerLabel.text = @"\u26A1 LOW POWER";
    }

    // B5: Clock display (Island Time always carries a clock)
    BOOL clockOn = getPrefBool(@"general.widget_show_clock") || design == TMWidgetDesignIslandTime;
    self.widgetClockLabel.hidden = !clockOn;
    if (clockOn) {
        static NSDateFormatter *clockFormatter = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            clockFormatter = [[NSDateFormatter alloc] init];
            clockFormatter.dateFormat = @"HH:mm";
        });
        self.widgetClockLabel.text = [clockFormatter stringFromDate:[NSDate date]];
    }

    // Detail rows: used by the information-dense Huffdee-inspired designs.
    BOOL rowsActive = graphHeavyDesign || design == TMWidgetDesignCard || design == TMWidgetDesignTVBox;
    BOOL showCores = cpuOn && getPrefBool(@"general.widget_show_cores");
    NSInteger graphStyle = widgetGraphStyle();
    BOOL tempUseF = NO;
    id tempUnitObj = getPrefObject(@"general.widget_temp_unit");
    tempUseF = [tempUnitObj isKindOfClass:[NSString class]] && [tempUnitObj isEqualToString:@"f"];
    NSString *pingTargetText = widgetPrefString(@"general.widget_ping_target", @"1.1.1.1:443");

    for (TMMetricRowView *row in self.widgetDetailRows) {
        NSString *key = row.metricKey;
        BOOL visible = NO;
        BOOL graph = NO;
        BOOL cores = NO;
        NSString *value = @"\u2013";
        NSString *detail = @"";
        UIColor *valueColor = UIColor.whiteColor;
        UIColor *detailColor = [UIColor colorWithWhite:1 alpha:0.62];
        double sample = 0.0;
        double target = 0.0;
        BOOL hasSample = NO;

        if ([key isEqualToString:@"fps"]) {
            visible = fpsOn;
            graph = fpsGraphOn && graphStyle != kWidgetGraphOff;
            if (widgetHasFrameStats && widgetFrameStats.fps > 0.0) {
                double shown = (double)lround(widgetFrameStats.fps);
                value = [NSString stringWithFormat:@"%lu FPS", (unsigned long)lround(widgetFrameStats.fps)];
                valueColor = widgetFpsColor(shown);
                sample = widgetFrameStats.fps;
                target = targetFps;
                hasSample = YES;
            }
            double l1 = widgetLowFps();
            double l01 = widgetLow01Fps();
            if (low1On && l1 >= 0.0) detail = [NSString stringWithFormat:@"1%% %lu", (unsigned long)lround(l1)];
            if (low01On && l01 >= 0.0) detail = detail.length ? [NSString stringWithFormat:@"%@  \u00B7  0.1%% %lu", detail, (unsigned long)lround(l01)] : [NSString stringWithFormat:@"0.1%% %lu", (unsigned long)lround(l01)];
            NSString *mode = widgetPrefString(@"general.widget_low_mode", @"average");
            if (detail.length > 0) {
                detail = [detail stringByAppendingFormat:@"  %@", [mode isEqualToString:@"percentile"] ? @"p99" : @"avg"];
            }
        } else if ([key isEqualToString:@"frametime"]) {
            visible = frameTimeOn && widgetHasFrameStats;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetHasFrameStats && widgetFrameStats.last_frame_ms > 0.0) {
                double ms = widgetFrameStats.last_frame_ms;
                value = [NSString stringWithFormat:@"%.1f ms", ms];
                valueColor = widgetFpsColor(ms > 0.0 ? 1000.0 / ms : 0.0);
                detail = [NSString stringWithFormat:@"MIN %.1f  MAX %.1f", widgetFrameStats.min_frame_ms, widgetFrameStats.max_frame_ms];
                sample = ms;
                target = 1000.0 / targetFps;
                hasSample = YES;
            }
        } else if ([key isEqualToString:@"cpu"]) {
            visible = cpuOn;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetCpuAvg >= 0.0) {
                value = [NSString stringWithFormat:@"%d%%", (int)lround(widgetCpuAvg)];
                valueColor = widgetUsageColor(widgetCpuAvg, widgetCpuColor());
                sample = widgetCpuAvg;
                hasSample = YES;
            }
            if (widgetCoreCount > 0) detail = [NSString stringWithFormat:@"%d cores", widgetCoreCount];
        } else if ([key isEqualToString:@"cores"]) {
            visible = showCores && widgetCoreCount > 0;
            cores = visible;
            if (visible) {
                double sum = 0.0;
                double maxValue = 0.0;
                for (int i = 0; i < widgetCoreCount; i++) {
                    if (widgetCores[i] >= 0.0) sum += widgetCores[i];
                    if (widgetCores[i] > maxValue) maxValue = widgetCores[i];
                }
                value = [NSString stringWithFormat:@"%d C", widgetCoreCount];
                detail = [NSString stringWithFormat:@"AVG %.0f%%  PEAK %.0f%%", sum / MAX(1, widgetCoreCount), maxValue];
                valueColor = widgetUsageColor(maxValue, widgetCpuColor());
                [row.coresView setCoreValues:widgetCores count:widgetCoreCount];
            }
        } else if ([key isEqualToString:@"gpu"]) {
            visible = gpuOn;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetGpuUsage >= 0.0) {
                value = [NSString stringWithFormat:@"%d%%", (int)lround(widgetGpuUsage)];
                valueColor = widgetUsageColor(widgetGpuUsage, widgetGpuColor());
                sample = widgetGpuUsage;
                hasSample = YES;
            }
        } else if ([key isEqualToString:@"ram"]) {
            BOOL ramOn = ramTextOn || ramBarOn;
            visible = ramOn;
            graph = graphStyle != kWidgetGraphOff;
            if (ramOn) {
                value = [NSString stringWithFormat:@"%@ / %@", widgetFormatBytes(usedBytes), widgetFormatBytes(totalBytes)];
                detail = [NSString stringWithFormat:@"APP %@  FREE %@", widgetFormatBytes(appBytes), widgetFormatBytes(freeBytes)];
                sample = totalBytes > 0 ? (double)usedBytes * 100.0 / (double)totalBytes : 0.0;
                hasSample = YES;
            }
        } else if ([key isEqualToString:@"temp"]) {
            visible = tempOn;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetTempC >= 0.0) {
                double displayTemp = tempUseF ? widgetTempC * 9.0 / 5.0 + 32.0 : widgetTempC;
                value = [NSString stringWithFormat:@"%.1f\u00B0%@", displayTemp, tempUseF ? @"F" : @"C"];
                valueColor = widgetTemperatureColor(widgetTempC, widgetTempSource);
                detail = widgetTempSource == TM_TEMP_SOURCE_BATTERY ? @"BATTERY SENSOR" : @"SOC SENSOR";
                sample = displayTemp;
                hasSample = YES;
            }
        } else if ([key isEqualToString:@"batt"]) {
            visible = battOn;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetBattPct >= 0.0) {
                value = [NSString stringWithFormat:@"%d%%", (int)lround(widgetBattPct)];
                valueColor = widgetBatteryColor(widgetBattPct, widgetBattCharging);
                detail = widgetBattCharging > 0 ? @"CHARGING" : @"ON BATTERY";
                sample = widgetBattPct;
                hasSample = YES;
            }
        } else if ([key isEqualToString:@"thermal"]) {
            visible = thermalOn;
            NSProcessInfoThermalState state = NSProcessInfo.processInfo.thermalState;
            value = widgetThermalName(state);
            valueColor = widgetThermalColor(state);
            detail = @"THERMAL STATE";
        } else if ([key isEqualToString:@"ping"]) {
            visible = pingOn;
            graph = graphStyle != kWidgetGraphOff;
            if (widgetPingMs >= 0.0) {
                value = [NSString stringWithFormat:@"%.0f ms", widgetPingMs];
                valueColor = widgetPingColor(widgetPingMs);
                sample = widgetPingMs;
                hasSample = YES;
            } else {
                value = @"PING \u2013";
            }
            detail = [NSString stringWithFormat:@"TCP %@", pingTargetText];
        } else if ([key isEqualToString:@"net"]) {
            visible = netOn;
            graph = graphStyle != kWidgetGraphOff;
            value = [NSString stringWithFormat:@"\u2193%@  \u2191%@", widgetRateText(widgetNetDownBps), widgetRateText(widgetNetUpBps)];
            detail = @"NETWORK THROUGHPUT";
            if (widgetNetDownBps >= 0.0) {
                sample = widgetNetDownBps;
                hasSample = YES;
            }
        }

        if (!rowsActive) visible = NO;
        row.hidden = !visible;
        if (!visible) continue;
        row.showGraph = graph;
        row.showCores = cores;
        row.graphView.hidden = !graph;
        row.coresView.hidden = !cores;
        if (graph) {
            [row prepareGraphStyle:graphStyle hue:widgetGraphHue(key) thresholds:([key isEqualToString:@"cpu"] || [key isEqualToString:@"gpu"] || [key isEqualToString:@"ram"]) visible:visibleSamples];
            row.graphView.showTarget = ([key isEqualToString:@"fps"] || [key isEqualToString:@"frametime"]) && showTarget;
            row.graphView.targetValue = target;
            row.graphView.baselineZero = ![key isEqualToString:@"temp"] && ![key isEqualToString:@"ping"] && ![key isEqualToString:@"frametime"];
            if (hasSample) [row.graphView addSample:sample];
        }
        [row updateValue:value color:valueColor detail:detail detailColor:detailColor];
    }

    if (rowsActive) {
        self.widgetFpsLabel.hidden = YES;
        self.widgetLowLabel.hidden = YES;
        self.widgetFrametimeLabel.hidden = YES;
        self.widgetFpsGraph.hidden = YES;
        self.widgetRamLabel.hidden = YES;
        self.widgetBarView.hidden = YES;
        self.widgetTempLabel.hidden = YES;
        self.widgetBattLabel.hidden = YES;
        self.widgetThermalLabel.hidden = YES;
        self.widgetPingLabel.hidden = YES;
        self.widgetNetworkLabel.hidden = YES;
        self.widgetFgFpsLabel.hidden = YES;
        self.widgetCpuPercentLabel.hidden = YES;
        self.widgetGpuPercentLabel.hidden = YES;
        self.widgetCpuNameLabel.hidden = YES;
        self.widgetGpuNameLabel.hidden = YES;
        self.widgetCpuBar.hidden = YES;
        self.widgetGpuBar.hidden = YES;
        self.widgetCpuRing.hidden = YES;
        self.widgetGpuRing.hidden = YES;
        self.widgetCpuRingLabel.hidden = YES;
        self.widgetGpuRingLabel.hidden = YES;
        self.widgetCpuRingPercentLabel.hidden = YES;
        self.widgetGpuRingPercentLabel.hidden = YES;
    } else if (lineDesign) {
        self.widgetFpsGraph.hidden = YES;
        self.widgetBarView.hidden = YES;
        self.widgetCpuNameLabel.hidden = YES;
        self.widgetGpuNameLabel.hidden = YES;
        self.widgetCpuBar.hidden = YES;
        self.widgetGpuBar.hidden = YES;
        self.widgetCpuRing.hidden = YES;
        self.widgetGpuRing.hidden = YES;
        self.widgetCpuRingLabel.hidden = YES;
        self.widgetGpuRingLabel.hidden = YES;
        self.widgetCpuRingPercentLabel.hidden = YES;
        self.widgetGpuRingPercentLabel.hidden = YES;
        self.widgetCpuPercentLabel.hidden = !cpuOn;
        self.widgetGpuPercentLabel.hidden = !gpuOn;
    }

    if (rowsActive) {
        [self widgetLayoutDetailDesign:design];
        return;
    }
    if (design == TMWidgetDesignSimpleSleek || design == TMWidgetDesignSleek) {
        [self widgetLayoutSleekDesign:design
                            usedBytes:usedBytes appBytes:appBytes
                            freeBytes:freeBytes totalBytes:totalBytes];
        return;
    }
    if (horizontalDesign) {
        [self widgetLayoutHorizontalDesign:design line:lineDesign
                                 usedBytes:usedBytes appBytes:appBytes
                                 freeBytes:freeBytes totalBytes:totalBytes];
        return;
    }

    // Tight layout: size widget to content
    CGFloat xPad = 8;
    CGFloat yPad = 6;
    CGFloat barH = 18;
    CGFloat minBarW = 150;
    self.widgetFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
    self.widgetLowLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetFrametimeLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetFgFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.widgetRamLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
    self.widgetTempLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
    self.widgetBattLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
    self.widgetThermalLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.widgetPingLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.widgetNetworkLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.widgetClockLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.widgetLowPowerLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.widgetCpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    self.widgetGpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    CGFloat contentW = 0;
    if (fpsOn) {
        contentW = MAX(contentW, ceil([self.widgetFpsLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 15)].width));
    }
    if (!self.widgetLowLabel.hidden) {
        contentW = MAX(contentW, ceil([self.widgetLowLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width));
    }
    if (!self.widgetFrametimeLabel.hidden) {
        contentW = MAX(contentW, ceil([self.widgetFrametimeLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width));
    }
    if (!self.widgetFpsGraph.hidden) {
        contentW = MAX(contentW, minBarW);
    }
    if (fgFpsOn) {
        contentW = MAX(contentW, ceil([self.widgetFgFpsLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 13)].width));
    }
    if (ramTextOn) {
        contentW = MAX(contentW, ceil([self.widgetRamLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (ramBarOn) {
        contentW = MAX(contentW, minBarW);
    }
    if (tempOn) {
        contentW = MAX(contentW, ceil([self.widgetTempLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (battOn) {
        contentW = MAX(contentW, ceil([self.widgetBattLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (!self.widgetThermalLabel.hidden) {
        contentW = MAX(contentW, ceil([self.widgetThermalLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (!self.widgetPingLabel.hidden) {
        contentW = MAX(contentW, ceil([self.widgetPingLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (!self.widgetNetworkLabel.hidden) {
        contentW = MAX(contentW, ceil([self.widgetNetworkLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (lowPowerOn && isLowPower) {
        contentW = MAX(contentW, ceil([self.widgetLowPowerLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (clockOn) {
        contentW = MAX(contentW, ceil([self.widgetClockLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width));
    }
    if (cpuOn || gpuOn) {
        if (!cgBars && !cgRing) {
            CGFloat w1 = cpuOn ? ceil([self.widgetCpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width) : 0;
            CGFloat w2 = gpuOn ? ceil([self.widgetGpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width) : 0;
            if (w1 + w2 > 0) {
                contentW = MAX(contentW, w1 + w2 + (cpuOn && gpuOn ? 10 : 0));
            }
        } else if (cgBars) {
            contentW = MAX(contentW, 170);
        } else {
            NSInteger n = (cpuOn ? 1 : 0) + (gpuOn ? 1 : 0);
            if (n > 0) {
                contentW = MAX(contentW, 42 * n + 14 * (n - 1));
            }
        }
    }
    CGFloat widgetW = contentW + xPad * 2;
    CGFloat barW = widgetW - xPad * 2;

    CGFloat nameW = 20;
    CGFloat nameGap = 6;
    CGFloat cgBarW = barW - nameW - nameGap;
    if (cgBars) {
        self.widgetCpuBarLabel.hidden = cgBarW < 46;
        self.widgetGpuBarLabel.hidden = cgBarW < 46;
    }

    CGFloat y = yPad;
    if (fpsOn) {
        self.widgetFpsLabel.frame = CGRectMake(xPad, y, barW, 15);
        y += 17;
    }
    if (!self.widgetLowLabel.hidden) {
        self.widgetLowLabel.frame = CGRectMake(xPad, y, barW, 11);
        y += 13;
    }
    if (!self.widgetFrametimeLabel.hidden) {
        self.widgetFrametimeLabel.frame = CGRectMake(xPad, y, barW, 11);
        y += 13;
    }
    if (!self.widgetFpsGraph.hidden) {
        self.widgetFpsGraph.frame = CGRectMake(xPad, y, barW, 22);
        y += 24;
    }
    if (fgFpsOn && !self.widgetFgFpsLabel.hidden) {
        self.widgetFgFpsLabel.frame = CGRectMake(xPad, y, barW, 13);
        y += 15;
    }
    if (ramBarOn) {
        self.widgetBarView.frame = CGRectMake(xPad, y, barW, barH);
        [self widgetLayoutBarWithWidth:barW height:barH
            usedBytes:usedBytes appBytes:appBytes usedFrac:MIN(1.0, (CGFloat)usedBytes / MAX(totalBytes, 1))
            freeBytes:freeBytes totalBytes:totalBytes];
        y += barH + 5;
    } else if (ramTextOn) {
        self.widgetRamLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (tempOn) {
        self.widgetTempLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (battOn) {
        self.widgetBattLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (!self.widgetThermalLabel.hidden) {
        self.widgetThermalLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (!self.widgetPingLabel.hidden) {
        self.widgetPingLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (!self.widgetNetworkLabel.hidden) {
        self.widgetNetworkLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    // B4: Low power mode
    if (lowPowerOn && isLowPower) {
        self.widgetLowPowerLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    // B5: Clock
    if (clockOn) {
        self.widgetClockLabel.frame = CGRectMake(xPad, y, barW, 14);
        y += 16;
    }

    if (cpuOn || gpuOn) {
        if (!cgBars && !cgRing) {
            CGFloat px = xPad;
            if (cpuOn) {
                CGFloat w = ceil([self.widgetCpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width);
                self.widgetCpuPercentLabel.frame = CGRectMake(px, y, w, 13);
                px += w + 10;
            }
            if (gpuOn) {
                CGFloat w = ceil([self.widgetGpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width);
                self.widgetGpuPercentLabel.frame = CGRectMake(px, y, w, 13);
            }
            y += 15;
        } else if (cgBars) {
            CGFloat waveH = 32;
            if (cpuOn) {
                self.widgetCpuNameLabel.frame = CGRectMake(xPad, y, nameW, 8);
                self.widgetCpuBar.frame = CGRectMake(xPad + nameW + nameGap, y + 8, cgBarW, waveH);
                self.widgetCpuBarLabel.frame = CGRectMake(cgBarW - 46, 1, 44, 8);
                y += 8 + waveH + 4;
            }
            if (gpuOn) {
                self.widgetGpuNameLabel.frame = CGRectMake(xPad, y, nameW, 8);
                self.widgetGpuBar.frame = CGRectMake(xPad + nameW + nameGap, y + 8, cgBarW, waveH);
                self.widgetGpuBarLabel.frame = CGRectMake(cgBarW - 46, 1, 44, 8);
                y += 8 + waveH + 4;
            }
        } else {
            CGFloat ringD = 42;
            if (cpuOn) {
                self.widgetCpuRing.frame = CGRectMake(xPad, y, ringD, ringD);
                self.widgetCpuRingPercentLabel.frame = CGRectMake(xPad + 3, y + 11, ringD - 6, 18);
                self.widgetCpuRingLabel.frame = CGRectMake(xPad - 6, y + ringD, ringD + 12, 9);
            }
            if (gpuOn) {
                CGFloat gx = cpuOn ? xPad + ringD + 14 : xPad;
                self.widgetGpuRing.frame = CGRectMake(gx, y, ringD, ringD);
                self.widgetGpuRingPercentLabel.frame = CGRectMake(gx + 3, y + 11, ringD - 6, 18);
                self.widgetGpuRingLabel.frame = CGRectMake(gx - 6, y + ringD, ringD + 12, 9);
            }
            y += ringD + 11;
        }
    }
    CGFloat height = y + yPad - 5;

    BOOL anyContentOn = fpsOn || !self.widgetLowLabel.hidden || !self.widgetFrametimeLabel.hidden || !self.widgetFpsGraph.hidden ||
                        (fgFpsOn && !self.widgetFgFpsLabel.hidden) || ramTextOn || ramBarOn || tempOn || battOn ||
                        !self.widgetThermalLabel.hidden || !self.widgetPingLabel.hidden || !self.widgetNetworkLabel.hidden ||
                        (lowPowerOn && isLowPower) || clockOn || cpuOn || gpuOn;
    if (!anyContentOn) {
        // Nothing enabled yet: keep a visible tile instead of an invisible sliver
        self.widgetEmptyIcon.hidden = NO;
        self.widgetEmptyIcon.frame = CGRectMake((kWidgetMinW - 26) / 2, 9, 26, 26);
        widgetW = kWidgetMinW;
        height = 44;
    } else {
        self.widgetEmptyIcon.hidden = YES;
    }

    CGRect vf = self.widgetView.frame;
    vf.size = CGSizeMake(widgetW, height);
    CGFloat wscale = widgetPrefScale();
    self.widgetView.transform = CGAffineTransformIdentity;
    self.widgetView.frame = vf;
    self.widgetView.transform = CGAffineTransformMakeScale(wscale, wscale);
    CGSize par = self.view.bounds.size;
    [self widgetSetCenter:CGPointMake(par.width * widgetNormX, par.height * widgetNormY)];
}

- (void)widgetCommitSize:(CGSize)size {
    CGRect vf = self.widgetView.frame;
    vf.size = size;
    CGFloat wscale = widgetPrefScale();
    self.widgetView.transform = CGAffineTransformIdentity;
    self.widgetView.frame = vf;
    self.widgetView.transform = CGAffineTransformMakeScale(wscale, wscale);
    CGSize par = self.view.bounds.size;
    [self widgetSetCenter:CGPointMake(par.width * widgetNormX, par.height * widgetNormY)];
}

- (void)widgetLayoutDetailDesign:(TMWidgetDesign)design {
    CGFloat xPad = 8;
    CGFloat yPad = 6;
    CGFloat width = 240;
    if (design == TMWidgetDesignSleekSide || design == TMWidgetDesignTVSide) width = 270;
    else if (design == TMWidgetDesignTVBox) width = 300;
    else if (design == TMWidgetDesignPerformance) width = 250;
    else if (design == TMWidgetDesignCard) width = 245;

    CGFloat y = yPad;
    BOOL hasContent = NO;
    if (!self.widgetClockLabel.hidden) {
        self.widgetClockLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 12);
        y += 14;
        hasContent = YES;
    }
    if (!self.widgetLowPowerLabel.hidden) {
        self.widgetLowPowerLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 12);
        y += 14;
        hasContent = YES;
    }
    for (TMMetricRowView *row in self.widgetDetailRows) {
        if (row.hidden) continue;
        CGFloat rowH = [row preferredHeight];
        row.frame = CGRectMake(xPad, y, width - xPad * 2, rowH);
        y += rowH + 3;
        hasContent = YES;
    }
    if (!hasContent) {
        self.widgetEmptyIcon.hidden = NO;
        self.widgetEmptyIcon.frame = CGRectMake((kWidgetMinW - 26) / 2, 9, 26, 26);
        [self widgetCommitSize:CGSizeMake(kWidgetMinW, 44)];
        return;
    }
    self.widgetEmptyIcon.hidden = YES;
    [self widgetCommitSize:CGSizeMake(width, y + yPad - 3)];
}

- (void)widgetLayoutLineDesign:(TMWidgetDesign)design {
    BOOL cpuOn = getPrefBool(@"general.widget_show_cpu");
    BOOL gpuOn = getPrefBool(@"general.widget_show_gpu");
    BOOL tempOn = widgetTempSupported && getPrefBool(@"general.widget_show_temp");
    BOOL battOn = getPrefBool(@"general.widget_show_batt");
    BOOL clockOn = getPrefBool(@"general.widget_show_clock") || design == TMWidgetDesignIslandTime;
    BOOL lowPowerOn = getPrefBool(@"general.widget_show_lowpower") && NSProcessInfo.processInfo.lowPowerModeEnabled;
    BOOL fgOn = getPrefBool(@"general.widget_show_fgfps") && !self.widgetFgFpsLabel.hidden;

    self.widgetFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    self.widgetLowLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightMedium];
    self.widgetFrametimeLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightMedium];
    self.widgetCpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
    self.widgetGpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
    self.widgetTempLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetBattLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetRamLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetThermalLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetPingLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetNetworkLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetClockLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetLowPowerLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightBold];
    self.widgetFgFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightMedium];

    NSMutableArray<UIView *> *items = [NSMutableArray array];
    if (!self.widgetFpsLabel.hidden) [items addObject:self.widgetFpsLabel];
    if (cpuOn) [items addObject:self.widgetCpuPercentLabel];
    if (gpuOn) [items addObject:self.widgetGpuPercentLabel];
    if (tempOn) [items addObject:self.widgetTempLabel];
    if (battOn) [items addObject:self.widgetBattLabel];
    if (!self.widgetThermalLabel.hidden) [items addObject:self.widgetThermalLabel];
    if (!self.widgetPingLabel.hidden) [items addObject:self.widgetPingLabel];
    if (!self.widgetNetworkLabel.hidden) [items addObject:self.widgetNetworkLabel];
    if (!self.widgetRamLabel.hidden) [items addObject:self.widgetRamLabel];
    if (!self.widgetLowLabel.hidden) [items addObject:self.widgetLowLabel];
    if (!self.widgetFrametimeLabel.hidden) [items addObject:self.widgetFrametimeLabel];
    if (clockOn) [items addObject:self.widgetClockLabel];
    if (fgOn) [items addObject:self.widgetFgFpsLabel];
    if (lowPowerOn) [items addObject:self.widgetLowPowerLabel];

    if (items.count == 0) {
        self.widgetEmptyIcon.hidden = NO;
        self.widgetEmptyIcon.frame = CGRectMake((kWidgetMinW - 26) / 2, 9, 26, 26);
        [self widgetCommitSize:CGSizeMake(kWidgetMinW, 44)];
        return;
    }

    CGFloat xPad = 8;
    CGFloat gap = 7;
    CGFloat total = 0;
    NSMutableArray<NSNumber *> *widths = [NSMutableArray array];
    for (UIView *item in items) {
        CGFloat w = ceil([item sizeThatFits:CGSizeMake(CGFLOAT_MAX, 15)].width);
        w = MAX(20, w);
        [widths addObject:@(w)];
        total += w;
    }
    total += gap * (items.count - 1);
    CGFloat maxW = 390;
    CGFloat width = MAX(kWidgetMinW, xPad * 2 + total);
    CGFloat available = MAX(80, maxW - xPad * 2 - gap * (items.count - 1));
    if (total > available) total = available;
    width = xPad * 2 + total + gap * (items.count - 1);
    width = MIN(maxW, MAX(kWidgetMinW, width));

    CGFloat x = xPad;
    CGFloat baseTotal = 0;
    for (NSNumber *n in widths) baseTotal += n.doubleValue;
    CGFloat shrink = baseTotal > 0 ? total / baseTotal : 1.0;
    for (NSUInteger i = 0; i < items.count; i++) {
        UIView *item = items[i];
        CGFloat w = widths[i].doubleValue * shrink;
        item.frame = CGRectMake(x, 5, w, 15);
        x += w + gap;
    }
    self.widgetEmptyIcon.hidden = YES;
    [self widgetCommitSize:CGSizeMake(width, 25)];
}

- (void)widgetLayoutSleekDesign:(TMWidgetDesign)design
                      usedBytes:(uint64_t)usedBytes appBytes:(uint64_t)appBytes
                      freeBytes:(uint64_t)freeBytes totalBytes:(uint64_t)totalBytes {
    CGFloat xPad = 8.0;
    CGFloat gap = 8.0;
    CGFloat ringD = design == TMWidgetDesignSleek ? 46.0 : 40.0;
    CGFloat fpsH = design == TMWidgetDesignSleek ? 26.0 : 22.0;
    CGFloat yTop = 3.0;

    BOOL cpuOn = !self.widgetCpuRing.hidden;
    BOOL gpuOn = !self.widgetGpuRing.hidden;
    BOOL tempOn = !self.widgetTempLabel.hidden;
    BOOL battOn = !self.widgetBattLabel.hidden;
    BOOL thermalOn = !self.widgetThermalLabel.hidden;
    BOOL pingOn = !self.widgetPingLabel.hidden;
    BOOL netOn = !self.widgetNetworkLabel.hidden;
    BOOL clockOn = !self.widgetClockLabel.hidden;
    BOOL lowPowerOn = !self.widgetLowPowerLabel.hidden;
    BOOL fgOn = !self.widgetFgFpsLabel.hidden;
    BOOL fpsOn = !self.widgetFpsLabel.hidden;
    BOOL lowOn = !self.widgetLowLabel.hidden;
    BOOL ftOn = !self.widgetFrametimeLabel.hidden;
    BOOL ramTextOn = !self.widgetRamLabel.hidden;
    BOOL ramBarOn = !self.widgetBarView.hidden;
    BOOL graphOn = !self.widgetFpsGraph.hidden;

    self.widgetCpuRingLabel.hidden = YES;
    self.widgetGpuRingLabel.hidden = YES;
    self.widgetCpuPercentLabel.hidden = !cpuOn;
    self.widgetGpuPercentLabel.hidden = !gpuOn;
    self.widgetCpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightBold];
    self.widgetGpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightBold];
    self.widgetCpuPercentLabel.attributedText = nil;
    self.widgetGpuPercentLabel.attributedText = nil;
    self.widgetCpuPercentLabel.textColor = widgetCpuColor();
    self.widgetGpuPercentLabel.textColor = widgetGpuColor();
    self.widgetCpuPercentLabel.text = @"CPU";
    self.widgetGpuPercentLabel.text = @"GPU";

    self.widgetFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:(design == TMWidgetDesignSleek ? 22.0 : 18.0) weight:UIFontWeightBold];
    self.widgetLowLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
    self.widgetFrametimeLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightMedium];
    self.widgetTempLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
    self.widgetRamLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightMedium];

    CGFloat cpuLabelW = cpuOn ? ceil([self.widgetCpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width) : 0.0;
    CGFloat tempW = tempOn ? ceil([self.widgetTempLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width) : 0.0;
    CGFloat cpuTextW = MAX(cpuLabelW, tempW);
    CGFloat cpuGroupW = cpuOn ? ringD + (cpuTextW > 0.0 ? 6.0 + cpuTextW : 0.0) : cpuTextW;

    CGFloat gpuLabelW = gpuOn ? ceil([self.widgetGpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width) : 0.0;
    CGFloat gpuGroupW = gpuOn ? gpuLabelW + 6.0 + ringD : 0.0;

    CGFloat fpsW = fpsOn ? ceil([self.widgetFpsLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 24)].width) : 0.0;
    CGFloat lowW = lowOn ? ceil([self.widgetLowLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width) : 0.0;
    CGFloat ftW = ftOn ? ceil([self.widgetFrametimeLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width) : 0.0;
    CGFloat centerW = MAX(fpsW, MAX(lowW, ftW));

    CGFloat centerBottom = 0.0;
    if (fpsOn) centerBottom = fpsH;
    CGFloat centerCursor = fpsOn ? fpsH : 5.0;
    if (lowOn) {
        centerCursor += 12.0;
        centerBottom = MAX(centerBottom, centerCursor);
    }
    if (ftOn) {
        centerCursor += 12.0;
        centerBottom = MAX(centerBottom, centerCursor);
    }
    BOOL hasCenter = fpsOn || lowOn || ftOn;
    BOOL hasSide = cpuOn || gpuOn || tempOn;
    CGFloat rowH = hasSide ? ringD + 4.0 : 4.0;
    if (hasCenter) rowH = MAX(rowH, centerBottom + 1.0);

    NSMutableArray<UILabel *> *extras = [NSMutableArray array];
    if (battOn) [extras addObject:self.widgetBattLabel];
    if (thermalOn) [extras addObject:self.widgetThermalLabel];
    if (pingOn) [extras addObject:self.widgetPingLabel];
    if (netOn) [extras addObject:self.widgetNetworkLabel];
    if (clockOn) [extras addObject:self.widgetClockLabel];
    if (lowPowerOn) [extras addObject:self.widgetLowPowerLabel];
    if (fgOn) [extras addObject:self.widgetFgFpsLabel];
    for (UILabel *label in extras) {
        label.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    }
    CGFloat extrasW = 0.0;
    for (UILabel *label in extras) {
        extrasW += ceil([label sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
    }
    if (extras.count > 1) extrasW += gap * (extras.count - 1);

    CGFloat width = xPad * 2.0 + cpuGroupW + gpuGroupW + centerW + gap * 2.0;
    width = MAX(width, MIN(390.0, xPad * 2.0 + extrasW));
    if (ramTextOn) {
        CGFloat ramW = ceil([self.widgetRamLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        width = MAX(width, MIN(390.0, xPad * 2.0 + ramW));
    }
    width = MIN(390.0, MAX(kWidgetMinW, width));

    BOOL hasExtra = extras.count > 0 || ramTextOn || ramBarOn || graphOn;
    if (!hasCenter && !hasSide && !hasExtra) {
        self.widgetEmptyIcon.hidden = NO;
        self.widgetEmptyIcon.frame = CGRectMake((kWidgetMinW - 26) / 2, 9, 26, 26);
        [self widgetCommitSize:CGSizeMake(kWidgetMinW, 44)];
        return;
    }
    self.widgetEmptyIcon.hidden = YES;

    CGFloat x = xPad;
    if (cpuOn) {
        self.widgetCpuRing.frame = CGRectMake(x, yTop + 1.0, ringD, ringD);
        self.widgetCpuRingPercentLabel.frame = CGRectMake(x + 3.0, yTop + (ringD - 16.0) / 2.0, ringD - 6.0, 16.0);
        x += ringD + 6.0;
        if (cpuTextW > 0.0) {
            self.widgetCpuPercentLabel.frame = CGRectMake(x, yTop + 1.0, cpuTextW, 12.0);
            if (tempOn) {
                self.widgetTempLabel.frame = CGRectMake(x, yTop + 15.0, cpuTextW, 12.0);
            }
        }
    } else if (tempOn) {
        self.widgetTempLabel.frame = CGRectMake(x, yTop + 13.0, tempW, 12.0);
    }

    CGFloat rightX = width - xPad - gpuGroupW;
    if (gpuOn) {
        CGFloat gx = rightX;
        if (gpuLabelW > 0.0) {
            self.widgetGpuPercentLabel.frame = CGRectMake(gx, yTop + 1.0, gpuLabelW, 12.0);
            gx += gpuLabelW + 6.0;
        }
        self.widgetGpuRing.frame = CGRectMake(gx, yTop + 1.0, ringD, ringD);
        self.widgetGpuRingPercentLabel.frame = CGRectMake(gx + 3.0, yTop + (ringD - 16.0) / 2.0, ringD - 6.0, 16.0);
    }

    CGFloat centerAreaX = xPad + cpuGroupW + gap;
    CGFloat centerAreaW = width - xPad * 2.0 - cpuGroupW - gpuGroupW - gap * 2.0;
    if (centerAreaW < centerW) centerAreaW = centerW;
    CGFloat cx = centerAreaX + MAX(0.0, (centerAreaW - centerW) / 2.0);
    if (fpsOn) {
        self.widgetFpsLabel.frame = CGRectMake(cx, 1.0, centerW, fpsH);
    }
    CGFloat cy = fpsOn ? fpsH : 5.0;
    if (lowOn) {
        self.widgetLowLabel.frame = CGRectMake(cx, cy, centerW, 11.0);
        cy += 12.0;
    }
    if (ftOn) {
        self.widgetFrametimeLabel.frame = CGRectMake(cx, cy, centerW, 11.0);
    }

    CGFloat extraY = rowH + 1.0;
    if (ramBarOn) {
        self.widgetBarView.frame = CGRectMake(xPad, extraY, width - xPad * 2.0, 18.0);
        [self widgetLayoutBarWithWidth:width - xPad * 2.0 height:18.0
            usedBytes:usedBytes appBytes:appBytes
            usedFrac:MIN(1.0, (CGFloat)usedBytes / MAX(totalBytes, 1))
            freeBytes:freeBytes totalBytes:totalBytes];
        extraY += 22.0;
    } else if (ramTextOn) {
        self.widgetRamLabel.frame = CGRectMake(xPad, extraY, width - xPad * 2.0, 12.0);
        extraY += 14.0;
    }

    if (extras.count > 0) {
        CGFloat lineX = xPad;
        CGFloat lineY = extraY;
        for (UILabel *label in extras) {
            CGFloat w = ceil([label sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
            if (lineX > xPad && lineX + w > width - xPad) {
                lineX = xPad;
                lineY += 13.0;
            }
            label.frame = CGRectMake(lineX, lineY, w, 12.0);
            lineX += w + gap;
        }
        extraY = lineY + 13.0;
    }

    if (graphOn) {
        self.widgetFpsGraph.frame = CGRectMake(xPad, extraY, width - xPad * 2.0, 20.0);
        extraY += 22.0;
    }

    if (extraY <= rowH) extraY = rowH;
    [self widgetCommitSize:CGSizeMake(width, extraY + 3.0)];
}

- (void)widgetLayoutHorizontalDesign:(TMWidgetDesign)design line:(BOOL)line
                          usedBytes:(uint64_t)usedBytes appBytes:(uint64_t)appBytes
                          freeBytes:(uint64_t)freeBytes totalBytes:(uint64_t)totalBytes {
    if (line) {
        [self widgetLayoutLineDesign:design];
        return;
    }

    BOOL fpsOn = !self.widgetFpsLabel.hidden;
    BOOL lowOn = !self.widgetLowLabel.hidden;
    BOOL cpuOn = getPrefBool(@"general.widget_show_cpu");
    BOOL gpuOn = getPrefBool(@"general.widget_show_gpu");
    BOOL tempOn = widgetTempSupported && getPrefBool(@"general.widget_show_temp");
    BOOL battOn = getPrefBool(@"general.widget_show_batt");
    BOOL clockOn = getPrefBool(@"general.widget_show_clock");
    BOOL lowPowerOn = getPrefBool(@"general.widget_show_lowpower") && NSProcessInfo.processInfo.lowPowerModeEnabled;
    BOOL ramTextOn = !self.widgetRamLabel.hidden;
    BOOL ramBarOn = !self.widgetBarView.hidden;
    BOOL graphOn = !self.widgetFpsGraph.hidden;
    BOOL rings = !self.widgetCpuRing.hidden || !self.widgetGpuRing.hidden;
    CGFloat xPad = 8;
    CGFloat yPad = 5;
    CGFloat width = widgetDesignIsBig(design) ? 270 : 225;
    CGFloat y = yPad;

    if (fpsOn) {
        self.widgetFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
        self.widgetFpsLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 16);
        y += 17;
    }
    if (lowOn) {
        self.widgetLowLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        self.widgetLowLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 11);
        y += 12;
    }
    if (!self.widgetFrametimeLabel.hidden) {
        self.widgetFrametimeLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        self.widgetFrametimeLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 11);
        y += 12;
    }

    CGFloat lineY = y;
    CGFloat px = xPad;
    self.widgetRamLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
    self.widgetLowPowerLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightBold];
    self.widgetFgFpsLabel.font = [UIFont monospacedDigitSystemFontOfSize:8 weight:UIFontWeightMedium];
    if (tempOn) {
        self.widgetTempLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetTempLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetTempLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (battOn) {
        self.widgetBattLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetBattLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetBattLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (clockOn) {
        self.widgetClockLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetClockLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetClockLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (!self.widgetThermalLabel.hidden) {
        self.widgetThermalLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetThermalLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetThermalLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (!self.widgetPingLabel.hidden) {
        self.widgetPingLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetPingLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetPingLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (!self.widgetNetworkLabel.hidden) {
        self.widgetNetworkLabel.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium];
        CGFloat w = ceil([self.widgetNetworkLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 12)].width);
        self.widgetNetworkLabel.frame = CGRectMake(px, lineY, w, 12);
        px += w + 8;
    }
    if (px > xPad) {
        y += 14;
        if (px + xPad > width) {
            width = px + xPad;
            if (fpsOn) self.widgetFpsLabel.frame = CGRectMake(xPad, yPad, width - xPad * 2, 16);
            if (lowOn) self.widgetLowLabel.frame = CGRectMake(xPad, yPad + (fpsOn ? 17 : 0), width - xPad * 2, 11);
            if (!self.widgetFrametimeLabel.hidden) {
                CGFloat ftY = yPad + (fpsOn ? 17 : 0) + (lowOn ? 12 : 0);
                self.widgetFrametimeLabel.frame = CGRectMake(xPad, ftY, width - xPad * 2, 11);
            }
        }
    }

    if (rings) {
        CGFloat d = 42;
        CGFloat ringY = y;
        if (!self.widgetCpuRing.hidden) {
            self.widgetCpuRing.frame = CGRectMake(xPad, ringY, d, d);
            self.widgetCpuRingPercentLabel.frame = CGRectMake(xPad + 3, ringY + 11, d - 6, 18);
            self.widgetCpuRingLabel.frame = CGRectMake(xPad - 6, ringY + d, d + 12, 9);
        }
        if (!self.widgetGpuRing.hidden) {
            CGFloat gx = !self.widgetCpuRing.hidden ? xPad + d + 14 : xPad;
            self.widgetGpuRing.frame = CGRectMake(gx, ringY, d, d);
            self.widgetGpuRingPercentLabel.frame = CGRectMake(gx + 3, ringY + 11, d - 6, 18);
            self.widgetGpuRingLabel.frame = CGRectMake(gx - 6, ringY + d, d + 12, 9);
        }
        y += d + 11;
    } else if (cpuOn || gpuOn) {
        CGFloat cx = xPad;
        if (cpuOn) {
            self.widgetCpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
            CGFloat w = ceil([self.widgetCpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width);
            self.widgetCpuPercentLabel.frame = CGRectMake(cx, y, w, 13);
            cx += w + 12;
        }
        if (gpuOn) {
            self.widgetGpuPercentLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
            CGFloat w = ceil([self.widgetGpuPercentLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, 14)].width);
            self.widgetGpuPercentLabel.frame = CGRectMake(cx, y, w, 13);
        }
        y += 15;
    }

    if (ramBarOn) {
        self.widgetBarView.frame = CGRectMake(xPad, y, width - xPad * 2, 18);
        [self widgetLayoutBarWithWidth:width - xPad * 2 height:18
            usedBytes:usedBytes appBytes:appBytes
            usedFrac:MIN(1.0, (CGFloat)usedBytes / MAX(totalBytes, 1))
            freeBytes:freeBytes totalBytes:totalBytes];
        y += 23;
    } else if (ramTextOn) {
        self.widgetRamLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 12);
        y += 13;
    }
    if (graphOn) {
        self.widgetFpsGraph.frame = CGRectMake(xPad, y, width - xPad * 2, 20);
        y += 22;
    }
    if (lowPowerOn) {
        self.widgetLowPowerLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 11);
        y += 12;
    }
    if (!self.widgetFgFpsLabel.hidden) {
        self.widgetFgFpsLabel.frame = CGRectMake(xPad, y, width - xPad * 2, 11);
        y += 12;
    }

    self.widgetEmptyIcon.hidden = (y > yPad);
    if (y <= yPad) {
        self.widgetEmptyIcon.hidden = NO;
        self.widgetEmptyIcon.frame = CGRectMake((kWidgetMinW - 26) / 2, 9, 26, 26);
        [self widgetCommitSize:CGSizeMake(kWidgetMinW, 44)];
        return;
    }
    [self widgetCommitSize:CGSizeMake(width, y + yPad)];
}

- (void)widgetLayoutBarWithWidth:(CGFloat)trackW height:(CGFloat)barH
                       usedBytes:(uint64_t)usedBytes appBytes:(uint64_t)appBytes
                        usedFrac:(CGFloat)usedFrac freeBytes:(uint64_t)freeBytes totalBytes:(uint64_t)totalBytes {
    UIColor *accent = [ThemeManager.shared accentColor];
    UIColor *accentLight = [accent colorWithAlphaComponent:0.4];
    BOOL merged = !(appBytes > 0 && appBytes < usedBytes);

    CGFloat launcherEnd;
    CGFloat deviceEnd;
    self.widgetBarSegLauncher.backgroundColor = accent;
    self.widgetBarSegDevice.backgroundColor = accentLight;

    if (merged) {
        // Launcher RAM cannot be separated: launcher + device merged
        launcherEnd = trackW * usedFrac;
        deviceEnd = launcherEnd;
        self.widgetBarSegDevice.hidden = YES;
        self.widgetBarSegDeviceLabel.hidden = YES;
        self.widgetBarSegLauncher.frame = CGRectMake(0, 0, launcherEnd, barH);
        [self widgetSetSegmentLabel:self.widgetBarSegLauncherLabel frame:CGRectMake(0, 0, launcherEnd, barH) text:widgetShortBytes(usedBytes)];
    } else {
        CGFloat appF = MIN(1.0, (CGFloat)appBytes / MAX(totalBytes, 1));
        CGFloat otherFrac = MAX(0, MIN(usedFrac - appF, (CGFloat)(usedBytes - appBytes) / MAX(totalBytes, 1)));
        launcherEnd = trackW * appF;
        deviceEnd = launcherEnd + trackW * otherFrac;
        self.widgetBarSegDevice.hidden = NO;
        self.widgetBarSegDeviceLabel.hidden = NO;
        self.widgetBarSegLauncher.frame = CGRectMake(0, 0, launcherEnd, barH);
        self.widgetBarSegDevice.frame = CGRectMake(launcherEnd, 0, MAX(0, deviceEnd - launcherEnd), barH);
        [self widgetSetSegmentLabel:self.widgetBarSegLauncherLabel frame:CGRectMake(0, 0, launcherEnd, barH) text:widgetShortBytes(appBytes)];
        [self widgetSetSegmentLabel:self.widgetBarSegDeviceLabel frame:CGRectMake(launcherEnd, 0, MAX(0, deviceEnd - launcherEnd), barH) text:widgetShortBytes(usedBytes - appBytes)];
    }
    [self widgetSetSegmentLabel:self.widgetBarSegFreeLabel frame:CGRectMake(deviceEnd, 0, MAX(0, trackW - deviceEnd), barH) text:widgetShortBytes(freeBytes)];
}

- (void)widgetSampleSystemUsage {
    tm_cpu_usage_t usage;
    if (tm_cpu_usage(&usage) == 0) {
        widgetCpuAvg = usage.total;
        widgetCoreCount = MIN(usage.coreCount, TM_MAX_CORES);
        for (int i = 0; i < widgetCoreCount; i++) {
            widgetCores[i] = usage.cores[i];
        }
    } else {
        widgetCpuAvg = -1.0;
        widgetCoreCount = 0;
    }
    widgetGpuUsage = tm_gpu_usage_percent();
    tm_temperature_t temperature;
    if (tm_temperature_read(&temperature) == 0) {
        widgetTempC = temperature.celsius;
        widgetTempSource = temperature.source;
    } else {
        widgetTempC = -1.0;
        widgetTempSource = TM_TEMP_SOURCE_NONE;
    }
    widgetBattPct = tm_battery_percent();
    widgetBattCharging = tm_battery_is_charging();
}

- (void)widgetUpdatePercentLabel:(UILabel *)label name:(NSString *)name usage:(double)usage color:(UIColor *)color {
    NSString *text;
    UIColor *textColor;
    if (usage < 0) {
        text = [NSString stringWithFormat:@"\u25CF %@ \u2013", name];
        textColor = [UIColor colorWithWhite:1 alpha:0.5];
    } else {
        text = [NSString stringWithFormat:@"\u25CF %@ %d%%", name, (int)lround(usage)];
        textColor = widgetUsageColor(usage, color);
    }
    label.attributedText = [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: textColor
    }];
}

- (void)widgetSetSegmentLabel:(UILabel *)label frame:(CGRect)frame text:(NSString *)text {
    label.frame = frame;
    label.hidden = frame.size.width < 26 || text.length == 0;
    label.text = text;
}

@end
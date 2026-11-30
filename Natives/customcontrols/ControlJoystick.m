#import "ControlJoystick.h"
#import "CustomControlsUtils.h"
#import "../input/ControllerInput.h"
#import "../SurfaceViewController.h"
#import "../UIKit+hook.h"
#import "../utils.h"
#include "../glfw_keycodes.h"

// Left thumbstick directions
#define DIRECTION_EAST 0
#define DIRECTION_NORTH_EAST 1
#define DIRECTION_NORTH 2
#define DIRECTION_NORTH_WEST 3
#define DIRECTION_WEST 4
#define DIRECTION_SOUTH_WEST 5
#define DIRECTION_SOUTH 6
#define DIRECTION_SOUTH_EAST 7

extern BOOL leftShiftHeld;

extern CGFloat lastXValue; // lastHorizontalValue
extern CGFloat lastYValue; // lastVerticalValue

// From CustomControlsUtils
NSMutableDictionary* createButton(NSString* name, int* keycodes, NSString* dynamicX, NSString* dynamicY, CGFloat width, CGFloat height);

static CGFloat ClampJoystickValue(CGFloat value, CGFloat minValue, CGFloat maxValue) {
    return MAX(minValue, MIN(maxValue, value));
}

@interface ControlJoystick()
@property(nonatomic) UIView *background, *thumb;
@property(nonatomic) UIButton *fwdLockView;
@property(nonatomic) CGPoint mCenter;
@property(nonatomic) NSMutableSet<NSNumber *> *heldKeys;
@property(nonatomic) CADisplayLink *cameraLink;
@property(nonatomic) CGPoint cameraVector;
@property(nonatomic) CGFloat cameraMagnitude;

@property(nonatomic) BOOL cameraMode;
@property(nonatomic) BOOL forwardLockEnabled;
@property(nonatomic) BOOL invertY;
@property(nonatomic) int keyUp, keyDown, keyLeft, keyRight, sprintKey;
@property(nonatomic) CGFloat deadzone, sprintThreshold, cameraSensitivity;
@end

@implementation ControlJoystick

+ (int)keycodeForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(int)fallback {
    id value = properties[key];
    return [value isKindOfClass:NSNumber.class] ? [value intValue] : fallback;
}

+ (CGFloat)floatForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(CGFloat)fallback {
    id value = properties[key];
    return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : fallback;
}

+ (BOOL)boolForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(BOOL)fallback {
    id value = properties[key];
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}

+ (NSString *)stringForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(NSString *)fallback {
    id value = properties[key];
    if ([value isKindOfClass:NSString.class]) {
        return value;
    }
    if ([value isKindOfClass:NSDictionary.class] && [value[@"default"] isKindOfClass:NSString.class]) {
        return value[@"default"];
    }
    return fallback;
}

+ (BOOL)isCameraMode:(NSDictionary *)properties {
    return [[self stringForProperties:properties key:@"mode" fallback:@"movement"] caseInsensitiveCompare:@"camera"] == NSOrderedSame;
}

+ (NSString *)displayNameForKeycode:(int)keycode {
    static NSDictionary<NSNumber *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *tokens = [NSMutableArray array];
        NSMutableArray *codes = [NSMutableArray array];
        initKeycodeTable(tokens, codes);
        NSMutableDictionary *map = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < tokens.count && i < codes.count; i++) {
            int code = [codes[i] intValue];
            if (code >= 0 && map[@(code)] == nil) {
                map[@(code)] = tokens[i];
            }
        }
        names = map;
    });
    NSString *name = names[@(keycode)];
    if (name == nil) {
        return @"None";
    }
    return [name isEqualToString:@"NONE"] ? @"None" : name;
}

+ (id)buttonWithProperties:(NSMutableDictionary *)propArray {
    ControlJoystick *instance = [super buttonWithProperties:propArray];
    instance.clipsToBounds = NO;
    instance.background = [UIView new];
    instance.thumb = [UIView new];
    instance.thumb.backgroundColor = UIColor.blackColor;
    instance.heldKeys = [NSMutableSet set];
    [instance addSubview:instance.background];
    [instance addSubview:instance.thumb];

    if (!isControlModifiable && [propArray[@"forwardLock"] boolValue]) {
        instance.fwdLockView = [UIButton buttonWithType:UIButtonTypeCustom];
        instance.fwdLockView.hidden = YES;
        instance.fwdLockView.imageEdgeInsets = UIEdgeInsetsMake(4, 4, 4, 4);
        instance.fwdLockView.tintColor = UIColor.whiteColor;
        instance.fwdLockView.userInteractionEnabled = NO;
        [instance addSubview:instance.fwdLockView];
    }

    [instance reloadConfiguration];
    return instance;
}

- (void)reloadConfiguration {
    NSMutableDictionary *properties = self.properties;

    self.cameraMode = [ControlJoystick isCameraMode:properties];
    self.forwardLockEnabled = [properties[@"forwardLock"] boolValue];
    self.invertY = [ControlJoystick boolForProperties:properties key:@"invertY" fallback:NO];
    self.keyUp = [ControlJoystick keycodeForProperties:properties key:@"keyUp" fallback:GLFW_KEY_W];
    self.keyDown = [ControlJoystick keycodeForProperties:properties key:@"keyDown" fallback:GLFW_KEY_S];
    self.keyLeft = [ControlJoystick keycodeForProperties:properties key:@"keyLeft" fallback:GLFW_KEY_A];
    self.keyRight = [ControlJoystick keycodeForProperties:properties key:@"keyRight" fallback:GLFW_KEY_D];
    self.sprintKey = [ControlJoystick keycodeForProperties:properties key:@"sprintKey" fallback:GLFW_KEY_LEFT_CONTROL];
    self.deadzone = ClampJoystickValue([ControlJoystick floatForProperties:properties key:@"deadzone" fallback:0.35], 0.0, 0.95);
    self.sprintThreshold = ClampJoystickValue([ControlJoystick floatForProperties:properties key:@"sprintThreshold" fallback:0.8], 0.0, 1.0);
    self.cameraSensitivity = ClampJoystickValue([ControlJoystick floatForProperties:properties key:@"cameraSensitivity" fallback:100.0], 1.0, 1000.0);

    if (self.cameraMode) {
        self.fwdLockView.hidden = YES;
    } else {
        [self stopCameraUpdates];
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (isControlModifiable || touches.count != 1) return;
    [self reloadConfiguration];
    if (touches.anyObject.view == self) {
        self.thumb.center = [touches.anyObject locationInView:self];
    }
    if (isGrabbing && self.fwdLockView) {
        self.fwdLockView.center = CGPointMake(self.mCenter.x, -self.mCenter.y);
    }
    if (self.cameraMode) {
        [self startCameraUpdates];
    }
    // pass this touch through the move handler
    [self touchesMoved:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (isControlModifiable || touches.count != 1) return;
    UITouch *touch = touches.anyObject;

    CGPoint center = [touch locationInView:self];

    CGFloat dirX = center.x - self.mCenter.x;
    CGFloat dirY = center.y - self.mCenter.y;
    CGFloat radius = sqrt(dirX*dirX + dirY*dirY);
    CGFloat maxRadius = MIN(self.mCenter.x, self.mCenter.y) - self.thumb.frame.size.width/2;
    if (maxRadius <= 0) {
        maxRadius = 1;
    }
    if (radius > maxRadius) {
        center.x = dirX*maxRadius/radius + self.mCenter.x;
        center.y = dirY*maxRadius/radius + self.mCenter.y;
    }
    self.thumb.center = center;

    CGFloat xValue = ((center.x / self.frame.size.width)*2-1);
    CGFloat yValue = ((-center.y / self.frame.size.height)*2+1);
    CGFloat magnitude = ClampJoystickValue(radius / maxRadius, 0.0, 1.0);

    if (!isGrabbing) {
        // Update virtual mouse position
        lastXValue = xValue;
        lastYValue = yValue;
        [self releaseAllKeys];
        return;
    }

    if (self.cameraMode) {
        if (magnitude < self.deadzone || radius <= 0) {
            self.cameraVector = CGPointZero;
            self.cameraMagnitude = 0;
        } else {
            self.cameraVector = CGPointMake(dirX / radius * magnitude, -dirY / radius * magnitude);
            self.cameraMagnitude = magnitude;
        }
        return;
    }

    char direction = -1;
    if (magnitude >= self.deadzone && (xValue != 0 || yValue != 0)) {
        CGFloat degree = atan2f(yValue, xValue) * (180.0 / M_PI);
        if (degree < 0) {
            degree += 360;
        }
        direction = (int)((degree+22.5)/45.0) % 8;
    }

    BOOL sprint = direction >= 0 && self.sprintKey > 0 && magnitude >= self.sprintThreshold;
    [self updateMovementForDirection:direction sprint:sprint];

    if (self.fwdLockView) {
        self.fwdLockView.hidden = !(self.forwardLockEnabled && direction == DIRECTION_NORTH);
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (isControlModifiable) return;

    [self stopCameraUpdates];
    lastXValue = lastYValue = 0;
    if (!self.cameraMode && isGrabbing && self.forwardLockEnabled && self.fwdLockView && !self.fwdLockView.hidden &&
        CGRectContainsPoint(self.fwdLockView.frame, [touches.anyObject locationInView:self])) {
        self.fwdLockView.center = self.thumb.center;
        return;
    }
    self.thumb.center = self.mCenter;
    [self releaseAllKeys];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (isControlModifiable) return;
    [self stopCameraUpdates];
    lastXValue = lastYValue = 0;
    self.thumb.center = self.mCenter;
    [self releaseAllKeys];
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (newWindow == nil) {
        [self stopCameraUpdates];
        [self releaseAllKeys];
    }
}

- (void)updateMovementForDirection:(char)direction sprint:(BOOL)sprint {
    NSMutableOrderedSet<NSNumber *> *keys = [NSMutableOrderedSet orderedSet];
    if (direction >= 0) {
        if (direction >= DIRECTION_NORTH_EAST && direction <= DIRECTION_NORTH_WEST) {
            [keys addObject:@(self.keyUp)];
        }
        if (direction >= DIRECTION_NORTH_WEST && direction <= DIRECTION_SOUTH_WEST) {
            [keys addObject:@(self.keyLeft)];
        }
        if (direction >= DIRECTION_SOUTH_WEST && direction <= DIRECTION_SOUTH_EAST) {
            [keys addObject:@(self.keyDown)];
        }
        if (direction == DIRECTION_SOUTH_EAST || direction == DIRECTION_EAST || direction == DIRECTION_NORTH_EAST) {
            [keys addObject:@(self.keyRight)];
        }
        if (sprint) {
            [keys addObject:@(self.sprintKey)];
        }
    }
    [keys removeObject:@0];
    [self applyHeldKeys:keys.array];
}

- (void)applyHeldKeys:(NSArray<NSNumber *> *)keys {
    NSSet<NSNumber *> *newKeys = [NSSet setWithArray:keys];
    if ([newKeys isEqualToSet:self.heldKeys]) {
        return;
    }

    int mod = leftShiftHeld ? GLFW_MOD_SHIFT : 0;
    for (NSNumber *key in self.heldKeys) {
        if (![newKeys containsObject:key]) {
            CallbackBridge_nativeSendKey(key.intValue, 0, 0, mod);
        }
    }
    for (NSNumber *key in keys) {
        if (![self.heldKeys containsObject:key]) {
            CallbackBridge_nativeSendKey(key.intValue, 0, 1, mod);
        }
    }
    [self.heldKeys setSet:newKeys];
}

- (void)releaseAllKeys {
    [self applyHeldKeys:@[]];
}

- (void)startCameraUpdates {
    if (self.cameraLink != nil) {
        return;
    }
    self.cameraLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(cameraTick:)];
    [self.cameraLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stopCameraUpdates {
    [self.cameraLink invalidate];
    self.cameraLink = nil;
    self.cameraVector = CGPointZero;
    self.cameraMagnitude = 0;
}

- (void)cameraTick:(CADisplayLink *)link {
    if (!isGrabbing || !self.cameraMode || self.cameraMagnitude <= 0) {
        return;
    }

    CGFloat fraction = self.cameraMagnitude;
    CGFloat speed = fraction * fraction * 18.0 * (self.cameraSensitivity / 100.0);
    CGFloat frameScale = link.duration > 0 ? link.duration * 60.0 : 1.0;
    CGFloat deltaX = self.cameraVector.x * speed * frameScale;
    CGFloat deltaY = -self.cameraVector.y * speed * frameScale;
    if (self.invertY) {
        deltaY = -deltaY;
    }

    SurfaceViewController *vc = (id)UIWindow.mainWindow.rootViewController;
    [vc sendTouchPoint:CGPointMake(deltaX, deltaY) withEvent:ACTION_MOVE_MOTION];
}

- (void)setFrame:(CGRect)frame {
    [super setFrame:frame];
    self.mCenter = CGPointMake(frame.size.width/2, frame.size.height/2);
    CGFloat minSize = MIN(frame.size.width, frame.size.height);

    self.fwdLockView.frame = CGRectMake(0, 0, minSize/4, minSize/4);
    [self.fwdLockView setImage:[UIImage systemImageNamed:@"lock"] forState:UIControlStateNormal];
    self.fwdLockView.layer.cornerRadius = self.fwdLockView.frame.size.width/2;

    self.thumb.frame = CGRectMake(0, 0, minSize/4, minSize/4);
    self.thumb.center = self.mCenter;
    self.thumb.layer.cornerRadius = self.thumb.frame.size.width/2;

    CGFloat bgSize = minSize - self.thumb.frame.size.width + self.background.layer.borderWidth/2;
    self.background.frame = CGRectMake(0, 0, bgSize, bgSize);
    self.background.layer.cornerRadius = bgSize/2;
    self.background.center = self.mCenter;
}

- (void)update {
    NSAssert(self.superview != nil, @"should not be nil");

    self.displayInGame = [self.properties[@"displayInGame"] boolValue];
    self.displayInMenu = [self.properties[@"displayInMenu"] boolValue];

    // net/kdt/pojavlaunch/customcontrols/ControlData.update()
    [self preProcessProperties];
    [self reloadConfiguration];
    if (!isGrabbing) {
        [self releaseAllKeys];
    }

    NSString *propDynamicX = (NSString *) self.properties[@"dynamicX"];
    NSString *propDynamicY = (NSString *) self.properties[@"dynamicY"];

    CGFloat propW = [self.properties[@"width"] floatValue];
    CGFloat propH = [self.properties[@"height"] floatValue];
    float propStrokeWidth = [self.properties[@"strokeWidth"] floatValue];
    int propBackgroundColor = [self.properties[@"bgColor"] intValue];
    int propStrokeColor = [self.properties[@"strokeColor"] intValue];

    self.background.backgroundColor = self.fwdLockView.backgroundColor = convertARGB2UIColor(propBackgroundColor);
    self.background.layer.borderColor = [convertARGB2UIColor(propStrokeColor) CGColor];
    self.background.layer.borderWidth = propStrokeWidth + 1;

    // Calculate dynamic position
    CGFloat propX = [self calculateDynamicPos:propDynamicX];
    CGFloat propY = [self calculateDynamicPos:propDynamicY];

    // Update other properties
    self.frame = CGRectMake(propX, propY, propW, propH);
    self.alpha = [self.properties[@"opacity"] floatValue];
    self.alpha = MAX(self.alpha, isControlModifiable ? 0.1 : 0.01);
    self.layer.cornerRadius = MIN(self.frame.size.width, self.frame.size.height) / 2.0;
}

@end

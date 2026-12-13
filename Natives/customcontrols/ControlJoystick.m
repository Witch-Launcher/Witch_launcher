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
@property(nonatomic) BOOL sprintKeyTapped;
@property(nonatomic) BOOL sprintKeyPressed;
@property(nonatomic) NSUInteger sprintPressGeneration;
@property(nonatomic) BOOL autoSprintResume;
@property(nonatomic) BOOL menuKeysMode;
@property(nonatomic) BOOL menuHoldActive;
@property(nonatomic) char menuHoldDirection;
@property(nonatomic) NSUInteger menuHoldGeneration;
@property(nonatomic) NSArray<NSNumber *> *menuHeldKeys;
@property(nonatomic) NSTimer *menuRepeatTimer;
@property(nonatomic) int sprintTapCount;
@property(nonatomic) int keyUp, keyDown, keyLeft, keyRight, sprintKey;
@property(nonatomic) int menuKeyUp, menuKeyDown, menuKeyLeft, menuKeyRight;
@property(nonatomic) CGFloat deadzone, sprintThreshold, cameraSensitivity;
@property(nonatomic) NSTimer *sprintResumeTimer;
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

+ (BOOL)isMenuKeysMode:(NSDictionary *)properties {
    return [[self stringForProperties:properties key:@"menuMode" fallback:@"mouse"] caseInsensitiveCompare:@"keys"] == NSOrderedSame;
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
    self.sprintTapCount = MAX(1, MIN(2, [ControlJoystick keycodeForProperties:properties key:@"sprintTapCount" fallback:2]));
    self.autoSprintResume = [ControlJoystick boolForProperties:properties key:@"autoSprintResume" fallback:YES];
    self.menuKeysMode = [ControlJoystick isMenuKeysMode:properties];
    self.menuKeyUp = [ControlJoystick keycodeForProperties:properties key:@"menuKeyUp" fallback:GLFW_KEY_DPAD_UP];
    self.menuKeyDown = [ControlJoystick keycodeForProperties:properties key:@"menuKeyDown" fallback:GLFW_KEY_DPAD_DOWN];
    self.menuKeyLeft = [ControlJoystick keycodeForProperties:properties key:@"menuKeyLeft" fallback:GLFW_KEY_DPAD_LEFT];
    self.menuKeyRight = [ControlJoystick keycodeForProperties:properties key:@"menuKeyRight" fallback:GLFW_KEY_DPAD_RIGHT];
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
        // Sprint only applies while playing; re-arm it so closing a game menu
        // can start sprint again on the next movement update.
        self.sprintKeyTapped = NO;
        [self stopSprintResumeTimer];
        [self releaseSprintKeyNow];
        if (self.menuKeysMode) {
            // Menus: emulate the configured direction keys instead of the
            // virtual mouse pointer.
            lastXValue = lastYValue = 0;
            [self applyHeldKeys:@[]];
            [self updateMenuKeysForX:xValue Y:yValue magnitude:magnitude];
        } else {
            // Update virtual mouse position
            lastXValue = xValue;
            lastYValue = yValue;
            [self releaseAllKeys];
        }
        return;
    }

    if (self.menuHoldActive) {
        [self resetMenuKeyHold];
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

    char direction = [self directionForX:xValue Y:yValue magnitude:magnitude];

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
        // Forward lock keeps the movement keys held, but sprint is a short
        // press now: re-arm it so pushing the stick again can re-trigger sprint.
        self.sprintKeyTapped = NO;
        [self stopSprintResumeTimer];
        [self releaseSprintKeyNow];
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

- (char)directionForX:(CGFloat)xValue Y:(CGFloat)yValue magnitude:(CGFloat)magnitude {
    if (magnitude < self.deadzone || (xValue == 0 && yValue == 0)) {
        return -1;
    }
    CGFloat degree = atan2f(yValue, xValue) * (180.0 / M_PI);
    if (degree < 0) {
        degree += 360;
    }
    return (char)((int)((degree+22.5)/45.0) % 8);
}

- (NSArray<NSNumber *> *)menuKeysForDirection:(char)direction {
    NSMutableOrderedSet<NSNumber *> *keys = [NSMutableOrderedSet orderedSet];
    if (direction >= 0) {
        if (direction >= DIRECTION_NORTH_EAST && direction <= DIRECTION_NORTH_WEST) {
            [keys addObject:@(self.menuKeyUp)];
        }
        if (direction >= DIRECTION_NORTH_WEST && direction <= DIRECTION_SOUTH_WEST) {
            [keys addObject:@(self.menuKeyLeft)];
        }
        if (direction >= DIRECTION_SOUTH_WEST && direction <= DIRECTION_SOUTH_EAST) {
            [keys addObject:@(self.menuKeyDown)];
        }
        if (direction == DIRECTION_SOUTH_EAST || direction == DIRECTION_EAST || direction == DIRECTION_NORTH_EAST) {
            [keys addObject:@(self.menuKeyRight)];
        }
    }
    [keys removeObject:@0];
    return keys.array;
}

- (void)tapMenuKeys:(NSArray<NSNumber *> *)keys {
    for (NSNumber *key in keys) {
        if (key.intValue <= 0) continue;
        CallbackBridge_nativeSendKey(key.intValue, 0, 1, 0);
        CallbackBridge_nativeSendKey(key.intValue, 0, 0, 0);
    }
}

// Holding the joystick towards one menu direction should keep pressing that
// key, like a keyboard auto-repeat. Only start repeating after a short delay
// so a quick tap still counts as a single press; releasing and pushing again
// restarts the delay from scratch.
static const NSTimeInterval kMenuKeyRepeatDelay = 0.4;
static const NSTimeInterval kMenuKeyRepeatInterval = 0.12;

- (void)updateMenuKeysForX:(CGFloat)xValue Y:(CGFloat)yValue magnitude:(CGFloat)magnitude {
    char direction = [self directionForX:xValue Y:yValue magnitude:magnitude];
    if (self.menuHoldActive && direction == self.menuHoldDirection) {
        return;
    }

    [self resetMenuKeyHold];
    if (direction < 0) {
        return;
    }

    self.menuHoldActive = YES;
    self.menuHoldDirection = direction;
    self.menuHeldKeys = [self menuKeysForDirection:direction];
    [self tapMenuKeys:self.menuHeldKeys];

    NSUInteger generation = self.menuHoldGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kMenuKeyRepeatDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ControlJoystick *strongSelf = weakSelf;
        if (strongSelf == nil || generation != strongSelf.menuHoldGeneration || !strongSelf.menuHoldActive) {
            return;
        }
        [strongSelf startMenuKeyRepeat];
    });
}

- (void)startMenuKeyRepeat {
    if (self.menuRepeatTimer != nil) return;
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kMenuKeyRepeatInterval repeats:YES block:^(NSTimer *timer) {
        ControlJoystick *strongSelf = weakSelf;
        if (strongSelf == nil || !strongSelf.menuHoldActive || isGrabbing) {
            [timer invalidate];
            return;
        }
        [strongSelf tapMenuKeys:strongSelf.menuHeldKeys];
    }];
    self.menuRepeatTimer = timer;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)resetMenuKeyHold {
    self.menuHoldGeneration += 1;
    self.menuHoldActive = NO;
    self.menuHoldDirection = -1;
    self.menuHeldKeys = @[];
    [self.menuRepeatTimer invalidate];
    self.menuRepeatTimer = nil;
}

// Vanilla samples the sprint key state once per game tick (20 ticks/sec). A
// down+up sent back-to-back can fall entirely between two samples and is then
// never seen, which is why an instantaneous tap does not start sprinting.
// Hold the key for a few ticks before releasing instead; this still avoids
// keeping Ctrl held the whole time (which leaks the Control modifier into
// every other key/click, e.g. Ctrl+Q drops a stack).
static const NSTimeInterval kSprintKeyHoldDuration = 0.15;
static const NSTimeInterval kSprintKeyTapGap = 0.1;

- (void)pressSprintKey {
    if (self.sprintKey <= 0) return;
    self.sprintPressGeneration += 1;
    [self sendSprintKeyHoldWithTapsRemaining:self.sprintTapCount generation:self.sprintPressGeneration];
}

// The auto re-sprint only needs to re-enable sprint, so a single hold is
// enough; the configured tap count applies to the initial activation.
- (void)pressSprintKeyOnce {
    if (self.sprintKey <= 0) return;
    self.sprintPressGeneration += 1;
    [self sendSprintKeyHoldWithTapsRemaining:1 generation:self.sprintPressGeneration];
}

- (void)sendSprintKeyHoldWithTapsRemaining:(int)tapsRemaining generation:(NSUInteger)generation {
    if (self.sprintKey <= 0) return;
    self.sprintKeyPressed = YES;
    CallbackBridge_nativeSendKey(self.sprintKey, 0, 1, 0);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSprintKeyHoldDuration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ControlJoystick *strongSelf = weakSelf;
        if (strongSelf == nil || generation != strongSelf.sprintPressGeneration) {
            return;
        }
        strongSelf.sprintKeyPressed = NO;
        CallbackBridge_nativeSendKey(strongSelf.sprintKey, 0, 0, 0);
        if (tapsRemaining > 1) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSprintKeyTapGap * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ControlJoystick *innerSelf = weakSelf;
                if (innerSelf == nil || generation != innerSelf.sprintPressGeneration) {
                    return;
                }
                [innerSelf sendSprintKeyHoldWithTapsRemaining:tapsRemaining - 1 generation:generation];
            });
        }
    });
}

- (void)releaseSprintKeyNow {
    self.sprintPressGeneration += 1;
    if (!self.sprintKeyPressed) return;
    self.sprintKeyPressed = NO;
    CallbackBridge_nativeSendKey(self.sprintKey, 0, 0, 0);
}

// While the stick is still pushed into the sprint zone the game may drop the
// sprint (wall hits, hunger, etc.). Re-tapping the sprint key periodically
// lets vanilla re-enable it, matching a held sprint key without leaking the
// Control modifier to every other key/click.
static const NSTimeInterval kSprintResumeInterval = 0.6;

- (void)startSprintResumeTimer {
    if (!self.autoSprintResume || self.sprintResumeTimer != nil) return;
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:kSprintResumeInterval repeats:YES block:^(NSTimer *timer) {
        ControlJoystick *strongSelf = weakSelf;
        if (strongSelf == nil) {
            [timer invalidate];
            return;
        }
        if (!strongSelf.sprintKeyTapped || !strongSelf.autoSprintResume || !isGrabbing) {
            [strongSelf stopSprintResumeTimer];
            return;
        }
        [strongSelf pressSprintKeyOnce];
    }];
    self.sprintResumeTimer = timer;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)stopSprintResumeTimer {
    [self.sprintResumeTimer invalidate];
    self.sprintResumeTimer = nil;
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
    }
    [keys removeObject:@0];
    [self applyHeldKeys:keys.array];

    // Sprint is a short hold instead of a held key: keeping the sprint key
    // (Ctrl by default) down makes every later key/click carry the Control
    // modifier, which changes their meaning in-game (Ctrl+Q drops a stack,
    // Ctrl+click, etc.). The hold lasts long enough for a game tick to sample
    // it, unlike a down+up sent in the same frame.
    if (sprint) {
        if (!self.sprintKeyTapped) {
            self.sprintKeyTapped = YES;
            [self pressSprintKey];
        }
        [self startSprintResumeTimer];
    } else {
        self.sprintKeyTapped = NO;
        [self stopSprintResumeTimer];
        [self releaseSprintKeyNow];
    }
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
    self.sprintKeyTapped = NO;
    [self stopSprintResumeTimer];
    [self releaseSprintKeyNow];
    [self resetMenuKeyHold];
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

- (void)dealloc {
    self.sprintPressGeneration += 1;
    if (self.sprintKeyPressed) {
        self.sprintKeyPressed = NO;
        CallbackBridge_nativeSendKey(self.sprintKey, 0, 0, 0);
    }
    [self resetMenuKeyHold];
    [_sprintResumeTimer invalidate];
    [_cameraLink invalidate];
}

@end

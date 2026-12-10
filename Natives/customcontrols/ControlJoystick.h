#import "ControlButton.h"

@interface ControlJoystick : ControlButton

+ (int)keycodeForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(int)fallback;
+ (CGFloat)floatForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(CGFloat)fallback;
+ (BOOL)boolForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(BOOL)fallback;
+ (NSString *)stringForProperties:(NSDictionary *)properties key:(NSString *)key fallback:(NSString *)fallback;
+ (BOOL)isCameraMode:(NSDictionary *)properties;
+ (BOOL)isMenuKeysMode:(NSDictionary *)properties;
+ (NSString *)displayNameForKeycode:(int)keycode;

@end

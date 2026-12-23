#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const LauncherLogoDidChangeNotification;
extern NSString * const LauncherLogoStyleMinimal;
extern NSString * const LauncherLogoStyleClassic;

@interface LauncherLogoManager : NSObject

+ (NSString *)normalizedStyle:(nullable id)style;
+ (NSString *)currentStyle;
+ (NSString *)imageNameForStyle:(nullable id)style;
+ (nullable UIImage *)imageForStyle:(nullable id)style;
+ (nullable UIImage *)currentLogoImage;
+ (void)handleSelectedStyle:(nullable id)style;
+ (void)applyAppIconForCurrentStyle;

@end

NS_ASSUME_NONNULL_END

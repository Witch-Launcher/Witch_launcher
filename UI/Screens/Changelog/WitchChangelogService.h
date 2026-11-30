#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WitchChangelogService : NSObject

@property (class, nonatomic, readonly) WitchChangelogService *shared;
@property (class, nonatomic, readonly) NSString *newsURLString;

+ (NSString *)currentVersion;
+ (BOOL)shouldShowForCurrentVersion;
+ (void)markShownForCurrentVersion;

- (void)loadForCurrentVersionWithCompletion:(void (^)(NSString *markdown))completion;

@end

NS_ASSUME_NONNULL_END

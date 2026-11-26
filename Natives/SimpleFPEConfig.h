#pragma once

#import <Foundation/Foundation.h>

extern NSString *const SimpleFPEPrefSection;

@interface SimpleFPEConfig : NSObject

// SimpleFPEWrapper needs std::format's floating-point to_chars, which the
// system libc++ only ships from iOS 16.3. The dylib is built with that
// deployment target, so older systems must keep using MobileGL directly.
+ (BOOL)isSupportedOnThisDevice;
+ (BOOL)isEnabledForCurrentProfile;
+ (void)applyEnvironmentFromPreferences;
+ (NSString *)activeConfigSummary;

@end

#pragma once

#import <Foundation/Foundation.h>

extern NSString *const GL4MetalPrefSection;

@interface GL4MetalConfig : NSObject

+ (BOOL)isGL4MetalRendererSelected;
+ (void)applyEnvironmentFromPreferences;
+ (NSString *)activeConfigSummary;

@end

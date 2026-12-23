#import "GL4MetalConfig.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "utils.h"

#include <stdlib.h>

NSString *const GL4MetalPrefSection = @"gl4metal";

static NSArray<NSString *> *GL4MetalBooleanKeys(void) {
    return @[
        @"disable_metal4",
        @"diagnostics",
        @"dump_shaders",
        @"trace_metal4",
        @"trace_memory",
        @"trace_buffer_uploads",
        @"trace_render_passes",
        @"trace_render_pass_details",
        @"trace_render_pass_transitions",
        @"trace_draw_buffers",
        @"trace_draw_labels",
        @"trace_texture_copies",
        @"trace_texture_swizzle",
        @"trace_fbo_map",
        @"validate_vertex_fetch",
        @"trace_vertex_bindings",
        @"trace_vertex_fetch",
        @"trace_vertex_samplers",
        @"trace_fragment_samplers"
    ];
}

@implementation GL4MetalConfig

+ (BOOL)isGL4MetalRendererSelected {
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    return [renderer isEqualToString:@ RENDERER_NAME_GL4METAL];
}

+ (void)applyEnvironmentFromPreferences {
    for (NSString *key in GL4MetalBooleanKeys()) {
        NSString *prefKey = [@"gl4metal." stringByAppendingString:key];
        NSString *envKey = [@"GL4METAL_" stringByAppendingString:[key uppercaseString]];
        setenv(envKey.UTF8String, getPrefBool(prefKey) ? "1" : "0", 1);
    }
}

+ (NSString *)activeConfigSummary {
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    NSMutableArray<NSString *> *enabled = [NSMutableArray array];
    for (NSString *key in GL4MetalBooleanKeys()) {
        NSString *prefKey = [@"gl4metal." stringByAppendingString:key];
        if (getPrefBool(prefKey)) {
            [enabled addObject:key];
        }
    }
    NSString *enabledSummary = enabled.count > 0 ? [enabled componentsJoinedByString:@", "] : @"none";
    return [NSString stringWithFormat:
        @"[GL4Metal Config]\n"
        @"Renderer: %@\n"
        @"Backend: OpenGL 3.3 Core -> Metal (libgl4metal.dylib)\n"
        @"Enabled flags: %@",
        renderer, enabledSummary];
}

@end

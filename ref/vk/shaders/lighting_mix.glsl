#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "color_spaces.glsl"
#include "utils.glsl"
#include "lighting_mix_modes.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 1) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 2, rgba8) uniform readonly image2D base_color_a;
layout(set = 0, binding = 3, rgba8) uniform readonly image2D material_rmxx;

vec3 lightingBaseColor(ivec2 pix) {
    return SRGBtoLINEAR(imageLoad(base_color_a, pix).rgb);
}

float lightingMetalness(ivec2 pix) {
    return imageLoad(material_rmxx, pix).g;
}

float lightingAO(ivec2 pix) {
    // Keep material occlusion out of the white-furnace BRDF validation.
    if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0u) {
        return 1.0;
    }

    return imageLoad(material_rmxx, pix).b;
}

float lightingDirectAO(ivec2 pix) {
    if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0u) {
        return 1.0;
    }
    return imageLoad(material_rmxx, pix).a;
}

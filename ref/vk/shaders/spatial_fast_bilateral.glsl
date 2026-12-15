#extension GL_GOOGLE_include_directive : require
#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "noise.glsl"
#include "brdf.glsl"
#include "spatial_fast_pack.glsl"
#include "spatial_fast_bilateral_config.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set=0,binding=1,rgba32ui) uniform readonly uimage2D FAST_PACK_IN;
layout(set=0,binding=2,rgba16f) uniform readonly image2D BILATERAL_INPUT;
#if FAST_KIND != 0
// Already packed RGBA8 albedo; no float radiance color is used for this gate.
layout(set=0,binding=3,rgba8) uniform readonly image2D base_color_a;
#endif
#if FAST_KIND == 2
layout(set=0,binding=4,rgba8) uniform readonly image2D material_rmxx;
#endif
#if FAST_KIND != 2
layout(set=0,binding=5,rgba16f) uniform readonly image2D BILATERAL_NEAR;
#endif
layout(set=0,binding=20,rgba16f) uniform writeonly image2D BILATERAL_OUTPUT;

void storeBilateral(ivec2 p, vec4 color) {
#if FAST_KIND != 2
    color = vec4(clamp(color.rgb + imageLoad(BILATERAL_NEAR, p).rgb, vec3(0), vec3(65504)), 0);
#endif
    imageStore(BILATERAL_OUTPUT, p, color);
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);

    if (any(greaterThanEqual(p, ubo.ubo.res)) || ubo.ubo.spatial_fast == 0u) {
        return;
    }
    vec4 center = imageLoad(BILATERAL_INPUT, p);
    uvec4 data = imageLoad(FAST_PACK_IN, p);
    float depth = fastDepth(data);
    bool enabled = depth > 0.0 && ubo.ubo.spatial_fast_bilateral != 0u;
#if FAST_KIND == 2
    enabled = enabled && (ubo.ubo.renderer_flags & RENDERER_FLAG_REFLECTION_RECONSTRUCTION) != 0u;
    // Match the mirror bypass in reflection spatial; use unquantized roughness.
    enabled = enabled && imageLoad(material_rmxx, p).r >= FAST_BILATERAL_REFLECTION_MIRROR_ROUGHNESS;
#else
    enabled = enabled && ubo.ubo.direct_ris_spatial != 0u;
#endif
    if (!enabled) {
        storeBilateral(p, center);
        return;
    }
    vec3 normal = fastUnoct(data.x >> 16);
#if FAST_KIND != 0
    float roughness = fastRough(data);
    vec3 albedo = imageLoad(base_color_a, p).rgb;
#endif
    // Linear radial falloff. The half-texel margin retains the outer axial taps
    // while excluding square corners from the circular footprint.
    const float radius = float(FAST_BILATERAL_KERNEL) + 0.5;
    vec4 sum = center;
    float total = 1.0;

    for (int y = -FAST_BILATERAL_KERNEL; y <= FAST_BILATERAL_KERNEL; ++y) {
        for (int x = -FAST_BILATERAL_KERNEL; x <= FAST_BILATERAL_KERNEL; ++x) {
            if (x == 0 && y == 0) {
                continue;
            }
            float radial_weight = max(1.0 - length(vec2(x, y)) / radius, 0.0);

            if (radial_weight <= 0.0) {
                continue;
            }
            ivec2 q = p + ivec2(x, y);

            if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, ubo.ubo.res))) {
                continue;
            }
            uvec4 other = imageLoad(FAST_PACK_IN, q);
            float other_depth = fastDepth(other);

            if (!(other_depth > 0.0)) {
                continue;
            }
            float relative_depth = abs(depth - other_depth) / max(min(depth, other_depth), 1e-5);
            float w = radial_weight * max(1.0 - relative_depth / FAST_BILATERAL_DEPTH_FRACTION, 0.0);

            if (w <= 0.0) {
                continue;
            }
            float normal_error = max(1.0 - dot(normal, fastUnoct(other.x >> 16)), 0.0);

            w *= 1.0 - smoothstep(0.0, 1.0 - FAST_BILATERAL_NORMAL_MIN_DOT, normal_error);
#if FAST_KIND != 0
            w *= 1.0 - smoothstep(FAST_BILATERAL_ROUGHNESS_FADE_START, FAST_BILATERAL_ROUGHNESS_FADE_END,
                                  abs(roughness - fastRough(other)));
            if (w <= 0.0) {
                continue;
            }
            vec3 delta = albedo - imageLoad(base_color_a, q).rgb;

            w *= max(1.0 - length(delta) / FAST_BILATERAL_COLOR_DISTANCE, 0.0);
#endif
            if (w <= 0.0) {
                continue;
            }
            sum += imageLoad(BILATERAL_INPUT, q) * w;
            total += w;
        }
    }
    vec4 result = sum / total;
#if FAST_KIND == 2
    // Preserve temporal history metadata in alpha; only RGB is blurred.
    result.a = center.a;
#endif
    storeBilateral(p, result);
}

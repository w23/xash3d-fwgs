#extension GL_GOOGLE_include_directive : require
#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "noise.glsl"
#include "brdf.glsl"
#include "spatial_fast_pack.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set=0,binding=1,rgba32ui) uniform readonly uimage2D FAST_PACK_IN;
layout(set=0,binding=2,rgba16f) uniform readonly image2D FAST_RAW_COLOR;
layout(set=0,binding=3,rgba32ui) uniform readonly uimage2D FAST_BLOCKS_IN;
layout(set=0,binding=20,rgba16f) uniform writeonly image2D FAST_FILTERED_COLOR;

float fireflyLuma(vec3 x) {
    return dot(max(x, vec3(0)), vec3(0.2126, 0.7152, 0.0722));
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);

    if (any(greaterThanEqual(p, ubo.ubo.res)) || ubo.ubo.spatial_fast == 0u) {
        return;
    }
    vec4 color = imageLoad(FAST_RAW_COLOR, p);
    float luma = fireflyLuma(color.rgb);

    if (luma <= 0.0) {
        imageStore(FAST_FILTERED_COLOR, p, color);
        return;
    }
    uvec4 center = imageLoad(FAST_PACK_IN, p);
    float depth = fastDepth(center);

    if (depth > 0.0 && (ubo.ubo.renderer_flags & RENDERER_FLAG_FIREFLY_REJECTION) != 0u) {
        vec3 normal = fastUnoct(center.x >> 16);
        float alpha = fastRough(center) * fastRough(center);
        float sum = 0.0, squares = 0.0, weight_sum = 0.0;
        // 8x8 footprint: 4x4 blocks minus the central 2x2 (4x4 pixels).
        // Parity keeps the excluded region close to p and always excludes its block.
        ivec2 block_min = p / 2 - ivec2(2) + (p & ivec2(1));
        ivec2 block_size = (ubo.ubo.res + ivec2(1)) / 2;
        for (int y = 0; y < 4; ++y) {
            for (int x = 0; x < 4; ++x) {
                if (x >= 1 && x <= 2 && y >= 1 && y <= 2) {
                    continue;
                }
                ivec2 q = block_min + ivec2(x, y);
                if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, block_size))) {
                    continue;
                }
                uvec4 neighbor = imageLoad(FAST_BLOCKS_IN, q);
                float d = fastDepth(neighbor);

                if (!(d > 0.0)) {
                    continue;
                }
                vec3 n = fastUnoct(neighbor.x >> 16);
                float w = 1.0 - smoothstep(0.2, 0.5, abs(d / max(depth, 1e-5) - 1.0));
#if FAST_KIND == 0
                w *= float(dot(normal, n) >= 0.9);
#else
                w *= 1.0 - smoothstep(0.0, mix(0.005, 0.25, alpha), 1.0 - dot(normal, n));
                float a = fastRough(neighbor) * fastRough(neighbor);

                w *= 1.0 - smoothstep(0.1, 0.7, abs(a - alpha) / max(alpha, 0.02));
#endif
                if (w <= 0.0) {
                    continue;
                }
                float l = uintBitsToFloat(neighbor.z);

                sum += w * l;
                squares += w * l * l;
                weight_sum += w;
            }
        }
        if (weight_sum > 0.0) {
            float mean = sum / weight_sum;
            float sigma = ubo.ubo.spatial_fast_firefly_sigma * sqrt(max(squares / weight_sum - mean * mean, 0.0));
            // Scale RGB uniformly: only luminance changes, not chromaticity.
            if (luma > 0.0) {
                float scale = min(luma, mean + sigma) / luma;

                color.rgb *= scale;
                // Reflection alpha is precomputed k, not an outlier signal.
#if FAST_KIND != 2
                // Visible contributions that are suppressed by firefly rejection
                // should not retain their unsuppressed confidence importance.
                color.a *= scale;
#endif
            }
        }
    }
    imageStore(FAST_FILTERED_COLOR, p, color);
}

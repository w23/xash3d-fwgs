#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D position_t;
layout(set = 0, binding = 2, rgba16f) uniform readonly image2D normals_gs;
layout(set = 0, binding = 3, rgba32f) uniform readonly image2D projected_donor;

#ifdef PROJECTED_ATROUS_A_TO_B
#define PROJECTED_GRADIENT_IN projected_gradient_a
#define PROJECTED_GRADIENT_OUT out_projected_gradient_b
#else
#define PROJECTED_GRADIENT_IN projected_gradient_b
#define PROJECTED_GRADIENT_OUT out_projected_gradient_a
#endif
layout(set = 0, binding = 4, rgba32f) uniform readonly image2D PROJECTED_GRADIENT_IN;
layout(set = 0, binding = 6, rgba32f) uniform writeonly image2D PROJECTED_GRADIENT_OUT;

#include "projected_direct_common.glsl"
#include "projected_direct_history.glsl"
#include "projected_direct_guidance.glsl"

void main() {
    if (!projectedDirectEnabled()) {
        return;
    }
    const ivec2 block = ivec2(gl_GlobalInvocationID.xy);
    const ivec2 extent = projectedBlockExtent();

    if (!projectedInside(block, extent) || !projectedHistoryValid()) {
        return;
    }
    const ProjectedSurface center = projectedBlockGuide(block);
    const ivec2 stats_texel = projectedTileTexel(block, ivec2(1, 0));
    const vec4 center_stats = imageLoad(PROJECTED_GRADIENT_IN, stats_texel);
    vec4 gradient = imageLoad(PROJECTED_GRADIENT_IN, block);
    vec4 stats = center_stats;
    vec2 weight_sum = vec2(1);

    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) {
                continue;
            }
            const ivec2 tap = block + ivec2(x, y) * PROJECTED_ATROUS_STEP;

            if (!projectedInside(tap, extent)) {
                continue;
            }
            const float geometry_weight = projectedSurfaceWeight(center, projectedBlockGuide(tap));

            if (geometry_weight < 1e-4) {
                continue;
            }
            const vec4 tap_stats = imageLoad(PROJECTED_GRADIENT_IN, projectedTileTexel(tap, ivec2(1, 0)));

            const vec2 sigma =
                3.0 * sqrt(center_stats.zw + tap_stats.zw) + 0.02 * max(center_stats.xy, tap_stats.xy) + 1e-4;
            const vec2 weight = geometry_weight * exp(-abs(center_stats.xy - tap_stats.xy) / sigma);

            gradient += vec4(weight, weight) * imageLoad(PROJECTED_GRADIENT_IN, tap);
            stats += vec4(weight, weight) * tap_stats;
            weight_sum += weight;
        }
    }
    imageStore(PROJECTED_GRADIENT_OUT, block, gradient / vec4(weight_sum, weight_sum));
    imageStore(PROJECTED_GRADIENT_OUT, stats_texel, stats / vec4(weight_sum, weight_sum));
}

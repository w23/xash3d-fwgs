#include "lc_reprojection.glsl"

bool projectedHistoryFootprint(ivec2 pixel, out ivec2 taps[4], out float weights[4]) {
    const vec3 previous_position = imageLoad(geometry_prev_position, pixel).xyz;
    vec2 projected;
    float clip_w;

    if (!projectWorldToPrevFrameUvCenter(previous_position, ubo.ubo.res, projected, clip_w)) {
        return false;
    }
    buildReprojectionFootprint2x2(projected, taps, weights);
    const float depth = length(previous_position - ubo.ubo.prev_inv_view[3].xyz);
    const float tolerance = max(0.05, depth * max(0.003, 2.0 * ubo.ubo.ray_cone_width));
    float weight_sum = 0.0;

    for (int i = 0; i < 4; ++i) {
        const ivec2 tap = taps[i];

        if (weights[i] > 0.0 && projectedInside(tap, ubo.ubo.res)) {
            const vec4 donor = imageLoad(prev_position_t, tap);
            const vec3 normal = normalDecode(imageLoad(prev_normals_gs, tap).xy);

            if (donor.w > 0.0 && abs(dot(previous_position - donor.xyz, normal)) <= tolerance) {
                weight_sum += weights[i];
                continue;
            }
        }
        weights[i] = 0.0;
    }
    return weight_sum > 0.0;
}

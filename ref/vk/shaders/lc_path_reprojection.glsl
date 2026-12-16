#ifndef LC_PATH_REPROJECTION_GLSL
#define LC_PATH_REPROJECTION_GLSL

#include "utils.glsl"
#include "bounce_path_config.glsl"

// Validate the actual donor after a spatial swap or parallax displacement.
bool lcHistoryDonorValid(ivec2 pixel, ivec2 source) {
    if (any(lessThan(source, ivec2(0))) || any(greaterThanEqual(source, ubo.ubo.res))) {
        return false;
    }
    vec4 donor = imageLoad(prev_position_t, source);
    vec3 donor_normal = normalDecode(imageLoad(prev_normals_gs, source).xy);
    vec3 current_normal = normalDecode(imageLoad(normals_gs, pixel).xy);
    vec3 previous_position = imageLoad(geometry_prev_position, pixel).xyz;
    float error = abs(dot(previous_position - donor.xyz, donor_normal));

    return donor.w > 0.0 && !any(isnan(donor)) && !any(isinf(donor)) && !isnan(error) && !isinf(error) &&
           error <= BOUNCE_PATH_REPROJECTION_PLANE_TOLERANCE &&
           dot(current_normal, donor_normal) >= BOUNCE_PATH_REPROJECTION_NORMAL_MIN_DOT;
}

// Both diffuse GI and reflection paths use full-resolution primary pixels.
bool lcHistoryPixel(ivec2 pixel, out ivec2 source) {
    source = ivec2(0);
    if (any(lessThan(pixel, ivec2(0))) || any(greaterThanEqual(pixel, ubo.ubo.res))) {
        return false;
    }

    if (imageLoad(position_t, pixel).w <= 0.0) {
        return false;
    }

    vec4 clip = ubo.ubo.prev_proj * ubo.ubo.prev_view * vec4(imageLoad(geometry_prev_position, pixel).xyz, 1);

    if (any(isnan(clip)) || any(isinf(clip)) || clip.w <= 0.0) {
        return false;
    }

    vec2 uv = clip.xy / clip.w * 0.5 + 0.5;

    if (any(lessThan(uv, vec2(0))) || any(greaterThanEqual(uv, vec2(1)))) {
        return false;
    }

    source = ivec2(floor(uv * vec2(ubo.ubo.res)));

    return all(lessThan(source, ubo.ubo.res)) && lcHistoryDonorValid(pixel, source);
}

#endif

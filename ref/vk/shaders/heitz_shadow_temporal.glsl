#include "lc_reprojection.glsl"

layout(set = 0, binding = 5, rgba32f) uniform readonly image2D geometry_prev_position;
layout(set = 0, binding = 6, rgba32f) uniform readonly image2D prev_position_t;
layout(set = 0, binding = 7, rgba16f) uniform readonly image2D prev_normals_gs;
layout(set = 0, binding = 8, rgba16f) uniform readonly image2D prev_temporal_heitz_sd;
layout(set = 0, binding = 9, rgba16f) uniform readonly image2D prev_temporal_heitz_ud;
layout(set = 0, binding = 10, rgba16f) uniform readonly image2D prev_temporal_heitz_ss;
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D prev_temporal_heitz_us;
layout(set = 0, binding = 12, rgba16f) uniform writeonly image2D out_temporal_heitz_sd;
layout(set = 0, binding = 13, rgba16f) uniform writeonly image2D out_temporal_heitz_ud;
layout(set = 0, binding = 14, rgba16f) uniform writeonly image2D out_temporal_heitz_ss;
layout(set = 0, binding = 15, rgba16f) uniform writeonly image2D out_temporal_heitz_us;

const float HEITZ_MAX_HISTORY = 4.0;
const float HEITZ_HISTORY_NORMAL_DOT = 0.9;
const float HEITZ_HISTORY_CHANGE_MIN = 0.1;
const float HEITZ_HISTORY_CHANGE_MAX = 0.4;

float heitzHistoryFrame(uint frame) {
    // Nonzero integer stamp representable in RGBA16F.
    return float((frame & 1023u) + 1u);
}

float heitzMaxChannel(vec3 value) {
    return max(value.r, max(value.g, value.b));
}

bool heitzValidShadowPair(HeitzShadowPair pair) {
    return all(greaterThanEqual(pair.shadowed, vec3(0.0))) && !any(isinf(pair.shadowed)) &&
           all(greaterThanEqual(pair.unshadowed, vec3(0.0))) && !any(isinf(pair.unshadowed));
}

vec2 heitzHistoryConfidence(ivec2 p, ivec2 res, vec4 center, vec3 normal, HeitzShadowPair diffuse,
                            HeitzShadowPair specular, HeitzShadowPair history_diffuse,
                            HeitzShadowPair history_specular) {
    const vec3 hd = heitzRatio(history_diffuse.shadowed, history_diffuse.unshadowed);
    const vec3 hs = heitzRatio(history_specular.shadowed, history_specular.unshadowed);
    const vec3 d = heitzRatio(diffuse.shadowed, diffuse.unshadowed);
    const vec3 s = heitzRatio(specular.shadowed, specular.unshadowed);

    if (max(heitzMaxChannel(abs(hd - d)), heitzMaxChannel(abs(hs - s))) <= HEITZ_HISTORY_CHANGE_MIN) {
        return vec2(1.0);
    }

    // A moving shadow can change on a surface that still reprojects correctly.
    // Nearby current samples keep isolated stochastic flips from clearing history.
    const ivec2 offsets[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
    vec3 lo_d = d, hi_d = d, lo_s = s, hi_s = s;

    for (int i = 0; i < 4; ++i) {
        const ivec2 tap = p + offsets[i];

        if (!heitzInside(tap, res) || heitzGeometryWeight(center, normal, tap) < 0.5) {
            continue;
        }
        vec3 sd, ud, ss, us;

        heitzHorizontal(tap, sd, ud, ss, us);
        const vec3 tap_d = heitzFilterDecodeRatio(sd, ud);
        const vec3 tap_s = heitzFilterDecodeRatio(ss, us);
        const bvec3 valid_d = greaterThan(ud, vec3(0.0));
        const bvec3 valid_s = greaterThan(us, vec3(0.0));

        lo_d = mix(lo_d, min(lo_d, tap_d), valid_d);
        hi_d = mix(hi_d, max(hi_d, tap_d), valid_d);
        lo_s = mix(lo_s, min(lo_s, tap_s), valid_s);
        hi_s = mix(hi_s, max(hi_s, tap_s), valid_s);
    }
    const vec2 delta = vec2(heitzMaxChannel(max(lo_d - hd, hd - hi_d)), heitzMaxChannel(max(lo_s - hs, hs - hi_s)));

    return 1.0 - smoothstep(HEITZ_HISTORY_CHANGE_MIN, HEITZ_HISTORY_CHANGE_MAX, delta);
}

void heitzReprojectShadow(ivec2 p, ivec2 res, vec4 center, vec3 normal, inout HeitzShadowPair diffuse,
                          inout HeitzShadowPair specular, inout vec2 age) {
    const vec3 previous_position = imageLoad(geometry_prev_position, p).xyz;
    vec2 projected;
    float clip_w;

    if (!projectWorldToPrevFrameUvCenter(previous_position, res, projected, clip_w)) {
        return;
    }

    ivec2 taps[4];
    float weights[4];

    buildReprojectionFootprint2x2(projected, taps, weights);
    const float previous_depth = length(previous_position - ubo.ubo.prev_inv_view[3].xyz);
    const float tolerance = max(0.05, previous_depth * max(0.003, 2.0 * ubo.ubo.ray_cone_width));
    const float previous_frame = heitzHistoryFrame(ubo.ubo.frame_counter - 1u);
    HeitzShadowPair hd = HeitzShadowPair(vec3(0.0), vec3(0.0));
    HeitzShadowPair hs = hd;
    vec2 age_sum = vec2(0.0);
    float total = 0.0;

    for (int i = 0; i < 4; ++i) {
        const ivec2 tap = taps[i];
        const float weight = weights[i];

        if (weight <= 0.0 || !heitzInside(tap, res)) {
            continue;
        }
        const vec4 position = imageLoad(prev_position_t, tap);
        const vec3 tap_normal = normalDecode(imageLoad(prev_normals_gs, tap).xy);

        if (position.w <= 0.0 || dot(normal, tap_normal) < HEITZ_HISTORY_NORMAL_DOT ||
            abs(dot(previous_position - position.xyz, tap_normal)) > tolerance) {
            continue;
        }

        const vec4 ud = imageLoad(prev_temporal_heitz_ud, tap);

        if (ud.a != previous_frame) {
            continue;
        }
        const vec4 sd = imageLoad(prev_temporal_heitz_sd, tap);
        const vec4 ss = imageLoad(prev_temporal_heitz_ss, tap);

        if (!(sd.a >= 1.0 && sd.a <= HEITZ_MAX_HISTORY && ss.a >= 1.0 && ss.a <= HEITZ_MAX_HISTORY)) {
            continue;
        }
        const vec3 us = imageLoad(prev_temporal_heitz_us, tap).rgb;

        hd.shadowed += heitzFilterDecode(sd.rgb) * weight;
        hd.unshadowed += heitzFilterDecode(ud.rgb) * weight;
        hs.shadowed += heitzFilterDecode(ss.rgb) * weight;
        hs.unshadowed += heitzFilterDecode(us) * weight;
        age_sum += vec2(sd.a, ss.a) * weight;
        total += weight;
    }
    if (total <= 0.0) {
        return;
    }

    const vec2 confidence = heitzHistoryConfidence(p, res, center, normal, diffuse, specular, hd, hs);
    const vec2 effective_age = min(age_sum / total, HEITZ_MAX_HISTORY - 1.0) * confidence * min(total, 1.0);

    age = 1.0 + effective_age;
    const vec2 blend = effective_age / age;

    diffuse.shadowed = mix(diffuse.shadowed, hd.shadowed / total, blend.x);
    diffuse.unshadowed = mix(diffuse.unshadowed, hd.unshadowed / total, blend.x);
    specular.shadowed = mix(specular.shadowed, hs.shadowed / total, blend.y);
    specular.unshadowed = mix(specular.unshadowed, hs.unshadowed / total, blend.y);
}

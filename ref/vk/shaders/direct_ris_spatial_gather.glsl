// Included twice: specialize both gathers at compile time, with no runtime
// channel branches or unused diffuse/specular source loads and calculations.
#if RIS_SPECULAR
#define RIS_GATHER reconstructSpecular
#define RIS_LOBE ris_lobe_specular
#define RIS_RAY ris_sample_specular
#define RIS_LIGHT temporal_direct_ris_specular
#define RIS_CHANNEL 1
#define RIS_STATS yw
#else
#define RIS_GATHER reconstructDiffuse
#define RIS_LOBE ris_lobe_diffuse
#define RIS_RAY ris_sample_diffuse
#define RIS_LIGHT temporal_direct_ris_diffuse
#define RIS_CHANNEL 0
#define RIS_STATS xz
#endif
vec4 RIS_GATHER(ivec2 p, Surface c, vec3 f0, mat2 rotation, vec2 center_stats, float plane_tolerance) {
    vec4 center = imageLoad(RIS_LOBE, p), center_ray = imageLoad(RIS_RAY, p);
    vec3 center_color = center.rgb;
    vec2 confidence_sum = vec2(0);

    gatherDirectConfidence(confidence_sum, imageLoad(ris_confidence, p), RIS_CHANNEL, 1.0);
    if (center_ray.w > 0.0) {
        center_color *= materialResponse(c, center_ray.xyz, f0, RIS_SPECULAR != 0);
    } else {
        center_color = vec3(0);
    }
    float center_visibility = imageLoad(temporal_direct_ris_visibility, p)[RIS_CHANNEL];
    uint center_light = uint(imageLoad(RIS_LIGHT, p).x);
    float alpha = c.rm.x * c.rm.x;
    float radius = ubo.ubo.direct_ris_diffuse_radius;
#if RIS_SPECULAR
    vec3 reflected = reflect(-c.V, c.N);
    vec3 surface_params = vec3(1.0 / max(viewDepth(c.P), 1e-5), mix(0.005, 0.25, alpha), 1.0 / max(alpha, 0.02));

    {
        if (c.rm.x < 0.004) {
            return vec4(center_color * center_visibility, resolveDirectConfidence(confidence_sum));
        }
        float pixels_per_world = abs(ubo.ubo.proj[1][1]) * float(ubo.ubo.res.y) / (2.0 * max(viewDepth(c.P), 1e-5));
        float min_radius = RECON_MIN_RADIUS * smoothstep(0.004, 0.15, c.rm.x);

        radius = clamp(2.0 * alpha * center_ray.w * pixels_per_world, min_radius, RECON_MAX_RADIUS) *
                 ubo.ubo.direct_ris_specular_radius_scale;
    }
#endif
    if (radius < 1.0) {
        return vec4(center_color * center_visibility, resolveDirectConfidence(confidence_sum));
    }
    // Only the center's emitter shares the adaptive visibility estimate.
    // Its unoccluded lobes still use the full reconstruction footprint.
    vec3 same_light_sum = center_color;
    vec3 same_light_visible_sum = center_color * center_visibility;
    vec3 sum = vec3(0);
    bool valid_center = center_light != 0u && center_ray.w > 0.0;
    vec3 visibility_sum = vec3(valid_center ? center_visibility : 0.0);
    uvec3 visibility_count = uvec3(valid_center ? 1u : 0u);
    float weight_sum = 1.0;
    vec3 visibility_radius2 = radius * radius * vec3(1.0, 0.75 * 0.75, 0.5 * 0.5);

    for (int i = 0; i < 8; ++i) {
        ivec2 q = p + ivec2(round(rotation * poisson[i] * radius));

        if (!inside(q) || imageLoad(position_t, q).w <= 0.0) {
            continue;
        }
        vec4 source = imageLoad(RIS_LOBE, q), ray = imageLoad(RIS_RAY, q);

        if (source.a <= 0.0) {
            continue;
        }
        Surface s = surfaceAt(q);
#if RIS_SPECULAR
        float weight = surfaceWeightSpecular(c, s, alpha, surface_params);
#else
        float weight = surfaceWeightDiffuse(plane_tolerance, c, s);
#endif
        if (weight <= 0.0) {
            continue;
        }
        vec4 source_stats = imageLoad(ris_luma_stats, q);

        weight *= directVarianceWeight(center_stats, source_stats.RIS_STATS);
        if (weight <= 0.0) {
            continue;
        }
        // Empty proposals remain in normalization. Blocked rays retain their
        // unoccluded lobe and endpoint; their visibility is stored separately.
        if (ray.w <= 0.0) {
            weight_sum += weight;
            gatherDirectConfidence(confidence_sum, imageLoad(ris_confidence, q), RIS_CHANNEL, weight);
            continue;
        }
        bool same_light = center_light != 0u && uint(imageLoad(RIS_LIGHT, q).x) == center_light;
        float visibility = imageLoad(temporal_direct_ris_visibility, q)[RIS_CHANNEL];

        if (same_light) {
            // Count each valid ray once, including occluded rays. Geometry
            // weights qualify donors but do not weight this arithmetic mean.
            vec2 offset = vec2(q - p);
            float distance2 = dot(offset, offset);
            bvec3 within = lessThanEqual(vec3(distance2), visibility_radius2);

            visibility_sum += vec3(within) * visibility;
            visibility_count += uvec3(within);
        }
        vec3 to_sample = s.P + ray.xyz * ray.w - c.P;
        float distance = length(to_sample);

        if (distance <= 1e-6) {
            weight_sum += weight;
            gatherDirectConfidence(confidence_sum, imageLoad(ris_confidence, q), RIS_CHANNEL, weight);
            continue;
        }
        vec3 L = to_sample / distance;

        if (dot(c.G, L) <= 0.0 || dot(c.N, L) <= 0.0) {
            weight_sum += weight;
            gatherDirectConfidence(confidence_sum, imageLoad(ris_confidence, q), RIS_CHANNEL, weight);
            continue;
        }
        float source_response, center_response;
#if RIS_SPECULAR
        {
            float source_alpha = max(s.rm.x * s.rm.x, sqrt(1e-5));
            float spot_radius = RECON_SPOT_RADIUS_SCALE * source_alpha * ray.w;

            source_response = spotPhong(s.N, s.V, ray.xyz, source_alpha, atan(RECON_SPOT_RADIUS_SCALE * source_alpha));
            center_response = spotPhongAligned(max(dot(reflected, L), 0.0), alpha, atan(spot_radius / distance));
        }
#else
        {
            source_response = max(dot(s.N, ray.xyz), 0.0);
            center_response = max(dot(c.N, L), 0.0);
        }
#endif
        // Reflection's bounded symmetric lobe gain and response normalization.
        // Fresnel is deliberately separate: including it in this denominator
        // would cancel the newly applied material response for a uniform signal.
        float gain = 2.0 * center_response / max(center_response + source_response, 1e-6);
        float w = weight * gain;
        vec3 contribution = source.rgb * materialResponse(c, L, f0, RIS_SPECULAR != 0) * w;

        if (same_light) {
            same_light_sum += contribution;
            same_light_visible_sum += contribution * visibility;
        } else {
            sum += contribution * visibility;
        }
        weight_sum += w;
        gatherDirectConfidence(confidence_sum, imageLoad(ris_confidence, q), RIS_CHANNEL, w);
    }
    // Without three rays, retain ordinary per-sample visibility blending.
    vec3 own_light = same_light_visible_sum;

    if (visibility_count.z >= 3u) {
        own_light = same_light_sum * (visibility_sum.z / float(visibility_count.z));
    } else if (visibility_count.y >= 3u) {
        own_light = same_light_sum * (visibility_sum.y / float(visibility_count.y));
    } else if (visibility_count.x >= 3u) {
        own_light = same_light_sum * (visibility_sum.x / float(visibility_count.x));
    }
    return vec4((sum + own_light) / max(weight_sum, 1e-6), resolveDirectConfidence(confidence_sum));
}

#undef RIS_GATHER
#undef RIS_LOBE
#undef RIS_RAY
#undef RIS_LIGHT
#undef RIS_CHANNEL
#undef RIS_STATS

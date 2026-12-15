#ifndef LIGHT_LTC_GLSL_INCLUDED
#define LIGHT_LTC_GLSL_INCLUDED

// Adapted from Heitz et al., Real-Time Polygonal-Light Shading with Linearly
// Transformed Cosines. See ref/vk/data/valve/ltc_code.LICENSE.
layout(set = 0, binding = 36) uniform sampler2D ltc_lut;

#ifdef LTC_RECONSTRUCTION_LOBES
// Only residual direct light enables this mode. Mandatory/reference lighting
// keeps its original material. A white metal has unit Fresnel for every angle.
bool ltc_white_lobe = false;
vec4 ltc_visibility_sample = vec4(0.0); // Actual shadow-ray direction, distance.
bool ltc_defer_visibility = false;
// Relighting probes evaluate analytic shading without tracing shadow rays.
bool ltc_skip_visibility = false;
float ltc_sample_visibility = 0.0;
bool ltc_use_saved_sample = false;
vec2 ltc_saved_sample_uv = vec2(0.0);
#endif

vec4 ltcLookup(vec2 uv, int row_offset) {
    const vec2 coord = clamp(uv, 0.0, 1.0) * 63.0;
    const ivec2 lower = ivec2(coord);
    const ivec2 upper = min(lower + 1, ivec2(63));
    const vec2 f = fract(coord);
    const vec4 a = texelFetch(ltc_lut, ivec2(lower.x, lower.y + row_offset), 0);
    const vec4 b = texelFetch(ltc_lut, ivec2(upper.x, lower.y + row_offset), 0);
    const vec4 c = texelFetch(ltc_lut, ivec2(lower.x, upper.y + row_offset), 0);
    const vec4 d = texelFetch(ltc_lut, ivec2(upper.x, upper.y + row_offset), 0);

    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

vec3 ltcIntegrateEdge(vec3 a, vec3 b) {
    const float x = clamp(dot(a, b), -1.0, 1.0);
    const vec3 edge = cross(a, b);
    const float y = abs(x);
    const float v = (0.8543985 + (0.4965155 + 0.0145206 * y) * y) / (3.4175940 + (4.1616724 + y) * y);

    return edge * (x > 0.0 ? v : 0.5 * inversesqrt(max(1.0 - x * x, 1e-7)) - v);
}

float ltcHorizonIntegral(float elevation, float contour_length) {
    if (contour_length <= 1e-8) {
        return 0.0;
    }
    const vec2 uv = vec2(elevation * 0.5 + 0.5, contour_length);

    return contour_length * max(ltcLookup(uv, 64).w, 0.0);
}

mat3 ltcSpecularTransform(vec3 N, vec3 V, float ndotv, MaterialProperties material, out vec3 amplitude) {
    const vec2 uv = vec2(clamp(material.roughness, 0.05, 1.0), sqrt(1.0 - ndotv));
    const vec4 m = ltcLookup(uv, 0);
    const vec2 fresnel = ltcLookup(uv, 64).xy;
    vec3 f0 = mix(vec3(0.04), material.base_color, material.metalness);
#ifdef LTC_RECONSTRUCTION_LOBES
    if (ltc_white_lobe) {
        f0 = vec3(1.0);
    }
#endif
    amplitude = max(f0 * fresnel.x + (vec3(1.0) - f0) * fresnel.y, vec3(0.0));
    const mat3 inverse_ltc = mat3(vec3(m.x, 0.0, m.y), vec3(0.0, 1.0, 0.0), vec3(m.z, 0.0, m.w));
    const vec3 projected = V - N * ndotv;
    const vec3 T = dot(projected, projected) > 1e-8 ? normalize(projected) : orthonormalBasisZ(N)[0];

    return inverse_ltc * transpose(mat3(T, cross(N, T), N));
}

float ltcDiffuseAmplitude(vec3 L, vec3 V, MaterialProperties material) {
#ifdef LTC_RECONSTRUCTION_LOBES
    if (ltc_white_lobe) {
        return 1.0;
    }
#endif
    const vec3 half_sum = L + V;
    const float hdotv = dot(half_sum, half_sum) > 1e-10 ? abs(dot(normalize(half_sum), V)) : 0.0;

    return (1.0 - material.metalness) * 0.96 * (1.0 - pow(clamp(1.0 - hdotv, 0.0, 1.0), 5.0));
}

float ltcContourIntegral(vec3 sum) {
    const float len = length(sum);

    return ltcHorizonIntegral(sum.z / max(len, 1e-8), len);
}

#ifdef HEITZ_SHADOWS
// Heitz, Hill & McGuire 2018: correlated stochastic S_N and U_N,
// with a separate deterministic LTC U. Only primary direct lighting uses these.
// Specular visibility is weighted by each light's analytic LTC contribution.
// This estimates area-averaged visibility: it avoids mismatched per-light BRDF
// weights, at the cost of approximating specular-weighted penumbrae.
vec3 heitz_analytic_diffuse = vec3(0.0), heitz_analytic_specular = vec3(0.0);
vec3 heitz_unshadowed_diffuse = vec3(0.0), heitz_unshadowed_specular = vec3(0.0);

void accumulateHeitz(vec3 analytic_diffuse, vec3 analytic_specular, vec3 sample_diffuse, vec3 sample_specular,
                     bool visible, inout vec3 diffuse, inout vec3 specular) {
    heitz_analytic_diffuse += analytic_diffuse;
    heitz_analytic_specular += analytic_specular;
    heitz_unshadowed_diffuse += sample_diffuse;
    heitz_unshadowed_specular += sample_specular;
    if (visible) {
        diffuse += sample_diffuse;
        specular += sample_specular;
    }
}
#endif

#if LIGHT_POLYGON && LIGHT_POLYGON_ANALYTIC
void accumulatePolygonLightLtc(PolygonLight poly, vec3 P, vec3 N, vec3 V, MaterialProperties material,
                               inout vec3 diffuse, inout vec3 specular) {
    const uint offset = poly.vertices_count_offset & 0xffffu;
    const uint count = min(poly.vertices_count_offset >> 16, 8u);

    if (count < 3u || dot(poly.plane, vec4(P, 1.0)) <= 0.01) {
        return;
    }

#ifdef HEITZ_SHADOWS
    const vec3 shadow_random = heitzLightRandom();
    // Area-weighted triangle fan: uniform triangle selection biases irregular polygons.
    const vec3 first = lights.m.polygon_vertices[offset].xyz - P;
    float area = 0.0;

    for (uint i = 1u; i + 1u < count; ++i) {
        area += 0.5 * length(cross(lights.m.polygon_vertices[offset + i].xyz - P - first,
                                   lights.m.polygon_vertices[offset + i + 1u].xyz - P - first));
    }
    if (area <= 1e-8) {
        return;
    }
    float selection = shadow_random.z * area;
    uint triangle = count - 2u;

    for (uint i = 1u; i + 1u < count; ++i) {
        selection -= 0.5 * length(cross(lights.m.polygon_vertices[offset + i].xyz - P - first,
                                        lights.m.polygon_vertices[offset + i + 1u].xyz - P - first));
        if (selection <= 0.0) {
            triangle = i;
            break;
        }
    }
#else
    uint triangle;
    float r, v;
#ifdef LTC_RECONSTRUCTION_LOBES
    if (ltc_use_saved_sample) {
        // Split u into a triangle index and an independent radial coordinate.
        // This retains the existing uniform-fan-triangle sampling distribution.
        float sector = min(ltc_saved_sample_uv.x * float(count - 2u), float(count - 2u) - 1e-6);

        triangle = 1u + uint(sector);
        r = sqrt(fract(sector));
        v = ltc_saved_sample_uv.y;
    } else
#endif
    {
        triangle = 1u + min(uint(rand01() * float(count - 2u)), count - 3u);
        r = sqrt(rand01());
        v = rand01();
    }
    const vec3 first = lights.m.polygon_vertices[offset].xyz - P;
#endif
    const vec3 b = lights.m.polygon_vertices[offset + triangle].xyz - P;
    const vec3 c = lights.m.polygon_vertices[offset + triangle + 1u].xyz - P;
#ifdef HEITZ_SHADOWS
    const float r = sqrt(shadow_random.x);
    const float v = shadow_random.y;
#endif
    const vec3 shadow_offset = mix(first, mix(b, c, v), r);
    const float shadow_dist = length(shadow_offset);

    if (shadow_dist <= 1e-6) {
        return;
    }
#ifdef LTC_RECONSTRUCTION_LOBES
    ltc_visibility_sample = vec4(shadow_offset / shadow_dist, shadow_dist);
#endif
#ifndef HEITZ_SHADOWS
    bool visible = true;
#ifdef LTC_RECONSTRUCTION_LOBES
    if (!ltc_skip_visibility)
#endif
        visible = !shadowed(P, shadow_offset / shadow_dist, shadow_dist);
#ifdef LTC_RECONSTRUCTION_LOBES
    ltc_sample_visibility = float(visible);
    if (!visible && !ltc_defer_visibility) {
        return;
    }
#else
    if (!visible) {
        return;
    }
#endif
#endif

    const float ndotv = clamp(dot(N, V), 0.0, 1.0);
    vec3 amplitude;
    const mat3 transform = ltcSpecularTransform(N, V, ndotv, material, amplitude);
    vec3 previous = normalize(lights.m.polygon_vertices[offset + count - 1u].xyz - P);
    vec3 previous_ltc = normalize(transform * previous);
    vec3 diffuse_sum = vec3(0.0), specular_sum = vec3(0.0);
    float max_elevation = -1.0;

    for (uint i = 0u; i < count; ++i) {
        const vec3 current = normalize(lights.m.polygon_vertices[offset + i].xyz - P);
        const vec3 current_ltc = normalize(transform * current);

        diffuse_sum += ltcIntegrateEdge(previous, current);
        specular_sum += ltcIntegrateEdge(previous_ltc, current_ltc);
        max_elevation = max(max_elevation, dot(N, current));
        previous = current;
        previous_ltc = current_ltc;
    }
    if (max_elevation <= 0.0) {
        return;
    }

    const float len = length(diffuse_sum);
    const float projected = ltcHorizonIntegral(dot(N, diffuse_sum) / max(len, 1e-8), len);
    // Preserve the diffuse scale of the experimental polygon evaluator.
    vec3 analytic_diffuse =
        poly.emissive * projected * (2.0 * kOneOverPi) * ltcDiffuseAmplitude(normalize(poly.center - P), V, material);
    const vec3 analytic_specular =
        ndotv > 1e-5 ? poly.emissive * amplitude * ltcContourIntegral(specular_sum) : vec3(0.0);
#ifdef HEITZ_SHADOWS
    const vec3 L = shadow_offset / shadow_dist;
    vec3 sample_diffuse, sample_specular;

    evalSplitBRDF(N, L, V, material, sample_diffuse, sample_specular);
    const vec3 sample_weight = poly.emissive * area * max(0.0, -dot(poly.plane.xyz, L)) / (shadow_dist * shadow_dist);

    accumulateHeitz(analytic_diffuse, analytic_specular, sample_diffuse * sample_weight, analytic_specular,
                    !shadowed(P, L, shadow_dist), diffuse, specular);
#else
    diffuse += analytic_diffuse;
    specular += analytic_specular;
#endif
}
#endif

#if LIGHT_POINT && LIGHT_POINT_ANALYTIC
float ltcSpotAttenuation(PointLight light, vec3 direction) {
    const float spot = dot(direction, light.dir_stopdot2.xyz);
    const float outer = light.dir_stopdot2.w;
    const float inner = light.color_stopdot.w;

    if (spot < outer) {
        return 0.0;
    }
    return spot < inner ? (spot - outer) / (inner - outer) : 1.0;
}

void accumulatePointLightLtc(PointLight light, vec3 P, vec3 N, vec3 V, MaterialProperties material, inout vec3 diffuse,
                             inout vec3 specular) {
    const bool environment = light.environment != 0u;
    vec3 axis = light.dir_stopdot2.xyz;
    float cos_radius = clamp(light.dir_stopdot2.w, 0.0, 1.0);
    float sin_radius2 = (1.0 - cos_radius) * (1.0 + cos_radius);
    float distance = 0.0;
    float attenuation = 1.0;

    if (!environment) {
        const vec3 to_light = light.origin_r2.xyz - P;
        const float distance2 = dot(to_light, to_light);
        const float radius2 = light.origin_r2.w;

        if (radius2 <= 0.0 || distance2 <= radius2) {
            return;
        }
        distance = sqrt(distance2);
        axis = to_light / distance;
        sin_radius2 = radius2 / distance2;
        cos_radius = sqrt(1.0 - sin_radius2);
        attenuation = ltcSpotAttenuation(light, axis);
    }

    const float sin_radius = sqrt(sin_radius2);
    const float elevation = clamp(dot(N, axis), -1.0, 1.0);

    if (elevation <= -sin_radius || attenuation <= 0.0) {
        return;
    }

    const mat3 basis = orthonormalBasisZ(axis);
    vec3 shadow_direction;
    float shadow_distance = distance;
#ifdef LTC_RECONSTRUCTION_LOBES
    if (ltc_use_saved_sample && !environment) {
        vec3 target = light.origin_r2.xyz + sqrt(light.origin_r2.w) * normalDecode(ltc_saved_sample_uv);
        vec3 to_sample = target - P;

        shadow_distance = length(to_sample);
        if (shadow_distance <= 1e-6) {
            return;
        }
        shadow_direction = to_sample / shadow_distance;
    } else
#endif
    {
#ifdef HEITZ_SHADOWS
        const vec2 shadow_random = heitzLightRandom().xy;
#else
        const vec2 shadow_random = vec2(rand01(), rand01());
#endif
        shadow_direction = normalize(basis * sampleConeZ(shadow_random, cos_radius));
    }
#ifdef LTC_RECONSTRUCTION_LOBES
    ltc_visibility_sample = vec4(shadow_direction, shadow_distance);
#endif
#ifndef HEITZ_SHADOWS
    bool visible = true;
#ifdef LTC_RECONSTRUCTION_LOBES
    if (!ltc_skip_visibility)
#endif
        visible = !(environment ? shadowedSky(P, shadow_direction)
                                : shadowed(P, shadow_direction, shadow_distance + shadow_offset_fudge));
#ifdef LTC_RECONSTRUCTION_LOBES
    ltc_sample_visibility = float(visible);
    if (!visible && !ltc_defer_visibility) {
        return;
    }
#else
    if (!visible) {
        return;
    }
#endif

#endif
    const vec3 color = light.color_stopdot.rgb * attenuation;
    vec3 analytic_diffuse = color * ltcHorizonIntegral(elevation, sin_radius2) * ltcDiffuseAmplitude(axis, V, material);

    const float ndotv = clamp(dot(N, V), 0.0, 1.0);
    vec3 analytic_specular = vec3(0.0);

    if (ndotv > 1e-5) {
        // Approximate the apparent disk by its inscribed octagon in LTC space.
        const vec2 ring[8] =
            vec2[8](vec2(1.0, 0.0), vec2(0.70710678), vec2(0.0, 1.0), vec2(-0.70710678, 0.70710678), vec2(-1.0, 0.0),
                    vec2(-0.70710678), vec2(0.0, -1.0), vec2(0.70710678, -0.70710678));
        vec3 amplitude;
        const mat3 transform = ltcSpecularTransform(N, V, ndotv, material, amplitude) * basis;
        vec3 previous = normalize(transform * vec3(ring[7] * sin_radius, cos_radius));
        vec3 sum = vec3(0.0);

        for (int i = 0; i < 8; ++i) {
            const vec3 current = normalize(transform * vec3(ring[i] * sin_radius, cos_radius));

            sum += ltcIntegrateEdge(previous, current);
            previous = current;
        }
        analytic_specular = color * amplitude * ltcContourIntegral(sum);
    }
#ifdef HEITZ_SHADOWS
    vec3 sample_diffuse, sample_specular;

    evalSplitBRDF(N, shadow_direction, V, material, sample_diffuse, sample_specular);
    // Stable 1-cos(theta), including small apparent spherical lights.
    const float solid_angle = 2.0 * kPi * sin_radius2 / max(1.0 + cos_radius, 1e-8);
    const float sample_attenuation = environment ? 1.0 : ltcSpotAttenuation(light, shadow_direction);
    const vec3 sample_weight = light.color_stopdot.rgb * sample_attenuation * solid_angle;

    const bool visible = environment ? !shadowedSky(P, shadow_direction)
                                     : !shadowed(P, shadow_direction, distance + shadow_offset_fudge);
    accumulateHeitz(analytic_diffuse, analytic_specular, sample_diffuse * sample_weight, analytic_specular, visible,
                    diffuse, specular);
#else
    diffuse += analytic_diffuse;
    specular += analytic_specular;
#endif
}
#endif

#endif

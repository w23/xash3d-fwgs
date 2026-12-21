#extension GL_GOOGLE_include_directive : require
#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "noise.glsl"
#include "color_spaces.glsl"
#include "brdf.glsl"
#include "spatial_lobe_common.glsl"
#include "spatial_fast_pack.glsl"
#include "reflection_temporal_config.glsl"
#if FAST_KIND == 2
#include "reflection_spatial_config.glsl"
#endif
#include "direct_variance_weight.glsl"
#include "direct_temporal_confidence.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set=0,binding=1,rgba32ui) uniform readonly uimage2D FAST_PACK_IN;
layout(set=0,binding=2,rgba16f) uniform readonly image2D FAST_COLOR_IN;
layout(set=0,binding=3,rgba8) uniform readonly image2D material_rmxx;
layout(set=0,binding=4,rgba8) uniform readonly image2D base_color_a;
#if FAST_KIND != 2
layout(set=0,binding=5,rgba32f) uniform readonly image2D restir_luma_stats;
layout(set=0,binding=12,rgba16f) uniform readonly image2D restir_confidence;
#endif
#if FAST_KIND == 2
layout(set=0,binding=6,rgba16f) uniform readonly image2D firefly_filtered_specular;
#endif
#if FAST_KIND == 1
layout(set=0,binding=6,rgba16f) uniform readonly image2D restir_lobe_specular;
layout(set=0,binding=7,rgba32f) uniform readonly image2D restir_sample_specular;
layout(set=0,binding=8,rgba8) uniform readonly image2D temporal_restir_visibility;
layout(set=0,binding=9,rgba32f) uniform readonly image2D position_t;
layout(set=0,binding=10,rgba16f) uniform readonly image2D normals_gs;
layout(set=0,binding=11,rgba32f) uniform readonly image2D geometry_prev_position;
#include "primary_view.glsl"
#endif
layout(set=0,binding=20,rgba16f) uniform writeonly image2D FAST_RESULT;

vec3 fastMaterial(vec3 N, vec3 R, vec3 L, vec3 f0, float metal) {
    vec3 V = reflect(-R, N);
    vec3 h = L + V;
    float vh = dot(h, h) > 1e-10 ? clamp(dot(V, normalize(h)), 0.0, 1.0) : 0.0;
    float f = spatialPow5(1.0 - vh);
#if FAST_KIND == 0
    return vec3((1.0 - metal) * 0.96 * (1.0 - f));
#else
    return mix(f0, vec3(1), f);
#endif
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);

    if (any(greaterThanEqual(p, ubo.ubo.res)) || ubo.ubo.spatial_fast == 0u) {
        return;
    }
#if FAST_KIND == 2
    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_REFLECTION_RECONSTRUCTION) == 0u) {
        vec4 original = imageLoad(firefly_filtered_specular, p);
        uvec4 data = imageLoad(FAST_PACK_IN, p);

        imageStore(FAST_RESULT, p, vec4(original.rgb, encodeReflectionLength(uintBitsToFloat(data.w))));
        return;
    }
#endif
#if FAST_KIND != 2
    if (ubo.ubo.restir_spatial == 0u) {
        // Raw RIS is already material shaded; avoid applying material twice.
        imageStore(FAST_RESULT, p, vec4(imageLoad(FAST_COLOR_IN, p).rgb, 0));
        return;
    }
#endif
    uvec4 c = imageLoad(FAST_PACK_IN, p);
    float depth = fastDepth(c);
#if FAST_KIND == 2
    // Narrow mirror lobes can collapse after oct8/log8 quantization. Preserve
    // the original center result, including when its source response is zero.
    float original_roughness = imageLoad(material_rmxx, p).r;

    if (original_roughness < 0.004 || !fastValid(c) || ((c.y >> 23) & 255u) == 0u) {
        vec3 original = imageLoad(firefly_filtered_specular, p).rgb;

        imageStore(FAST_RESULT, p, vec4(original, encodeReflectionLength(uintBitsToFloat(c.w))));
        return;
    }
#endif
#if FAST_KIND == 1
    if (imageLoad(material_rmxx, p).r < 0.004 || !fastValid(c) || ((c.y >> 23) & 255u) == 0u) {
        vec4 ray = imageLoad(restir_sample_specular, p);
        vec3 result = vec3(0);

        if (ray.w > 0.0) {
            vec3 position = imageLoad(position_t, p).xyz;
            vec3 normal = normalDecode(imageLoad(normals_gs, p).zw);
            float view_code = imageLoad(geometry_prev_position, p).w;
            vec3 view = primaryView(view_code, normalize(ubo.ubo.inv_view[3].xyz - position));

            if (dot(normal, view) < 0.0) {
                normal = -normal;
            }
            vec2 material = imageLoad(material_rmxx, p).rg;
            vec3 F0 = mix(vec3(0.04), SRGBtoLINEAR(imageLoad(base_color_a, p).rgb), material.y);
            vec3 fresnel = dot(ray.xyz + view, ray.xyz + view) > 1e-10 ? spotFresnel(view, ray.xyz, F0) : vec3(1);

            result = imageLoad(restir_lobe_specular, p).rgb * imageLoad(temporal_restir_visibility, p).y * fresnel;
        }
        imageStore(FAST_RESULT, p, vec4(clamp(result, vec3(0), vec3(65504)), imageLoad(restir_confidence, p).y));
        return;
    }
#endif
    vec3 N = fastUnoct(c.x >> 16), R = fastUnoct(c.z);
    float alpha = fastRough(c) * fastRough(c);
    vec2 rm = imageLoad(material_rmxx, p).rg;
    vec3 f0 = mix(vec3(0.04), SRGBtoLINEAR(imageLoad(base_color_a, p).rgb), rm.y);
#if FAST_KIND == 2
    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_SEPARATED_REFLECTION) != 0u) {
        f0 = vec3(1);
    }
#endif
    vec4 center_color = imageLoad(FAST_COLOR_IN, p);
#if FAST_KIND == 2
    // Resolved reflection colors already include their source material response.
    vec3 sum = center_color.rgb;
    vec3 response_total = vec3(1.0);
#else
    vec3 sum = center_color.rgb * fastMaterial(N, R, fastUnoct(c.y), f0, rm.y);
#endif
    float total = 1.0;
#if FAST_KIND != 2
    vec2 confidence = vec2(0);

    gatherDirectConfidence(confidence, imageLoad(restir_confidence, p), FAST_KIND, 1.0);
#endif
    bool enabled = depth > 0.0;
#if FAST_KIND == 2
    enabled = enabled && (ubo.ubo.renderer_flags & RENDERER_FLAG_REFLECTION_RECONSTRUCTION) != 0u;
#else
    enabled = enabled && ubo.ubo.restir_spatial != 0u;
    vec4 center_stats = imageLoad(restir_luma_stats, p);
#endif
#if FAST_KIND == 0
    float radius = ubo.ubo.restir_diffuse_radius;
#elif FAST_KIND == 2
    // Project the reflection footprint; the user radius remains an upper limit.
    float pixels_per_world = abs(ubo.ubo.proj[1][1]) * float(ubo.ubo.res.y) / (2.0 * max(depth, 1e-5));
    float min_radius = RECON_MIN_RADIUS * smoothstep(0.004, 0.15, original_roughness);
    float radius = min(clamp(2.0 * rm.x * rm.x * uintBitsToFloat(c.w) * pixels_per_world,
                             min_radius, RECON_MAX_RADIUS), ubo.ubo.spatial_fast_radius);
#else
    float radius = ubo.ubo.spatial_fast_radius;
#endif
    enabled = enabled && radius >= 1.0;
    uint rotation_seed = (ubo.ubo.spatial_sampling_flags & 2u) != 0u ? ubo.ubo.random_seed : 0u;
    float angle = 2.0 * kPi * uintToFloat01(xxhash32(uvec4(uvec2(p), rotation_seed, 0x706f6973u)));
    mat2 rotation = mat2(cos(angle), sin(angle), -sin(angle), cos(angle));

    if (enabled) {
        for (int i = 0; i < 8; ++i) {
            ivec2 q = p + ivec2(round(rotation * poisson[i] * radius));

            if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, ubo.ubo.res))) {
                continue;
            }
            uvec4 s = imageLoad(FAST_PACK_IN, q);
            float sd = fastDepth(s);

            if (!(sd > 0.0)) {
                continue;
            }
            vec3 sn = fastUnoct(s.x >> 16);
            // Existing specular depth/normal/roughness gate, evaluated on packed data.
            float w = 1.0 - smoothstep(0.2, 0.5, abs(sd / max(depth, 1e-5) - 1.0));
#if FAST_KIND == 0
            w *= float(dot(N, sn) >= 0.9);
#else
            w *= 1.0 - smoothstep(0.0, mix(0.005, 0.25, alpha), 1.0 - dot(N, sn));
            float sa = fastRough(s) * fastRough(s);

            w *= 1.0 - smoothstep(0.1, 0.7, abs(sa - alpha) / max(alpha, 0.02));
#endif
#if FAST_KIND != 2
            vec4 stats = imageLoad(restir_luma_stats, q);
#if FAST_KIND == 0
            w *= directVarianceWeight(center_stats.xz, stats.xz);
#else
            w *= directVarianceWeight(center_stats.yw, stats.yw);
#endif
#endif
            if (w <= 0.0) {
                continue;
            }
            if (!fastValid(s)) {
#if FAST_KIND != 2
                gatherDirectConfidence(confidence, imageLoad(restir_confidence, q), FAST_KIND, w);
                total += w;
#endif
                continue;
            }
            vec3 L = fastUnoct(s.y);
            float receiver;
#if FAST_KIND == 0
            receiver = max(dot(N, L), 0.0);
#else
            float cone = float((s.z >> 16) & 63u) * (0.5 * kPi / 63.0);

            receiver = spotPhongAligned(max(dot(R, L), 0.0), alpha, cone);
#endif
            float source = fastUnresponse(s.y >> 23);
#if FAST_KIND == 2
            vec2 source_rm = imageLoad(material_rmxx, q).rg;
            vec3 source_f0 = mix(vec3(0.04), SRGBtoLINEAR(imageLoad(base_color_a, q).rgb), source_rm.y);

            if ((ubo.ubo.renderer_flags & RENDERER_FLAG_SEPARATED_REFLECTION) != 0u) {
                source_f0 = vec3(1.0);
            }
            vec3 center_response = receiver * fastMaterial(N, R, L, f0, rm.y);
            vec3 source_response = source * fastMaterial(sn, fastUnoct(s.z), L, source_f0, source_rm.y);
            // Apply the full response ratio to both color and normalization.
            // Low receiver Fresnel/lobe overlap must not count as a dark sample.
            vec3 response_weight = w * 2.0 * center_response /
                                   max(center_response + source_response, vec3(1e-6));

            sum += imageLoad(FAST_COLOR_IN, q).rgb * response_weight;
            response_total += response_weight;
#else
            float gain = 2.0 * receiver / max(receiver + source, 1e-6);

            w *= gain;
            vec4 source_color = imageLoad(FAST_COLOR_IN, q);

            sum += source_color.rgb * fastMaterial(N, R, L, f0, rm.y) * w;
#if FAST_KIND != 2
            gatherDirectConfidence(confidence, imageLoad(restir_confidence, q), FAST_KIND, w);
#endif
            total += w;
#endif
        }
    }
#if FAST_KIND == 2
    float a = encodeReflectionLength(uintBitsToFloat(c.w));
    vec3 result = sum / response_total;
#else
    float a = resolveDirectConfidence(confidence);
    vec3 result = sum / max(total, 1e-6);
#endif
    imageStore(FAST_RESULT, p, vec4(clamp(result, vec3(0), vec3(65504)), a));
}

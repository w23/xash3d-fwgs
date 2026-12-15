#extension GL_GOOGLE_include_directive : require
#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "noise.glsl"
#include "color_spaces.glsl"
#include "brdf.glsl"
#include "primary_view.glsl"
#include "spatial_lobe_common.glsl"
#include "spatial_fast_pack.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set=0,binding=1,rgba32f) uniform readonly image2D position_t;
layout(set=0,binding=2,rgba16f) uniform readonly image2D normals_gs;
layout(set=0,binding=3,rgba8) uniform readonly image2D material_rmxx;
#if FAST_KIND == 2
layout(set=0,binding=4,rgba32f) uniform readonly image2D reflection_direction_pdf;
layout(set=0,binding=5,rgba32f) uniform readonly image2D reflection_reuse_base;
#else
layout(set=0,binding=4,rgba32f) uniform readonly image2D FAST_RAY;
layout(set=0,binding=5,rgba16f) uniform readonly image2D FAST_LOBE;
layout(set=0,binding=6,rgba8) uniform readonly image2D temporal_direct_ris_visibility;
layout(set=0,binding=7,rgba16f) uniform readonly image2D ris_confidence;
#endif
layout(set=0,binding=8,rgba32f) uniform readonly image2D geometry_prev_position;
#if FAST_KIND == 1
layout(set=0,binding=9,rgba8) uniform readonly image2D base_color_a;
#endif
layout(set=0,binding=20,rgba32ui) uniform writeonly uimage2D FAST_PACK_OUT;
layout(set=0,binding=21,rgba16f) uniform writeonly image2D FAST_COLOR_OUT;

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);

    if (any(greaterThanEqual(p, ubo.ubo.res)) || ubo.ubo.spatial_fast == 0u) {
        return;
    }
    vec4 pos = imageLoad(position_t, p);
    vec3 color = vec3(0);
    float importance = 0.0;
    uvec4 encoded = uvec4(0);

    if (pos.w > 0.0) {
        vec3 N = normalDecode(imageLoad(normals_gs, p).zw);
#if FAST_KIND == 2
        vec3 V = normalize(ubo.ubo.inv_view[3].xyz - pos.xyz);
#else
        float encoded_view = imageLoad(geometry_prev_position, p).w;
        vec3 V = encoded_view > 0.0 ? primaryView(encoded_view, vec3(0)) : normalize(ubo.ubo.inv_view[3].xyz - pos.xyz);
#endif
        if (dot(N, V) < 0.0) {
            N = -N;
        }
        // Stochastic oct8 rounding for the shading normal only.
        uint seed = xxhash32(uvec4(uvec2(p), ubo.ubo.random_seed, 0x66617374u));
        vec2 jitter = vec2(uintToFloat01(seed), uintToFloat01(xxhash32(seed))) - 0.5;
        N = normalDecode(clamp(normalEncode(N) + jitter / 255.0, 0.0, 1.0));
        vec3 R = reflect(-V, N);
        float rough = min(imageLoad(material_rmxx, p).x, 0.5);
        vec4 ray = imageLoad(FAST_RAY, p);
        float ray_length;
        bool valid;
        bool confidence = true;
#if FAST_KIND == 2
        ray_length = length(ray.xyz);
        valid = ray.w > 0.0 && ray_length > 0.0;
        vec4 radiance = imageLoad(reflection_reuse_base, p);

        valid = valid && radiance.w > 0.0;
        color = radiance.rgb;
        ray.xyz = ray_length > 0.0 ? ray.xyz / ray_length : N;
#else
        ray_length = ray.w;
        valid = ray.w > 0.0;
        vec4 radiance = imageLoad(FAST_LOBE, p);

        valid = valid && radiance.a > 0.0;
        color = radiance.rgb * imageLoad(temporal_direct_ris_visibility, p)[FAST_KIND];
        // Experiment: bypass reservoir confidence for direct-light reconstruction.
        if (!valid) {
            ray.xyz = N;
        }
#endif
        float alpha = rough * rough;
        float cone = atan(2.0 * max(alpha, sqrt(1e-5)));
#if FAST_KIND == 0
        float response = max(dot(N, ray.xyz), 0.0);

        cone = 0.0;
#else
        float response = spotPhongAligned(max(dot(R, ray.xyz), 0.0), max(alpha, sqrt(1e-5)), cone);
#endif
#if FAST_KIND == 2
        // Experimental white lobe; material Fresnel is applied by the receiver.
        color *= response;
#endif
#if FAST_KIND != 2
        // Importance includes material response but deliberately excludes visibility:
        // a newly occluded bright light must still invalidate radiance history.
        if (valid) {
            vec3 h = ray.xyz + V;
            float vh = dot(h, h) > 1e-10 ? clamp(dot(V, normalize(h)), 0.0, 1.0) : 0.0;
            float schlick = spatialPow5(1.0 - vh);
#if FAST_KIND == 0
            vec3 material_response = vec3((1.0 - imageLoad(material_rmxx, p).g) * 0.96 * (1.0 - schlick));
#else
            vec3 f0 = mix(vec3(0.04), SRGBtoLINEAR(imageLoad(base_color_a, p).rgb), imageLoad(material_rmxx, p).g);
            vec3 material_response = dot(h, h) > 1e-10 ? mix(f0, vec3(1), schlick) : vec3(1);
#endif
            importance = dot(max(radiance.rgb * material_response, vec3(0)), vec3(0.2126, 0.7152, 0.0722));
        }
#endif
        if (!valid) {
            color = vec3(0);
        }
        float depth = abs((ubo.ubo.view * vec4(pos.xyz, 1)).z);

        encoded = fastPack(depth, N, ray.xyz, R, rough, response, cone, confidence, valid, ray_length);
    }
    imageStore(FAST_PACK_OUT, p, encoded);
    imageStore(FAST_COLOR_OUT, p, vec4(clamp(color, vec3(0), vec3(65504)), clamp(importance, 0.0, 65504.0)));
}

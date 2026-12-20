#define GLSL
#include "ray_interop.h"
#undef GLSL

layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) uniform samplerCube skybox;
#include "utils.glsl"
#include "skybox.glsl"
#include "spherical_harmonics.glsl"
#include "lightcache_dispatch.glsl"
#include "lc_bounce_cache_rays.glsl"

layout(set = 0, binding = 10, rgba16f) uniform readonly image2D lc_direct_sh1;
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D lc_direct_sh2;
#ifdef LC_CACHE_BOUNCE_INPUT_SH1
layout(set = 0, binding = 12, rgba16f) uniform readonly image2D LC_CACHE_BOUNCE_INPUT_SH1;
layout(set = 0, binding = 13, rgba16f) uniform readonly image2D LC_CACHE_BOUNCE_INPUT_SH2;
#endif
layout(set = 0, binding = 14, rgba16f) uniform writeonly image2D LC_CACHE_BOUNCE_OUTPUT_SH1;
layout(set = 0, binding = 15, rgba16f) uniform writeonly image2D LC_CACHE_BOUNCE_OUTPUT_SH2;

layout(set = 0, binding = 20, rgba32f) uniform readonly image2D lc_bounce_ids;
layout(set = 0, binding = 21, rgba32f) uniform readonly image2D lc_bounce_normals0;
layout(set = 0, binding = 22, rgba32f) uniform readonly image2D lc_bounce_colors0;
layout(set = 0, binding = 27, rgba32f) uniform readonly image2D lc_bounce_blending;

#if LC_CACHE_BOUNCE_REPROJECT_HITS
#include "lc_bounce_cache_history.glsl"
layout(set = 0, binding = 23, rgba32f) uniform readonly image2D prev_lc_bounce_ids;
layout(set = 0, binding = 24, rgba32f) uniform readonly image2D prev_lc_bounce_normals0;
layout(set = 0, binding = 25, rgba32f) uniform readonly image2D prev_lc_bounce_colors0;
layout(set = 0, binding = 26, r32f) uniform readonly image2D prev_lc_bounce_history_stamp;
layout(set = 0, binding = 28, rgba32f) uniform readonly image2D prev_lc_bounce_blending;
#endif

#ifdef LC_CACHE_BOUNCE_WRITE_WATER_MASK
// This pass runs before finalize overwrites lc_sh2 with this frame's lighting and mask.
layout(set = 0, binding = 29, rgba16f) uniform readonly image2D lc_sh2;
layout(set = 0, binding = 30, rgba32f) uniform readonly image2D lc_bounce_water_sun;
#endif

vec3 lcCacheBounceHit(int id, uint packed_normal, uint packed_color, vec3 direction) {
    if (id == 0) {
        return vec3(0);
    }
    if (id == LC_CACHE_BOUNCE_SKY) {
        return sampleSkybox(direction);
    }
    if (id == LC_CACHE_BOUNCE_REDIRECTED_SKY) {
        return lcCacheUnpackColor(packed_color);
    }

    ivec2 target = lightcachePixel(uint(id - 1));
    vec3 normal = normalDecode(lcCacheUnpackNormal(packed_normal));
    SH direct = SH(imageLoad(lc_direct_sh1, target), imageLoad(lc_direct_sh2, target).xy);
    vec3 lighting = project_SH_irradiance(direct, normal);
#ifdef LC_CACHE_BOUNCE_INPUT_SH1
    SH indirect = SH(imageLoad(LC_CACHE_BOUNCE_INPUT_SH1, target), imageLoad(LC_CACHE_BOUNCE_INPUT_SH2, target).xy);

    lighting += project_SH_irradiance(indirect, normal);
#endif
    return lighting * lcCacheUnpackColor(packed_color) / 6.28318530718;
}

void accumulateBounceHits(inout SH indirect, ivec2 pix, vec3 normal, uint frame, uvec4 hits, uvec4 normals,
                          uvec4 colors, uvec4 blending, float weight) {
    for (int i = 0; i < 4; ++i) {
        int id = int(hits[i] & LC_CACHE_HIT_INDEX_MASK) - 2;
        uint blend_color = blending[i] & LC_CACHE_PACKED_COLOR_MASK;

        if (id == 0 && blend_color == 0u) {
            continue;
        }
        vec3 direction = lcCacheBounceDirection(pix, i, normal, frame);
        vec3 radiance = lcCacheBounceHit(id, normals[i], colors[i], direction);
        float revealage = float((hits[i] >> LC_CACHE_HIT_COVERAGE_SHIFT) & 255u) / 255.0;

        radiance = radiance * revealage + lcCacheUnpackColor(blend_color);
        accumulate_SH(indirect, irradiance_to_SH(radiance, direction), weight);
    }
}

void updatePixel(ivec2 pix) {
    SH indirect = SH(vec4(0), vec2(0));
    float water_mask = 0.0;

    if (lightcacheValidPixel(pix) && !lightcacheUpdateDisabled()) {
        vec3 position, normal;

        lightcacheSurface(lightcacheIndex(pix), position, normal);

        uint frame = ubo.ubo.frame_counter;
        uvec4 hits = floatBitsToUint(imageLoad(lc_bounce_ids, pix));
        uvec4 blending = floatBitsToUint(imageLoad(lc_bounce_blending, pix));
#ifdef LC_CACHE_BOUNCE_WRITE_WATER_MASK
        uvec4 normals = uvec4(imageLoad(lc_bounce_normals0, pix));
        uvec4 colors = uvec4(imageLoad(lc_bounce_colors0, pix));
        float previous_mask = lightcacheIsInitFrame() ? 0.0 : imageLoad(lc_sh2, pix).w;
        float current_mask = 0.0;
        vec4 sun = imageLoad(lc_bounce_water_sun, pix);

        for (int i = 0; i < 4; ++i) {
            float transmission = lcCacheUnpackWaterTransmission(blending[i]);

            if (transmission > 0.0) {
                float cosine = lcCacheBounceSample(pix, i, frame).x;
                // Blend uniform and cosine weighting, each normalized over the hemisphere.
                int id = int(hits[i] & LC_CACHE_HIT_INDEX_MASK) - 2;

                vec3 other_side =
                    id > 0 ? lcCacheBounceHit(id, normals[i], colors[i], lcCacheBounceDirection(pix, i, normal, frame))
                           : vec3(0);
                float luminance = dot(max(other_side, vec3(0)), vec3(0.2126, 0.7152, 0.0722));
                // Both the sun and opposite-side lighting cross this same water
                // segment. The packed transmission is applied exactly once.
                current_mask += 0.25 * mix(1.0, 2.0 * cosine, 0.5) * transmission * (luminance + sun[i]);
            }
        }
        water_mask = mix(previous_mask, current_mask, LC_CACHE_WATER_CURRENT_WEIGHT);
#endif
        // Uniform hemisphere PDF. Misses still count in the sample total.
        float weight = 6.28318530718 / 4.0;
#if LC_CACHE_BOUNCE_REPROJECT_HITS
        if (lcCacheBounceHistoryValid(imageLoad(prev_lc_bounce_history_stamp, pix).x)) {
            weight *= 0.5;
            accumulateBounceHits(indirect, pix, normal, frame - 1u, floatBitsToUint(imageLoad(prev_lc_bounce_ids, pix)),
                                 uvec4(imageLoad(prev_lc_bounce_normals0, pix)),
                                 uvec4(imageLoad(prev_lc_bounce_colors0, pix)),
                                 floatBitsToUint(imageLoad(prev_lc_bounce_blending, pix)), weight);
        }
#endif
        accumulateBounceHits(indirect, pix, normal, frame, hits, uvec4(imageLoad(lc_bounce_normals0, pix)),
                             uvec4(imageLoad(lc_bounce_colors0, pix)), blending, weight);
    }

    imageStore(LC_CACHE_BOUNCE_OUTPUT_SH1, pix, clamp(indirect.shY, vec4(-65504), vec4(65504)));
    imageStore(LC_CACHE_BOUNCE_OUTPUT_SH2, pix, vec4(clamp(indirect.CoCg, vec2(-65504), vec2(65504)), 0, water_mask));
}

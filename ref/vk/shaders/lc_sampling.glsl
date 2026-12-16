#ifndef LC_SAMPLING_GLSL
#define LC_SAMPLING_GLSL

#include "lightcache_geometry.glsl"
#include "spherical_harmonics.glsl"

layout(set = 0, binding = 14, rgba16f) uniform readonly image2D lc_sh1;
layout(set = 0, binding = 15, rgba16f) uniform readonly image2D lc_sh2;

bool lcSamplingFootprint(vec4 uv, out ivec2 taps[4], out vec4 weights) {
    uint encoded = uv.z > 0.0 ? lightcacheLookup(uv.xy) : 0u;

    if (encoded == 0u || !lightcacheInCapacity(encoded - 1u, ubo.ubo.res)) {
        return false;
    }
    return lightcacheBilinearFootprint(encoded - 1u, uv.xy, ubo.ubo.res, taps, weights);
}

float lcCachedWaterMask(vec4 uv) {
    ivec2 taps[4];
    vec4 weights;

    if (!lcSamplingFootprint(uv, taps, weights)) {
        return 0.0;
    }
    float mask = 0.0;

    for (int i = 0; i < 4; ++i) {
        mask += imageLoad(lc_sh2, taps[i]).w * weights[i];
    }
    return mask;
}

// Unit-albedo lighting; callers apply the hit material after interpolation.
vec3 lcCachedIrradiance(vec4 uv, vec3 shading_normal, out bool valid) {
    ivec2 taps[4];
    vec4 weights;

    valid = lcSamplingFootprint(uv, taps, weights);
    if (!valid) {
        return vec3(0);
    }
    SH lighting = SH(vec4(0), vec2(0));

    for (int i = 0; i < 4; ++i) {
        accumulate_SH(lighting, SH(imageLoad(lc_sh1, taps[i]), imageLoad(lc_sh2, taps[i]).xy), weights[i]);
    }

    // The bounce projector includes the uniform-hemisphere 2*pi / pi factor.
    // Cached incident radiance needs the Lambertian SH convolution / pi instead.
    return project_SH_irradiance(lighting, shading_normal) / (2.0 * 3.14159265);
}

vec3 lcCachedIrradiance(vec4 uv, vec3 shading_normal) {
    bool valid;

    return lcCachedIrradiance(uv, shading_normal, valid);
}

#endif

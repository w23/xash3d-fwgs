#include "lc_bounce_cache_config.glsl"

#include "noise.glsl"

const int LC_CACHE_BOUNCE_SKY = -1;
const int LC_CACHE_BOUNCE_REDIRECTED_SKY = -2;
const uint LC_CACHE_HIT_INDEX_MASK = 0x1fffffu;
const uint LC_CACHE_HIT_COVERAGE_SHIFT = 21u;
const uint LC_CACHE_PACKED_COLOR_MASK = 0x7fffffu;
const float LC_CACHE_WATER_TRANSMISSION_STEPS = 253.0;

// Keep each packed value exactly representable in float32.
uint lcCachePackNormal(vec2 normal) {
    uvec2 value = uvec2(round(clamp(normal, 0.0, 1.0) * 4095.0));

    return value.x | (value.y << 12u);
}

vec2 lcCacheUnpackNormal(uint packed_normal) {
    return vec2(uvec2(packed_normal, packed_normal >> 12u) & 4095u) / 4095.0;
}

// Six mantissa bits per component and a shared five-bit exponent.
uint lcCachePackColor(vec3 color) {
    color = clamp(color, vec3(0), vec3(64512));
    float peak = max(max(color.r, color.g), color.b);
    float exponent = ceil(log2(max(peak * (64.0 / 63.0), exp2(-15.0))));

    exponent = clamp(exponent, -15.0, 16.0);
    uvec3 mantissa = uvec3(min(round(color * exp2(6.0 - exponent)), vec3(63)));

    return mantissa.x | (mantissa.y << 6u) | (mantissa.z << 12u) | (uint(exponent + 15.0) << 18u);
}

vec3 lcCacheUnpackColor(uint packed_color) {
    uvec3 mantissa = (uvec3(packed_color) >> uvec3(0, 6, 12)) & 63u;

    return vec3(mantissa) * exp2(float(packed_color >> 18u) - 21.0);
}

// ID + 2 in bits 0–20 (1024 squared texels plus sentinel bias), revealage in bits 21–28.
// The fixed high bits keep every payload in the normal finite float32 range.
float lcCachePackHit(int id, float revealage) {
    uint coverage = uint(round(clamp(revealage, 0.0, 1.0) * 255.0));

    return uintBitsToFloat(0x40000000u | uint(id + 2) | (coverage << LC_CACHE_HIT_COVERAGE_SHIFT));
}

// Keep the blend color in the mantissa and use normal float exponents 1–254 for water transmission.
float lcCachePackBlending(vec3 color, float water_transmission) {
    uint exponent = uint(round(clamp(water_transmission, 0.0, 1.0) * LC_CACHE_WATER_TRANSMISSION_STEPS)) + 1u;

    return uintBitsToFloat((exponent << 23u) | lcCachePackColor(color));
}

float lcCacheUnpackWaterTransmission(uint packed_blending) {
    return max(float(packed_blending >> 23u) - 1.0, 0.0) / LC_CACHE_WATER_TRANSMISSION_STEPS;
}

vec2 lcCacheBounceSample(ivec2 pix, int ray, uint frame) {
    int noise_texture = int(ubo.ubo.blue_noise_2d_texture);
    ivec2 size = textureSize(textures[noise_texture], 0);
    uint hash = xxhash32(frame);
    ivec2 shift = ivec2(int(hash & 65535u), int(hash >> 16u)) % size;
    ivec2 offset = ivec2(ray & 1, ray >> 1);
    vec2 jitter = texelFetch(textures[noise_texture], (2 * pix + shift + offset) % size, 0).rg;

    return (jitter * 255.0 + 0.5) / 256.0;
}

vec3 lcCacheBounceDirection(ivec2 pix, int ray, vec3 normal, uint frame) {
    vec2 sample_uv = lcCacheBounceSample(pix, ray, frame);
    // Uniform solid-angle sampling so the same weights can project any receiver normal.
    float z = sample_uv.x;
    float phi = 6.28318530718 * sample_uv.y;
    float radius = sqrt(max(0.0, 1.0 - z * z));
    vec3 axis = abs(normal.z) < 0.999 ? vec3(0, 0, 1) : vec3(1, 0, 0);
    vec3 tangent = normalize(cross(axis, normal));

    return normal * z + radius * (tangent * cos(phi) + cross(normal, tangent) * sin(phi));
}

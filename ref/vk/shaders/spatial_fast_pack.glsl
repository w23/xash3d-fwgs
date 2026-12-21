#ifndef SPATIAL_FAST_PACK_GLSL
#define SPATIAL_FAST_PACK_GLSL

// XYZ are three packed words. W retains ray length for reflection temporal.
// X: FP16 view depth + oct8 normal. Y: oct8 direction, rough5, confidence,
// valid sample, log8 source response. Z: oct8 reflection vector + cone6.
uint fastOct(vec3 n) {
    return uint(round(normalEncode(n).x * 255.0)) | (uint(round(normalEncode(n).y * 255.0)) << 8);
}

vec3 fastUnoct(uint n) {
    return normalDecode(vec2(n & 255u, (n >> 8) & 255u) / 255.0);
}

uint fastResponse(float v) {
#if FAST_KIND == 0
    return uint(round(clamp(v, 0.0, 1.0) * 255.0));
#else
    return uint(round(clamp(log2(1.0 + max(v, 0.0)) / 16.0, 0.0, 1.0) * 255.0));
#endif
}

float fastUnresponse(uint v) {
#if FAST_KIND == 0
    return float(v & 255u) / 255.0;
#else
    return exp2(float(v & 255u) * (16.0 / 255.0)) - 1.0;
#endif
}

uvec4 fastPack(float depth, vec3 N, vec3 L, vec3 R, float rough, float response, float cone, bool confidence,
               bool valid, float length_value) {
#if FAST_KIND == 2
    float rough_scale = 1.0;
#else
    float rough_scale = 2.0;
#endif
    return uvec4((packHalf2x16(vec2(min(depth, 65504.0), 0)) & 65535u) | (fastOct(N) << 16),
                 fastOct(L) | (uint(round(clamp(rough * rough_scale, 0.0, 1.0) * 31.0)) << 16) | (uint(confidence) << 21) |
                     (uint(valid) << 22) | (fastResponse(response) << 23),
                 fastOct(R) | (uint(round(clamp(cone / (0.5 * kPi), 0.0, 1.0) * 63.0)) << 16),
                 floatBitsToUint(length_value));
}

float fastDepth(uvec4 d) {
    return unpackHalf2x16(d.x & 65535u).x;
}

float fastRough(uvec4 d) {
#if FAST_KIND == 2
    return float((d.y >> 16) & 31u) / 31.0;
#else
    return float((d.y >> 16) & 31u) * (0.5 / 31.0);
#endif
}

float fastConfidence(uvec4 d) {
    return float((d.y >> 21) & 1u);
}

bool fastValid(uvec4 d) {
    return (d.y & (1u << 22)) != 0u;
}
#endif

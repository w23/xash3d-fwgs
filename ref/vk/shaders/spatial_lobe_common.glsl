#ifndef SPATIAL_LOBE_COMMON_GLSL
#define SPATIAL_LOBE_COMMON_GLSL

float spatialPow5(float x) {
    float x2 = x * x;

    return x2 * x2 * x;
}

vec3 spotFresnel(vec3 V, vec3 L, vec3 F0) {
    vec3 H = normalize(V + L);

    return mix(F0, vec3(1.0), spatialPow5(1.0 - clamp(dot(V, H), 0.0, 1.0)));
}

// Approximate the convolution of the reflection lobe and the angular footprint
// by adding their squared angular widths. Normalize over solid angle.
float spotPhongAligned(float alignment, float alpha, float angularRadius) {
    float width = 2.0 * alpha;
    float widthSquared = width * width + angularRadius * angularRadius;
    float exponent = min(2.0 / max(widthSquared, 1e-5), 2048.0);

    return (exponent + 1.0) * (0.5 * kOneOverPi) * pow(alignment, exponent);
}

float spotPhong(vec3 N, vec3 V, vec3 L, float alpha, float angularRadius) {
    return spotPhongAligned(max(dot(reflect(-V, N), L), 0.0), alpha, angularRadius);
}

const vec2 poisson[8] = vec2[8](vec2(-0.47, -0.44), vec2(-0.91, 0.30), vec2(-0.35, 0.40), vec2(0.10, 0.64),
                                vec2(0.57, 0.35), vec2(0.29, -0.11), vec2(0.78, -0.42), vec2(0.16, -0.82));

#endif

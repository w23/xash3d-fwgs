#ifndef DIRECT_TEMPORAL_CONFIDENCE_GLSL
#define DIRECT_TEMPORAL_CONFIDENCE_GLSL

// Relative luminance gradient shared by projected and reservoir relighting.
vec2 directTemporalConfidence(vec2 gradient, vec2 scale) {
    return 1.0 - clamp(abs(gradient) / max(scale, vec2(1e-5)), 0.0, 1.0);
}

// XY = diffuse/specular confidence, ZW = paired luminance importance.
void gatherDirectConfidence(inout vec2 sum, vec4 probe, int channel, float weight) {
    float importance = weight * probe[channel + 2];

    sum += importance * vec2(probe[channel], 1.0);
}

float resolveDirectConfidence(vec2 sum) {
    return sum.y > 1e-8 ? clamp(sum.x / sum.y, 0.0, 1.0) : 1.0;
}
#endif

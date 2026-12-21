#ifndef REFLECTION_LOBE_GLSL
#define REFLECTION_LOBE_GLSL

#include "reflection_path_config.glsl"

// Store the Schlick base-color influence separately from the white estimator.
// k = 1 at normal incidence; k -> 0 as the microfacet Fresnel approaches white.
float reflectionBaseColorInfluence(vec3 V, vec3 L) {
    vec3 h = V + L;
    float vh = dot(h, h) > 1e-10 ? clamp(dot(V, normalize(h)), 0.0, 1.0) : 0.0;
    float x = 1.0 - vh;
    float x2 = x * x;

    return 1.0 - x2 * x2 * x;
}

vec3 reflectionLobeColor(vec4 lobe, vec3 receiverF0) {
    return lobe.rgb * mix(vec3(1.0), receiverF0, clamp(lobe.a, 0.0, 1.0));
}

vec3 reflectionFinalColor(vec3 color) {
    // Retain the final brightness limit after applying the receiver material,
    // rather than clipping white incident lobes using a donor's material.
    float luma = max(dot(color, vec3(0.2126, 0.7152, 0.0722)), 0.0);

    color *= min(1.0, REFLECTION_PATH_FINAL_LUMINANCE_MAX / max(luma, 1e-6));
    return clamp(color, vec3(0.0), vec3(65504.0));
}

#endif

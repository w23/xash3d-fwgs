#ifndef REFLECTION_LOBE_GLSL
#define REFLECTION_LOBE_GLSL

#include "reflection_path_config.glsl"

#include "lighting_lobe.glsl"

vec3 reflectionFinalColor(vec3 color) {
    // Retain the final brightness limit after applying the receiver material,
    // rather than clipping white incident lobes using a donor's material.
    float luma = max(dot(color, vec3(0.2126, 0.7152, 0.0722)), 0.0);

    color *= min(1.0, REFLECTION_PATH_FINAL_LUMINANCE_MAX / max(luma, 1e-6));
    return clamp(color, vec3(0.0), vec3(65504.0));
}

#endif

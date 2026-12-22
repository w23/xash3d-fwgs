#ifndef LIGHTING_LOBE_GLSL
#define LIGHTING_LOBE_GLSL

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

// Diffuse albedo is applied by the compositor.
vec3 directLobeColor(vec4 lobe, vec3 receiverF0, float metal, bool specular) {
    return specular ? reflectionLobeColor(lobe, receiverF0)
                    : lobe.rgb * ((1.0 - metal) * 0.96 * lobe.a);
}

#endif

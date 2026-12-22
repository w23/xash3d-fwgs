#ifndef RESTIR_MATERIAL_GLSL
#define RESTIR_MATERIAL_GLSL

struct Surface {
    vec3 P, G, N, V;
    vec2 rm;
};

Surface surfaceAt(ivec2 p) {
    vec3 P = imageLoad(position_t, p).xyz;
    vec4 n = imageLoad(normals_gs, p);
    vec3 G = normalDecode(n.xy), N = normalDecode(n.zw);
    float encoded_view = imageLoad(geometry_prev_position, p).w;
    // Avoid evaluating and normalizing the fallback when the primary view exists.
    vec3 V = encoded_view > 0.0 ? primaryView(encoded_view, vec3(0)) : normalize(ubo.ubo.inv_view[3].xyz - P);

    if (dot(G, V) < 0.0) {
        G = -G;
        N = -N;
    }
    return Surface(P + G * 0.001, G, N, V, imageLoad(material_rmxx, p).rg);
}

float viewDepth(vec3 P) {
    return abs((ubo.ubo.view * vec4(P, 1)).z);
}

#include "lighting_lobe.glsl"

#endif

#ifndef DIRECT_RIS_MATERIAL_GLSL
#define DIRECT_RIS_MATERIAL_GLSL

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

vec3 materialResponse(Surface c, vec3 L, vec3 f0, bool specular) {
    // At L=-V the half-vector is undefined. Use the same hdotv=0 limit
    // as the diffuse factor below, keeping zero LTC lobes finite as well.
    if (specular) {
        return dot(L + c.V, L + c.V) > 1e-10 ? spotFresnel(c.V, L, f0) : vec3(1.0);
    }
    // Same diffuse Fresnel/transmission factor as ltcDiffuseAmplitude.
    // Base color remains applied once by the existing compositor.
    vec3 h = L + c.V;
    float hdotv = dot(h, h) > 1e-10 ? abs(dot(normalize(h), c.V)) : 0.0;

    return vec3((1.0 - c.rm.y) * 0.96 * (1.0 - spatialPow5(clamp(1.0 - hdotv, 0.0, 1.0))));
}

#endif

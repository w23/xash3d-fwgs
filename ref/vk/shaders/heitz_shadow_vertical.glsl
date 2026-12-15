#include "heitz_shadow_common.glsl"
layout(set = 0, binding = 24, rgba16f) uniform readonly image2D heitz_noise_blurred;
layout(set = 0, binding = 25, rgba16f) uniform readonly image2D heitz_horizontal_sd;
layout(set = 0, binding = 26, rgba16f) uniform readonly image2D heitz_horizontal_ud;
layout(set = 0, binding = 27, rgba16f) uniform readonly image2D heitz_horizontal_ss;
layout(set = 0, binding = 29, rgba16f) uniform readonly image2D heitz_poly_analytic_diffuse;
layout(set = 0, binding = 30, rgba16f) uniform readonly image2D heitz_point_analytic_diffuse;
layout(set = 0, binding = 31, rgba16f) uniform readonly image2D heitz_poly_analytic_specular;
layout(set = 0, binding = 32, rgba16f) uniform readonly image2D heitz_point_analytic_specular;

// The horizontal pass stores unshadowed specular RGB in the three alpha channels.
void heitzHorizontal(ivec2 p, out vec3 sd, out vec3 ud, out vec3 ss, out vec3 us) {
    const vec4 packed_sd = imageLoad(heitz_horizontal_sd, p);
    const vec4 packed_ud = imageLoad(heitz_horizontal_ud, p);
    const vec4 packed_ss = imageLoad(heitz_horizontal_ss, p);

    sd = packed_sd.rgb;
    ud = packed_ud.rgb;
    ss = packed_ss.rgb;
    us = vec3(packed_sd.a, packed_ud.a, packed_ss.a);
}

struct HeitzShadowPair {
    vec3 shadowed;
    vec3 unshadowed;
};

void heitzSpatialShadow(ivec2 p, ivec2 res, vec4 center, vec3 normal, out HeitzShadowPair diffuse,
                        out HeitzShadowPair specular) {
    const vec2 sigma = heitzSigma(imageLoad(heitz_noise_blurred, p).rg);
    const int radius = min(HEITZ_MAX_RADIUS, int(ceil(3.0 * max(sigma.x, sigma.y))));
    vec3 sd, ud, ss, us;

    heitzHorizontal(p, sd, ud, ss, us);
    vec2 total = vec2(1.0);

    for (int y = -radius; y <= radius; ++y) {
        if (y == 0) {
            continue;
        }
        const ivec2 tap = p + ivec2(0, y);

        if (!heitzInside(tap, res) || center.w <= 0.0) {
            continue;
        }
        vec2 w = exp(-0.5 * float(y * y) / max(sigma * sigma, vec2(1e-8)));

        w *= heitzGeometryWeight(center, normal, tap);
        if (max(w.x, w.y) < 1e-5) {
            continue;
        }
        vec3 tsd, tud, tss, tus;

        heitzHorizontal(tap, tsd, tud, tss, tus);
        sd += tsd * w.x;
        ud += tud * w.x;
        ss += tss * w.y;
        us += tus * w.y;
        total += w;
    }
    // Normalize before decoding so larger kernels do not carry more history weight.
    diffuse = HeitzShadowPair(heitzFilterDecode(sd / total.x), heitzFilterDecode(ud / total.x));
    specular = HeitzShadowPair(heitzFilterDecode(ss / total.y), heitzFilterDecode(us / total.y));
}

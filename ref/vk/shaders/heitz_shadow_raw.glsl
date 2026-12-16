layout(set = 0, binding = 4, rgba16f) uniform readonly image2D light_poly_diffuse;
layout(set = 0, binding = 5, rgba16f) uniform readonly image2D light_point_diffuse;
layout(set = 0, binding = 6, rgba16f) uniform readonly image2D light_poly_specular;
layout(set = 0, binding = 7, rgba16f) uniform readonly image2D light_point_specular;
layout(set = 0, binding = 8, rgba16f) uniform readonly image2D heitz_poly_unshadowed_diffuse;
layout(set = 0, binding = 9, rgba16f) uniform readonly image2D heitz_point_unshadowed_diffuse;

void heitzRaw(ivec2 p, out vec3 sd, out vec3 ud, out vec3 ss, out vec3 us) {
    const vec4 poly_sd = imageLoad(light_poly_diffuse, p);
    const vec4 point_sd = imageLoad(light_point_diffuse, p);
    const vec4 poly_ss = imageLoad(light_poly_specular, p);
    const vec4 point_ss = imageLoad(light_point_specular, p);
    const vec4 poly_ud = imageLoad(heitz_poly_unshadowed_diffuse, p);
    const vec4 point_ud = imageLoad(heitz_point_unshadowed_diffuse, p);

    sd = poly_sd.rgb + point_sd.rgb;
    ss = poly_ss.rgb + point_ss.rgb;
    ud = poly_ud.rgb + point_ud.rgb;
    us = vec3(poly_sd.a, poly_ss.a, poly_ud.a) + vec3(point_sd.a, point_ss.a, point_ud.a);
}

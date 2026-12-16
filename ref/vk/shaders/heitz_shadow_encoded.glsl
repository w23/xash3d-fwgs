layout(set = 0, binding = 4, rgba16f) uniform readonly image2D heitz_encoded_sd;
layout(set = 0, binding = 5, rgba16f) uniform readonly image2D heitz_encoded_ud;
layout(set = 0, binding = 6, rgba16f) uniform readonly image2D heitz_encoded_ss;

// Encoded unshadowed specular RGB is packed into alpha, in sd/ud/ss order.
void heitzEncoded(ivec2 p, out vec3 sd, out vec3 ud, out vec3 ss, out vec3 us) {
    const vec4 packed_sd = imageLoad(heitz_encoded_sd, p);
    const vec4 packed_ud = imageLoad(heitz_encoded_ud, p);
    const vec4 packed_ss = imageLoad(heitz_encoded_ss, p);

    sd = packed_sd.rgb;
    ud = packed_ud.rgb;
    ss = packed_ss.rgb;
    us = vec3(packed_sd.a, packed_ud.a, packed_ss.a);
}

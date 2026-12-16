layout(set = 0, binding = 10, rgba16f) uniform readonly image2D projected_polygon_diffuse;
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D projected_point_diffuse;
layout(set = 0, binding = 12, rgba16f) uniform readonly image2D projected_polygon_specular;
layout(set = 0, binding = 13, rgba16f) uniform readonly image2D projected_point_specular;

void projectedRawDirect(ivec2 pixel, out vec3 diffuse, out vec3 specular) {
    diffuse = imageLoad(projected_polygon_diffuse, pixel).rgb + imageLoad(projected_point_diffuse, pixel).rgb;
    specular = imageLoad(projected_polygon_specular, pixel).rgb + imageLoad(projected_point_specular, pixel).rgb;
}

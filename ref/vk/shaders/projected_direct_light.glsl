#extension GL_EXT_shader_16bit_storage : require
#extension GL_EXT_ray_query : require

#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "color_spaces.glsl"
#include "primary_view.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 1) uniform accelerationStructureEXT tlas;
layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) readonly buffer SBOLights { LightsMetadata m; } lights;
layout(set = 0, binding = 8, align = 1) readonly buffer UBOLightClusters {
	LightCluster clusters_[MAX_LIGHT_CLUSTERS];
} light_grid;
layout(set = 0, binding = 10, rgba32f) uniform readonly image2D position_t;
layout(set = 0, binding = 14, rgba32f) uniform readonly image2D geometry_prev_position;
layout(set = 0, binding = 30, std430) readonly buffer ModelHeaders { ModelHeader a[]; } model_headers;
layout(set = 0, binding = 31, std430) readonly buffer Kusochki { Kusok a[]; } kusochki;
layout(set = 0, binding = 32, std430) readonly buffer Indices { uint16_t a[]; } indices;
layout(set = 0, binding = 33, std430) readonly buffer Vertices { Vertex a[]; } vertices;

#ifdef PROJECTED_RELIGHT
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D prev_normals_gs;
layout(set = 0, binding = 12, rgba8) uniform readonly image2D prev_material_rmxx;
layout(set = 0, binding = 13, rgba8) uniform readonly image2D prev_base_color_a;
layout(set = 0, binding = 15, rgba32f) uniform readonly image2D prev_position_t;
layout(set = 0, binding = 16, rgba32f) uniform readonly image2D projected_donor;
layout(set = 0, binding = 20, rgba16f) uniform writeonly image2D out_projected_relit;
#else
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D normals_gs;
layout(set = 0, binding = 12, rgba8) uniform readonly image2D material_rmxx;
layout(set = 0, binding = 13, rgba8) uniform readonly image2D base_color_a;
layout(set = 0, binding = 20, rgba16f) uniform writeonly image2D PROJECTED_DIFFUSE_OUTPUT;
layout(set = 0, binding = 21, rgba16f) uniform writeonly image2D PROJECTED_SPECULAR_OUTPUT;
#endif

#define RAY_QUERY
#define LIGHT_POLYGON_ANALYTIC 0
#define LIGHT_POINT_ANALYTIC 0
#define DIRECT_PRIMARY_RADIUS_SPLIT
#include "light.glsl"
#include "projected_direct_common.glsl"
#ifdef PROJECTED_RELIGHT
#include "projected_direct_history.glsl"
#endif

void shadeProjectedDirect(vec3 position, float encoded_view, vec4 packed_normals, vec2 rm, vec3 srgb, vec2 xi,
                          out vec3 diffuse, out vec3 specular) {
    diffuse = specular = vec3(0);
    const vec3 to_view = ubo.ubo.inv_view[3].xyz - position;

    if (!(dot(to_view, to_view) > 0.0)) {
        return;
    }
    const vec3 V = primaryView(encoded_view, normalize(to_view));
    vec3 geometry_normal = normalDecode(packed_normals.xy);
    vec3 shading_normal = normalDecode(packed_normals.zw);

    if (dot(V, geometry_normal) < 0.0) {
        geometry_normal = -geometry_normal;
        shading_normal = -shading_normal;
    }
    MaterialProperties material;

    material.base_color = SRGBtoLINEAR(srgb);
    material.roughness = rm.r;
    material.metalness = rm.g;
    computeLighting(position + geometry_normal * .001, shading_normal, V, material, xi, diffuse, specular);
}

void main() {
    if (!projectedDirectEnabled()) {
        return;
    }
    const ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    vec3 diffuse = vec3(0), specular = vec3(0);
#ifdef PROJECTED_RELIGHT
    if (!projectedInside(pixel, projectedBlockExtent()) || !projectedHistoryValid()) {
        return;
    }
    const ivec4 pair = ivec4(imageLoad(projected_donor, pixel));

    if (pair.x >= 0) {
        const ivec2 donor = pair.xy;
        const vec4 previous = imageLoad(geometry_prev_position, pair.zw);
        const vec3 displacement = imageLoad(position_t, pair.zw).xyz - previous.xyz;
        const vec3 position = imageLoad(prev_position_t, donor).xyz + displacement;

        shadeProjectedDirect(position, previous.w, imageLoad(prev_normals_gs, donor),
                             imageLoad(prev_material_rmxx, donor).rg, imageLoad(prev_base_color_a, donor).rgb,
                             directLightXi(donor, projectedPreviousSeed()), diffuse, specular);
    }
#if LIGHT_POLYGON
    const int light_column = 0;
#else
    const int light_column = 1;
#endif
    imageStore(out_projected_relit, projectedTileTexel(pixel, ivec2(light_column, 0)),
               vec4(projectedHalfRadiance(diffuse), 0));
    imageStore(out_projected_relit, projectedTileTexel(pixel, ivec2(light_column, 1)),
               vec4(projectedHalfRadiance(specular), 0));
#else
    if (!projectedInside(pixel, ubo.ubo.res)) {
        return;
    }
    const vec4 position = imageLoad(position_t, pixel);

    if (position.w > 0.0) {
        shadeProjectedDirect(position.xyz, imageLoad(geometry_prev_position, pixel).w, imageLoad(normals_gs, pixel),
                             imageLoad(material_rmxx, pixel).rg, imageLoad(base_color_a, pixel).rgb,
                             directLightXi(pixel, ubo.ubo.random_seed), diffuse, specular);
    }
    imageStore(PROJECTED_DIFFUSE_OUTPUT, pixel, vec4(projectedHalfRadiance(diffuse), 0));
    imageStore(PROJECTED_SPECULAR_OUTPUT, pixel, vec4(projectedHalfRadiance(specular), 0));
#endif
}

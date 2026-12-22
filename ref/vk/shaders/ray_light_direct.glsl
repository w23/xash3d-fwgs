#include "utils.glsl"
#include "noise.glsl"
#include "primary_view.glsl"

#include "ray_kusochki.glsl"
#include "color_spaces.glsl"

#include "heitz_shadow_config.glsl"
#ifdef HEITZ_SHADOWS
vec4 heitz_light_random = vec4(0.5);
float heitz_light_dither = 0.5;

vec3 heitzLightRandom() {
    return heitz_light_random.xyz;
}

float heitzLightDither() {
    // Independent of the three coordinates used for the full surface sample.
    return heitz_light_dither;
}
#endif

#define DIRECT_PRIMARY_RADIUS_SPLIT
#include "light.glsl"

void readNormals(ivec2 uv, out vec3 geometry_normal, out vec3 shading_normal) {
    const vec4 n = imageLoad(normals_gs, uv);

    geometry_normal = normalDecode(n.xy);
    shading_normal = normalDecode(n.zw);
}

void main() {
#ifdef HEITZ_SHADOWS
    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_PROJECTED_SAMPLING) != 0u) {
        return;
    }
#endif
#ifdef RAY_TRACE
    const vec2 uv = (gl_LaunchIDEXT.xy + .5) / gl_LaunchSizeEXT.xy * 2. - 1.;
    const ivec2 pix = ivec2(gl_LaunchIDEXT.xy);
#elif defined(RAY_QUERY)
    const ivec2 pix = ivec2(gl_GlobalInvocationID);
    const ivec2 res = ubo.ubo.res;

    if (any(greaterThanEqual(pix, res))) {
        return;
    }
    const vec2 uv = (gl_GlobalInvocationID.xy + .5) / res * 2. - 1.;
#else
#error You have two choices here. Ray trace, or Rake Yuri. So what it's gonna be, huh? Choose wisely.
#endif

    rand01_state = ubo.ubo.random_seed + pix.x * 1833 + pix.y * 31337;
#if (LIGHT_POLYGON && !LIGHT_POLYGON_ANALYTIC) || (LIGHT_POINT && !LIGHT_POINT_ANALYTIC)
    const vec2 xi = directLightXi(pix, ubo.ubo.random_seed);
#else
    const vec2 xi = vec2(0.0);
#endif
#ifdef HEITZ_SHADOWS
    // Shift the whole mask once per frame, consistently for both light passes.
    const int noise_texture = int(ubo.ubo.blue_noise_2d_texture);
    const ivec2 noise_size = textureSize(textures[noise_texture], 0);
    ivec2 noise_offset = ivec2(0);

    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_REPROJECTION) == 0u) {
        const uvec2 offset = pcg2d(uvec2(ubo.ubo.random_seed, 0x879a3b25u));

        noise_offset = ivec2(offset % uvec2(noise_size));
    }
    const vec4 noise = texelFetch(textures[noise_texture], (pix + noise_offset) % noise_size, 0);
    // UNORM8 bin centers keep barycentric variates strictly inside (0,1).
    heitz_light_random = (noise * 255.0 + 0.5) / 256.0;
    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_AREA_LOD) != 0u) {
        // Alpha is constant in joint_uv_128.png. Use a separate blue-noise
        // selector location so the dither does not condition the shadow sample.
        const vec4 dither = texelFetch(textures[noise_texture],
                                      (pix + noise_offset + ivec2(37, 71)) % noise_size, 0);
        heitz_light_dither = (dither.z * 255.0 + 0.5) / 256.0;
    }
#endif

    const vec4 target = ubo.ubo.inv_proj * vec4(uv.x, uv.y, 1, 1);
    const vec3 camera_view = -normalize((ubo.ubo.inv_view * vec4(target.xyz, 0)).xyz);

    const vec4 material_data = imageLoad(material_rmxx, pix);

    MaterialProperties material;

    material.base_color = SRGBtoLINEAR(imageLoad(base_color_a, pix).rgb);
    material.metalness = material_data.g;
    material.roughness = material_data.r;

#ifdef BRDF_COMPARE
    g_mat_gltf2 = pix.x > ubo.ubo.res.x / 2.;
#endif

    const vec4 pos_t = imageLoad(position_t, pix);

    vec3 diffuse = vec3(0.), specular = vec3(0.);

    if (pos_t.w > 0.) {
        const vec3 V = primaryView(imageLoad(geometry_prev_position, pix).w, camera_view);
        const vec4 packed_normal = imageLoad(normals_gs, pix);
        vec3 geometry_normal = normalDecode(packed_normal.xy);
        vec3 shading_normal = normalDecode(packed_normal.zw);

        if (dot(V, geometry_normal) < 0.0) {
            geometry_normal = -geometry_normal;
            shading_normal = -shading_normal;
        }
#ifdef DEBUG_VALIDATE_EXTRA
        if (IS_INVALIDV(pos_t.xyz) || IS_INVALIDV(geometry_normal)) {
            debugPrintfEXT("ray_light_direct.glsl:%d INVALID pos_t.xyz=(%f,%f,%f) geometry_normal=(%f,%f,%f) "
                           "packed_normal=(%f,%f,%f,%f)",
                           __LINE__, PRIVEC3(pos_t.xyz), PRIVEC3(geometry_normal), PRIVEC4(packed_normal));
        } else
#endif
            computeLighting(pos_t.xyz + geometry_normal * .001, shading_normal, V, material, xi, diffuse, specular);
    }

    DEBUG_VALIDATE_RANGE_VEC3("direct.diffuse", diffuse, 0., 1e6);
    DEBUG_VALIDATE_RANGE_VEC3("direct.specular", specular, 0., 1e6);

#if LIGHT_POINT
#ifdef HEITZ_SHADOWS
    imageStore(out_heitz_point_analytic_diffuse, pix, vec4(heitz_analytic_diffuse, 0.0));
    imageStore(out_heitz_point_analytic_specular, pix, vec4(heitz_analytic_specular, 0.0));
    imageStore(out_heitz_point_unshadowed_diffuse, pix, vec4(heitz_unshadowed_diffuse, heitz_unshadowed_specular.z));
    // Unshadowed specular RGB occupies the alpha channels of these three images.
    imageStore(out_light_point_diffuse, pix, vec4(diffuse, heitz_unshadowed_specular.x));
    imageStore(out_light_point_specular, pix, vec4(specular, heitz_unshadowed_specular.y));
#else
    imageStore(out_light_point_diffuse, pix, vec4(diffuse, 0.f));
    imageStore(out_light_point_specular, pix, vec4(specular, 0.f));
#endif
#endif

#if LIGHT_POLYGON
#ifdef HEITZ_SHADOWS
    imageStore(out_heitz_poly_analytic_diffuse, pix, vec4(heitz_analytic_diffuse, 0.0));
    imageStore(out_heitz_poly_analytic_specular, pix, vec4(heitz_analytic_specular, 0.0));
    imageStore(out_heitz_poly_unshadowed_diffuse, pix, vec4(heitz_unshadowed_diffuse, heitz_unshadowed_specular.z));
    // Unshadowed specular RGB occupies the alpha channels of these three images.
    imageStore(out_light_poly_diffuse, pix, vec4(diffuse, heitz_unshadowed_specular.x));
    imageStore(out_light_poly_specular, pix, vec4(specular, heitz_unshadowed_specular.y));
#else
    imageStore(out_light_poly_diffuse, pix, vec4(diffuse, 0.f));
    imageStore(out_light_poly_specular, pix, vec4(specular, 0.f));
#endif
#endif
}

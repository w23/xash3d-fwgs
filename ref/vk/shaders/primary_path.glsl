#ifndef PRIMARY_PATH_GLSL
#define PRIMARY_PATH_GLSL
#define GLSL
#include "ray_interop.h"
#undef GLSL

#define RAY_QUERY
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 1) uniform accelerationStructureEXT tlas;

layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) uniform samplerCube skybox;

#ifndef VOLUMETRIC_PASS
layout(set = 0, binding = 10, rgba8) uniform writeonly image2D out_base_color_a;
layout(set = 0, binding = 11, rgba32f) uniform writeonly image2D out_position_t;
layout(set = 0, binding = 12, rgba16f) uniform writeonly image2D out_normals_gs;
layout(set = 0, binding = 13, rgba8) uniform writeonly image2D out_material_rmxx;
layout(set = 0, binding = 16, rgba16f) uniform writeonly image2D out_legacy_blend;
layout(set = 0, binding = 19, rgba16f) uniform writeonly image2D out_emissive;
layout(set = 0, binding = 20, rgba32f) uniform writeonly image2D out_geometry_prev_position;
layout(set = 0, binding = 21, rgba16f) uniform writeonly image2D out_translucency;
layout(set = 0, binding = 22, rgba32f) uniform writeonly image2D out_volume_guide;
#else
layout(set = 0, binding = 10, rgba16f) uniform writeonly image2D out_volume_raw;
layout(set = 0, binding = 11, rgba32f) uniform writeonly image2D out_volume_raw_guide;
layout(set = 0, binding = 12, rgba32f) uniform writeonly image2D out_volume_raw_anchor;
#endif

layout(set = 0, binding = 30, std430) readonly buffer ModelHeaders { ModelHeader a[]; } model_headers;
layout(set = 0, binding = 31, std430) readonly buffer Kusochki { Kusok a[]; } kusochki;
layout(set = 0, binding = 32, std430) readonly buffer Indices { uint16_t a[]; } indices;
layout(set = 0, binding = 33, std430) readonly buffer Vertices { Vertex a[]; } vertices;

#include "transparency_faces.glsl"
#include "ray_primary_common.glsl"
#include "ray_primary_hit.glsl"
#include "ray_lightmap.glsl"
#include "lc_sampling.glsl"
#include "lc_trace.glsl"
#include "primary_view.glsl"
#include "rt_fog.glsl"
#include "volumetric_medium.glsl"

#include "trace_simple_blending.glsl"
#include "trace_decals.glsl"
#include "skybox.glsl"

struct Ray {
	vec3 origin, direction;
	float dist;
};

const float RAY_ORIGIN_OFFSET = 0.01;
const float SECONDARY_RAY_DISTANCE = 10000.0;
const float MIN_TRANSMISSION = 0.001;
const int MAX_PRIMARY_SEGMENTS = 32;

const RayPayloadPrimary EMPTY_HIT = RayPayloadPrimary(vec4(0), vec4(0), vec4(0), vec4(0), vec4(0), vec4(0));

vec4 primary_volume_guide = vec4(0);
vec4 primary_volume_anchor = vec4(0);
#ifdef VOLUMETRIC_PASS
#include "volumetric_lighting.glsl"
#endif

vec3 clipToWorldSpace(vec3 clip) {
	const vec4 eye_space = ubo.ubo.inv_proj * vec4(clip, 1.);
	return (ubo.ubo.inv_view * vec4(eye_space.xyz / eye_space.w, 1.)).xyz;
}

Ray getPrimaryRay(in vec2 uv) {
	uv = uv * 2. - 1.;
	const vec3 world_near = clipToWorldSpace(vec3(uv, 0.));
	const vec3 world_far = clipToWorldSpace(vec3(uv, 1.));

	Ray ret;
	ret.origin = world_near;
	ret.direction = world_far - world_near;
	ret.dist = length(ret.direction);
	ret.direction /= ret.dist;
	return ret;
}

void tracePrimarySegment(rayQueryEXT rq, Ray ray, float t_min) {
	// Refractive instances disable hardware face culling and use the per-material rule below.
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsCullFrontFacingTrianglesEXT,
		GEOMETRY_BIT_OPAQUE | GEOMETRY_BIT_ALPHA_TEST | GEOMETRY_BIT_REFRACTIVE,
		ray.origin, t_min, ray.direction, ray.dist);
	while (rayQueryProceedEXT(rq)) {
		const uint kusok_index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(rq, false) +
			rayQueryGetIntersectionGeometryIndexEXT(rq, false));
		const Material material = getKusok(kusok_index).material;
		const ModelHeader model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, false));
		const bool translucent = model.mode == MATERIAL_MODE_TRANSLUCENT;
		if (!transparencyFaceVisible(material.refraction_ior,
			(material.surface_flags & SURFACE_FLAG_LIQUID) != 0u, translucent,
			rayQueryGetIntersectionFrontFaceEXT(rq, false)))
			continue;

		// Translucent alpha is blending, not a binary hole. Physical transparency ignores alpha.
		if (translucent || material.refraction_ior > 0.0 || material.tex_base_color == TEX_BASE_SKYBOX) {
			rayQueryConfirmIntersectionEXT(rq);
			continue;
		}

		const AlphaCandidateGeometry geom = readCandidateAlphaGeometry(rq);
		if (textureLod(textures[nonuniformEXT(material.tex_base_color)], geom.uv, 0.0).a >= 0.1)
			rayQueryConfirmIntersectionEXT(rq);
	}
}

#ifndef VOLUMETRIC_PASS
vec3 cachedReflection(vec3 origin, vec3 direction, float roughness, float path_length) {
	rayQueryEXT rq;
	lcTraceRay(rq, origin, direction);
	const bool committed = rayQueryGetIntersectionTypeEXT(rq, true) == gl_RayQueryCommittedIntersectionTriangleEXT;
	const float distance = committed ? rayQueryGetIntersectionTEXT(rq, true) : LC_TRACE_DISTANCE;
	const vec4 blend = traceBounceBlending(origin, direction, distance);
	if (committed) {
		RayPayloadPrimary hit = EMPTY_HIT;
		primaryRayHit(rq, hit, path_length);
		if (hit.hit_t.w > 0.0) {
			if ((ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_BLENDING_FOR_BOUNCES) == 0u) {
				traceDecals(hit);
			}
			return blend.rgb + blend.a * (lcCachedIrradiance(rayLightmapUV(rq), normalDecode(hit.normals_gs.zw))
				* hit.base_color_a.rgb + hit.emissive.rgb);
		}
	}
	const float sky_lod = roughness * float(textureQueryLevels(skybox) - 1);
	return blend.rgb + blend.a * sampleSkybox(direction, sky_lod);
}

vec3 shadeTranslucent(rayQueryEXT rq, RayPayloadPrimary hit, OpticalInterface surface, vec3 incoming,
	float path_length, bool dielectric, float decal_revealage) {
	const vec3 G = surface.geometry_normal;
	const vec3 N = surface.shading_normal;
	const vec3 base_color = hit.base_color_a.rgb;
	const float metalness = hit.material_rmxx.g;
	const float opacity = clamp(hit.base_color_a.a, 0.0, 1.0);
	const float shaded_coverage = dielectric ? 1.0 - decal_revealage : opacity;
	const float diffuse_weight = shaded_coverage * (1.0 - metalness);
	const bool reflections = (ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_REFLECTION) == 0u;
	bool has_lightmap = false;
	vec3 irradiance = vec3(0);
	if (diffuse_weight > 0.0) irradiance = lcCachedIrradiance(rayLightmapUV(rq), N, has_lightmap);
	vec3 reflected = vec3(0);
	if (reflections || (diffuse_weight > 0.0 && !has_lightmap)) {
		const vec3 incident = cachedReflection(hit.hit_t.xyz + G * RAY_ORIGIN_OFFSET, surface.reflected,
			clamp(hit.material_rmxx.r, 0.0, 1.0), path_length);
		// Unmapped alpha-blended surfaces and decals reuse the reflected ray for diffuse lighting.
		if (!has_lightmap) irradiance = incident;
		if (reflections) reflected = incident;
	}
	if (reflections) {
		const vec3 F0 = mix(vec3(0.04), base_color, metalness);
		const vec3 fresnel = mix(F0, vec3(1), pow(clamp(1.0 + dot(incoming, N), 0.0, 1.0), 5.0));
		vec3 reflectance = shaded_coverage * fresnel;
		if (dielectric) reflectance += vec3(decal_revealage * surface.reflectance);
		reflected *= reflectance;
	}

	// The diffuse cache combines direct and indirect light, so do not blanket-occlude it.
	float ao = hit.material_rmxx.b;

	if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0u) {
		ao = 1.0;
	}

	if (!has_lightmap) {
		irradiance *= ao;
	}

	reflected *= ao;

	return diffuse_weight * irradiance * base_color + opacity * hit.emissive.rgb + reflected;
}
#endif

void primaryMediaSegment(Ray ray, inout RayFog fog, float distance, float fog_distance,
    float path_length, bool sky, bool first, inout vec3 radiance, inout float weight, inout uint volume_mask) {
#ifdef VOLUMETRIC_PASS
    radiance += weight * volumeIntegrateSegment(ray.origin, ray.direction, distance, fog_distance,
        path_length, fog, sky, first, primary_volume_anchor);
    vec3 ignored = vec3(0);
    rtFogSegment(fog, fog_distance, sky, first, ignored, weight);
#else
    rtFogSegment(fog, fog_distance, sky, first, radiance, weight);
#endif
    if (!fog.liquid) {
        uint mask;
        weight *= exp(-volumeOpticalDepth(ray.origin, ray.direction, distance, mask));
        volume_mask |= mask;
    }
    primary_volume_guide.y = path_length + distance;
}

vec4 tracePrimaryPath(Ray ray, out RayPayloadPrimary background, out float first_hit) {
	background = EMPTY_HIT;
	first_hit = ray.dist;
	RayFog fog = rtInitialFog();
	uint volume_mask = 0u, water_boundaries = 0u;
	uint water_key = fog.liquid ? xxhash32(floatBitsToUint(fog.color.rgb)) : 0u;
	vec3 radiance = vec3(0);
	float weight = 1.0;
	float path_length = 0.0;
	float segment_offset = 0.0;
	bool refracted = false;

	for (int layer = 0; layer < MAX_PRIMARY_SEGMENTS; ++layer) {
		const bool first = layer == 0;
		rayQueryEXT rq;
		tracePrimarySegment(rq, ray, first ? 0.0 : 0.001);
		if (rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionTriangleEXT) {
			const float distance = rtLiquidVolumetric(fog) || (!first && fog.liquid) ? ray.dist : rtSkyFogDistance(ray.direction);
			primaryMediaSegment(ray, fog, ray.dist, distance, path_length, true, first, radiance, weight, volume_mask);
			background.emissive.rgb = sampleSkybox(ray.direction);
			break;
		}

		const float hit_t = rayQueryGetIntersectionTEXT(rq, true);
		if (first) first_hit = hit_t;
		RayPayloadPrimary hit = EMPTY_HIT;
		OpticalInterface surface;
		primaryRayHit(rq, hit, path_length, surface, true);
		const bool sky = hit.hit_t.w < 0.0;
		const float segment_length = hit_t + segment_offset;
		const float fog_distance = rtLiquidVolumetric(fog) ? segment_length : first
			? (sky ? rtSkyFogDistance(ray.direction) : rtFogDepth(hit.hit_t.xyz))
			: (fog.liquid ? segment_length : abs((ubo.ubo.view * vec4(ray.direction * segment_length, 0.0)).z));
		primaryMediaSegment(ray, fog, segment_length, fog_distance, path_length, sky, first, radiance, weight, volume_mask);
		if (sky) {
			background = hit;
			break;
		}

		const uint kusok_index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(rq, true) +
			rayQueryGetIntersectionGeometryIndexEXT(rq, true));
		const Material material = getKusok(kusok_index).material;
		const ModelHeader model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, true));
		const bool dielectric = material.refraction_ior > 0.0;
		const float decal_revealage = traceDecals(hit);
		if (model.mode != MATERIAL_MODE_TRANSLUCENT && !dielectric) {
			background = hit;
			background.hit_t.w += path_length;
			if (refracted) background.prev_pos_t.w = encodePrimaryView(-ray.direction);
			// Water caustics use the independently maintained water-crossing mask,
			// even when diffuse GI or surface bounce lighting is disabled.
			if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) == 0u)
				background.emissive.w = lcCachedWaterMask(rayLightmapUV(rq));
			break;
		}

		const float opacity = clamp(hit.base_color_a.a, 0.0, 1.0);
#ifndef VOLUMETRIC_PASS
		if (opacity > 0.0 && weight > 0.0) {
		radiance += weight * shadeTranslucent(rq, hit, surface, ray.direction,
				path_length + segment_length, dielectric, decal_revealage);
		}
#endif
		weight *= dielectric ? (1.0 - surface.reflectance) * decal_revealage : 1.0 - opacity;
		if (weight < MIN_TRANSMISSION || layer + 1 == MAX_PRIMARY_SEGMENTS) {
			weight = 0.0;
			break;
		}

		if ((material.surface_flags & SURFACE_FLAG_LIQUID) != 0u) {
			++water_boundaries;
			water_key = xxhash32(uvec2(water_key, xxhash32(floatBitsToUint(material.liquid_fog.rgb))));
		}
		rtCrossLiquid(fog, material, ray.direction, hit.normals_gs);
		ray.direction = normalize(surface.transmitted);
		refracted = refracted || material.refraction_ior > 1.0;
		// Move across the geometric plane even at grazing angles, clear of the hit triangle and its coplanar copies.
		const bool offset_from_plane = dielectric || (material.surface_flags & SURFACE_FLAG_LIQUID) != 0u;
		const vec3 origin_offset = (offset_from_plane ? -surface.geometry_normal : ray.direction) * RAY_ORIGIN_OFFSET;
		ray.origin = hit.hit_t.xyz + origin_offset;
		ray.dist = SECONDARY_RAY_DISTANCE;
		path_length += segment_length;
		segment_offset = max(0.0, dot(ray.direction, origin_offset));
	}
	primary_volume_guide.x = first_hit;
	primary_volume_guide.z = float(water_key & 0x00ffffffu);
	primary_volume_guide.w = float(volume_mask + (water_boundaries << 17u));
	return vec4(clamp(radiance, vec3(0), vec3(65504)), 1.0 - weight);
}

void main() {
	const ivec2 pix = ivec2(gl_GlobalInvocationID);
#ifdef VOLUMETRIC_PASS
	const ivec2 res = volumeResolution();
	if (any(greaterThanEqual(pix, res))) return;
	if (!volumeEnabled()) {
		imageStore(out_volume_raw, pix, vec4(0));
		imageStore(out_volume_raw_guide, pix, vec4(0));
		imageStore(out_volume_raw_anchor, pix, vec4(0));
		return;
	}
	volume_seed = xxhash32(uvec3(uvec2(pix), ubo.ubo.random_seed));
#else
	const ivec2 res = ubo.ubo.res;
	if (any(greaterThanEqual(pix, res))) return;
#endif

	// Identical pixel-centre rays in the full and reduced passes, including odd resolutions.
#ifdef VOLUMETRIC_PASS
	const vec2 camera_pixel = min((vec2(pix) + 0.5) * float(ubo.ubo.volumetric_divisor), vec2(ubo.ubo.res) - 0.5);
	const Ray ray = getPrimaryRay(camera_pixel / vec2(ubo.ubo.res));
#else
	const Ray ray = getPrimaryRay((vec2(pix) + 0.5) / res);
#endif
	RayPayloadPrimary payload;
	float first_hit;
	const vec4 translucency = tracePrimaryPath(ray, payload, first_hit);
#ifdef VOLUMETRIC_PASS
	imageStore(out_volume_raw, pix, vec4(translucency.rgb, 0));
	imageStore(out_volume_raw_guide, pix, primary_volume_guide);
	imageStore(out_volume_raw_anchor, pix, primary_volume_anchor);
#else
	const vec4 blend = traceLegacyBlending(ray.origin, ray.direction, first_hit);
	imageStore(out_legacy_blend, pix, blend);
	imageStore(out_translucency, pix, translucency);

	imageStore(out_position_t, pix, payload.hit_t);
	imageStore(out_base_color_a, pix, LINEARtoSRGB(payload.base_color_a));
	imageStore(out_normals_gs, pix, payload.normals_gs);
	imageStore(out_material_rmxx, pix, payload.material_rmxx);
	imageStore(out_emissive, pix, payload.emissive);
	imageStore(out_geometry_prev_position, pix, payload.prev_pos_t);
	imageStore(out_volume_guide, pix, primary_volume_guide);
#endif
}

#endif

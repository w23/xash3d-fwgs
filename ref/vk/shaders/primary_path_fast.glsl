#ifndef PRIMARY_PATH_FAST_GLSL
#define PRIMARY_PATH_FAST_GLSL
#define GLSL
#include "ray_interop.h"
#undef GLSL

#define RAY_QUERY
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 1) uniform accelerationStructureEXT tlas;

layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) uniform samplerCube skybox;

layout(set = 0, binding = 10, rgba8) uniform writeonly image2D out_base_color_a;
layout(set = 0, binding = 11, rgba32f) uniform writeonly image2D out_position_t;
layout(set = 0, binding = 12, rgba16f) uniform writeonly image2D out_normals_gs;
layout(set = 0, binding = 13, rgba8) uniform writeonly image2D out_material_rmxx;
layout(set = 0, binding = 16, rgba16f) uniform writeonly image2D out_legacy_blend;
layout(set = 0, binding = 19, rgba16f) uniform writeonly image2D out_emissive;
layout(set = 0, binding = 20, rgba32f) uniform writeonly image2D out_geometry_prev_position;
layout(set = 0, binding = 21, rgba16f) uniform writeonly image2D out_translucency;
layout(set = 0, binding = 22, rgba32f) uniform writeonly image2D out_volume_guide;
layout(set = 0, binding = 23, rgba16f) uniform writeonly image2D out_volume_raw;
layout(set = 0, binding = 24, rgba32f) uniform writeonly image2D out_volume_raw_guide;
layout(set = 0, binding = 25, rgba32f) uniform writeonly image2D out_volume_raw_anchor;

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

#include "primary_blending.glsl"
#include "skybox.glsl"

struct Ray {
	vec3 origin, direction;
	float dist;
};

const float RAY_ORIGIN_OFFSET = 0.01;
const float SECONDARY_RAY_DISTANCE = 10000.0;
const float MIN_TRANSMISSION = 0.001;
const int MAX_PRIMARY_SEGMENTS = 32;
const uint MAX_PRIMARY_LEGACY_LAYERS = 64u;
const int MAX_PRIMARY_INTERSECTIONS = MAX_PRIMARY_SEGMENTS + int(MAX_PRIMARY_LEGACY_LAYERS);

const RayPayloadPrimary EMPTY_HIT = RayPayloadPrimary(vec4(0), vec4(0), vec4(0), vec4(0), vec4(0), vec4(0));

vec4 primary_volume_guide = vec4(0);
vec4 primary_volume_anchor = vec4(0);
vec3 primary_volume_radiance = vec3(0);
bool primary_integrate_volume = false;
#include "volumetric_lighting.glsl"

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

// Find the next occluding/blended surface. ADD/GLOW never commit a hit:
// their entire contribution is summed over the resolved interval below.
bool tracePrimarySegment(rayQueryEXT rq, Ray ray, float t_min, uint mask, float alpha_lod, out bool has_additive) {
	has_additive = false;
	if (t_min > ray.dist) return false;
	// Refractive instances disable hardware face culling and use the per-material rule below.
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsCullFrontFacingTrianglesEXT,
		mask,
		ray.origin, t_min, ray.direction, ray.dist);
	while (rayQueryProceedEXT(rq)) {
		const uint kusok_index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(rq, false) +
			rayQueryGetIntersectionGeometryIndexEXT(rq, false));
		const ModelHeader model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, false));
		if (model.mode == MATERIAL_MODE_DECAL) continue;
		if (primaryAdditiveMode(model.mode)) {
			has_additive = true;
			continue;
		}
		const Material material = getKusok(kusok_index).material;
		const bool translucent = model.mode == MATERIAL_MODE_TRANSLUCENT;
		if (!primaryLegacyMode(model.mode) && !transparencyFaceVisible(material.refraction_ior,
			(material.surface_flags & SURFACE_FLAG_LIQUID) != 0u, translucent,
			rayQueryGetIntersectionFrontFaceEXT(rq, false)))
			continue;

		// Alpha clipping stays deterministic; MIX, glass and water keep
		// their nearest-surface ordering.
		if (model.mode == MATERIAL_MODE_OPAQUE_ALPHA_TEST && material.tex_base_color != TEX_BASE_SKYBOX) {
			const AlphaCandidateGeometry geom = readCandidateAlphaGeometry(rq);
			if (textureLod(textures[nonuniformEXT(material.tex_base_color)], geom.uv, alpha_lod).a < 0.1)
				continue;
		}
		rayQueryConfirmIntersectionEXT(rq);
	}
	return rayQueryGetIntersectionTypeEXT(rq, true) == gl_RayQueryCommittedIntersectionTriangleEXT;
}

// MIX advances past the consumed surface. Additive layers do not advance the ray.
float primaryNextT(float t) {
	return uintBitsToFloat(floatBitsToUint(max(t, 0.0)) + 1u);
}

// Never confirm a candidate: every ADD/GLOW hit, including coincident sprites,
// contributes. No depth sort, tie breaking, hit array or additive-layer limit.
vec3 primaryAdditiveSegment(Ray ray, float t_min, float t_max, bool camera_segment,
	bool attenuate, RayFog fog, float media_t, float segment_offset) {
	vec3 sum = vec3(0);
	if (t_min > t_max) return sum;
	rayQueryEXT rq;
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsCullFrontFacingTrianglesEXT | gl_RayFlagsNoOpaqueEXT,
		GEOMETRY_BIT_BLEND, ray.origin, t_min, ray.direction, t_max);
	while (rayQueryProceedEXT(rq)) {
		const ModelHeader model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, false));
		if (!primaryAdditiveMode(model.mode)) continue;
		const vec3 value = primaryLegacyLayer(rq, model, false).rgb;
		float transmission = 1.0;
		if (attenuate) {
			const float hit_t = rayQueryGetIntersectionTEXT(rq, false);
			const float distance = max(hit_t - media_t, 0.0) + (media_t == 0.0 ? segment_offset : 0.0);
			const float fog_distance = fog.liquid ? distance : camera_segment
				? max(rtFogDepth(ray.origin + ray.direction * hit_t) - fog.distance, 0.0)
				: abs((ubo.ubo.view * vec4(ray.direction * distance, 0.0)).z);
			transmission = rtFogSegmentTransmission(fog, fog_distance, false, camera_segment);
			if (!fog.liquid) {
				uint ignored_mask;
				transmission *= exp(-volumeOpticalDepth(ray.origin + ray.direction * media_t,
					ray.direction, distance, ignored_mask));
			}
		}
		sum += transmission * (camera_segment ? value : SRGBtoLINEAR(value));
	}
	return sum;
}

vec3 cachedReflection(vec3 origin, vec3 direction, float roughness, float path_length) {
	vec4 blend = vec4(0, 0, 0, 1);
	uint mask = GEOMETRY_BIT_OPAQUE | GEOMETRY_BIT_ALPHA_TEST;
	if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) == 0u &&
		((ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_BLENDING_FOR_BOUNCES) == 0u || roughness <= 0.05))
		mask |= GEOMETRY_BIT_BLEND;
	const Ray ray = Ray(origin, direction, LC_TRACE_DISTANCE);
	float t_min = 0.0;
	for (uint layer = 0u; layer <= MAX_PRIMARY_LEGACY_LAYERS; ++layer) {
		// On overflow still resolve the background instead of losing it.
		if (layer == MAX_PRIMARY_LEGACY_LAYERS) mask &= ~uint(GEOMETRY_BIT_BLEND);
		rayQueryEXT rq;
		bool has_additive;
		const bool committed = tracePrimarySegment(rq, ray, t_min, mask, 2.0, has_additive);
		if (has_additive)
			blend.rgb += blend.a * primaryAdditiveSegment(ray, t_min,
				committed ? rayQueryGetIntersectionTEXT(rq, true) : ray.dist,
				true, false, rtInitialFog(), 0.0, 0.0);
		if (!committed) break;
		const ModelHeader model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, true));
		if (primaryLegacyMode(model.mode)) {
			const vec4 value = primaryLegacyLayer(rq, model);
			blend.rgb += blend.a * value.rgb;
			blend.a *= value.a;
			t_min = primaryNextT(rayQueryGetIntersectionTEXT(rq, true));
			continue;
		}
		RayPayloadPrimary hit = EMPTY_HIT;
		primaryRayHit(rq, hit, path_length);
		if (hit.hit_t.w > 0.0) {
			return SRGBtoLINEAR(blend.rgb) + blend.a *
				(lcCachedIrradiance(rayLightmapUV(rq), normalDecode(hit.normals_gs.zw))
				* ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0u ? 1.0 : hit.material_rmxx.a) * hit.base_color_a.rgb + hit.emissive.rgb);
		}
		break;
	}
	const float sky_lod = roughness * float(textureQueryLevels(skybox) - 1);
	return SRGBtoLINEAR(blend.rgb) + blend.a * sampleSkybox(direction, sky_lod);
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

	// The combined cache receives direct AO only when the material opts in.
	float ao = hit.material_rmxx.b;
	float direct_ao = hit.material_rmxx.a;

	if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0u) {
		ao = 1.0;
		direct_ao = 1.0;
	}

	irradiance *= has_lightmap ? direct_ao : ao;

	reflected *= ao;

	return diffuse_weight * irradiance * base_color + opacity * hit.emissive.rgb + reflected;
}

void primaryMediaSegment(Ray ray, inout RayFog fog, float distance, float fog_distance,
    float path_length, bool sky, bool first, inout vec3 radiance, inout float weight, inout uint volume_mask) {
    if (primary_integrate_volume) {
        primary_volume_radiance += weight * volumeIntegrateSegment(ray.origin, ray.direction, distance, fog_distance,
            path_length, fog, sky, first, primary_volume_anchor);
    }
    rtFogSegment(fog, fog_distance, sky, first, radiance, weight);
    if (!fog.liquid) {
        uint mask;
        weight *= exp(-volumeOpticalDepth(ray.origin, ray.direction, distance, mask));
        volume_mask |= mask;
    }
    primary_volume_guide.y = path_length + distance;
}

vec4 tracePrimaryPath(Ray ray, out RayPayloadPrimary background, out float first_hit, out vec4 legacy) {
	background = EMPTY_HIT;
	first_hit = ray.dist;
	legacy = vec4(0, 0, 0, 1);
	RayFog fog = rtInitialFog();
	uint volume_mask = 0u, water_boundaries = 0u;
	uint water_key = fog.liquid ? xxhash32(floatBitsToUint(fog.color.rgb)) : 0u;
	vec3 radiance = vec3(0);
	float weight = 1.0;
	float path_length = 0.0;
	float segment_offset = 0.0;
	float t_min = 0.0, media_t = 0.0;
	bool refracted = false, camera_segment = true;
	uint legacy_layers = 0u, physical_layers = 0u;

	for (int layer = 0; layer < MAX_PRIMARY_INTERSECTIONS; ++layer) {
		uint mask = GEOMETRY_BIT_OPAQUE | GEOMETRY_BIT_ALPHA_TEST | GEOMETRY_BIT_REFRACTIVE;
		if (legacy_layers < MAX_PRIMARY_LEGACY_LAYERS) mask |= GEOMETRY_BIT_BLEND;
		rayQueryEXT rq;
		bool has_additive;
		const bool committed = tracePrimarySegment(rq, ray, t_min, mask, 0.0, has_additive);
		const float hit_t = committed ? rayQueryGetIntersectionTEXT(rq, true) : ray.dist;
		if (layer == 0) first_hit = hit_t;
		if (has_additive) {
			const vec3 additive = primaryAdditiveSegment(ray, t_min, hit_t,
				camera_segment, true, fog, media_t, segment_offset);
			// weight covers medium attenuation up to media_t; the additive query
			// evaluates only the remaining interval to each sprite. Keep MIX
			// revealage separate so neither factor is applied twice.
			if (camera_segment) legacy.rgb += legacy.a * weight * additive;
			else radiance += weight * additive;
		}

		uint kusok_index = 0u;
		ModelHeader model;
		bool legacy_hit = false, sky = !committed;
		if (committed) {
			kusok_index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(rq, true) +
				rayQueryGetIntersectionGeometryIndexEXT(rq, true));
			model = getModelHeader(rayQueryGetIntersectionInstanceIdEXT(rq, true));
			legacy_hit = primaryLegacyMode(model.mode);
			sky = getKusok(kusok_index).material.tex_base_color == TEX_BASE_SKYBOX;
		}

		// Integrate only the new interval, before applying this surface's
		// opacity. A particle keeps the query origin/direction unchanged.
		const float offset = media_t == 0.0 ? segment_offset : 0.0;
		const float segment_length = max(hit_t - media_t, 0.0) + offset;
		const float media_path_length = path_length + media_t + (media_t > 0.0 ? segment_offset : 0.0);
		const Ray media_ray = Ray(ray.origin + ray.direction * media_t, ray.direction, segment_length);
		const float fog_distance = rtLiquidVolumetric(fog) || fog.liquid ? segment_length : camera_segment
			? max((sky ? rtSkyFogDistance(ray.direction) : rtFogDepth(ray.origin + ray.direction * hit_t)) - fog.distance, 0.0)
			: abs((ubo.ubo.view * vec4(ray.direction * segment_length, 0.0)).z);
		primaryMediaSegment(media_ray, fog, segment_length, fog_distance, media_path_length,
			sky, camera_segment, radiance, weight, volume_mask);

		if (!committed) {
			background.emissive.rgb = sampleSkybox(ray.direction);
			break;
		}
		if (legacy_hit) {
			const vec4 value = primaryLegacyLayer(rq, model);
			if (camera_segment) {
				// Preserve the renderer's sRGB legacy overlay on the camera
				// segment; transmitted layers are composed in linear HDR.
				legacy.rgb += legacy.a * value.rgb;
				legacy.a *= value.a;
			} else {
				radiance += weight * SRGBtoLINEAR(value.rgb);
				weight *= value.a;
			}
			++legacy_layers;
			media_t = hit_t;
			t_min = primaryNextT(hit_t);
			continue;
		}

		RayPayloadPrimary hit = EMPTY_HIT;
		OpticalInterface surface;
		const float decal_revealage = primaryRayHit(rq, hit, path_length, surface, true, true);
		if (sky) {
			background = hit;
			break;
		}
		const Material material = getKusok(kusok_index).material;
		const bool dielectric = material.refraction_ior > 0.0;
		if (model.mode != MATERIAL_MODE_TRANSLUCENT && !dielectric) {
			background = hit;
			background.hit_t.w += path_length;
			if (refracted) background.prev_pos_t.w = encodePrimaryView(-ray.direction);
			if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) == 0u)
				background.emissive.w = lcCachedWaterMask(rayLightmapUV(rq));
			break;
		}

		const float opacity = clamp(hit.base_color_a.a, 0.0, 1.0);
		if (opacity > 0.0 && weight > 0.0) {
			radiance += weight * shadeTranslucent(rq, hit, surface, ray.direction,
				path_length + hit_t + segment_offset, dielectric, decal_revealage);
		}
		weight *= dielectric ? (1.0 - surface.reflectance) * decal_revealage : 1.0 - opacity;
		++physical_layers;
		if (weight < MIN_TRANSMISSION || physical_layers == uint(MAX_PRIMARY_SEGMENTS)) {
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
		const bool offset_from_plane = dielectric || (material.surface_flags & SURFACE_FLAG_LIQUID) != 0u;
		const vec3 origin_offset = (offset_from_plane ? -surface.geometry_normal : ray.direction) * RAY_ORIGIN_OFFSET;
		ray.origin = hit.hit_t.xyz + origin_offset;
		ray.dist = SECONDARY_RAY_DISTANCE;
		path_length += hit_t + segment_offset;
		segment_offset = max(0.0, dot(ray.direction, origin_offset));
		t_min = 0.001;
		media_t = 0.0;
		camera_segment = false;
	}
	primary_volume_guide.x = first_hit;
	primary_volume_guide.z = float(water_key & 0x00ffffffu);
	primary_volume_guide.w = float(volume_mask + (water_boundaries << 17u));
	return vec4(clamp(radiance, vec3(0), vec3(65504)), 1.0 - weight);
}

void main() {
	const ivec2 res = ubo.ubo.res;
	const int stride = int(ubo.ubo.volumetric_divisor);
	const ivec2 group = ivec2(gl_WorkGroupID.xy);
	const ivec2 phase = group % stride;
	const ivec2 volume_pixel = (group / stride) * 8 + ivec2(gl_LocalInvocationID.xy);
	const ivec2 pix = volume_pixel * stride + phase;
	if (any(greaterThanEqual(pix, res))) return;

	// All lanes of an interior workgroup share this decision. At a partial
	// screen edge, choose the last valid pixel of the reduced cell instead.
	const ivec2 volume_phase = min(ivec2(stride / 2), res - 1 - volume_pixel * stride);
	const bool volume_sample = all(equal(phase, volume_phase));
	primary_integrate_volume = volume_sample && volumeEnabled();
	if (primary_integrate_volume)
		volume_seed = xxhash32(uvec3(uvec2(volume_pixel), ubo.ubo.random_seed));

	const Ray ray = getPrimaryRay((vec2(pix) + 0.5) / vec2(res));
	RayPayloadPrimary payload;
	float first_hit;
	vec4 blend;
	const vec4 translucency = tracePrimaryPath(ray, payload, first_hit, blend);
	imageStore(out_legacy_blend, pix, blend);
	imageStore(out_translucency, pix, translucency);

	imageStore(out_position_t, pix, payload.hit_t);
	imageStore(out_base_color_a, pix, LINEARtoSRGB(payload.base_color_a));
	imageStore(out_normals_gs, pix, payload.normals_gs);
	imageStore(out_material_rmxx, pix, payload.material_rmxx);
	imageStore(out_emissive, pix, payload.emissive);
	imageStore(out_geometry_prev_position, pix, payload.prev_pos_t);
	imageStore(out_volume_guide, pix, primary_volume_guide);
	if (volume_sample) {
		imageStore(out_volume_raw, volume_pixel, vec4(clamp(primary_volume_radiance, vec3(0), vec3(65504)), 0));
		imageStore(out_volume_raw_guide, volume_pixel, primary_integrate_volume ? primary_volume_guide : vec4(0));
		imageStore(out_volume_raw_anchor, volume_pixel, primary_volume_anchor);
	}
}

#endif

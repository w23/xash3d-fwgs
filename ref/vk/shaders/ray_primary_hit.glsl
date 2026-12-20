#ifndef RAY_PRIMARY_HIT_GLSL_INCLUDED
#define RAY_PRIMARY_HIT_GLSL_INCLUDED
#extension GL_EXT_nonuniform_qualifier : enable

#include "debug.glsl"
#include "utils.glsl"
#include "ray_primary_common.glsl"
#include "ray_kusochki.glsl"
#include "rt_geometry.glsl"
#include "color_spaces.glsl"
#include "rt_decals.glsl"
#include "skybox.glsl"
#include "water_normal.glsl"
#include "dielectric_fresnel.glsl"

#include "noise.glsl" // for DEBUG_DISPLAY_SURFHASH

vec4 sampleTexture(uint tex_index, vec2 uv, vec4 uv_lods) {
#ifndef RAY_BOUNCE
	return textureGrad(textures[nonuniformEXT(tex_index)], uv, uv_lods.xy, uv_lods.zw);
#else
	return textureLod(textures[nonuniformEXT(tex_index)], uv, 2.);
#endif
}

#include "relief_mapping.glsl"
#include "triplanar.glsl"

struct OpticalInterface {
	vec3 geometry_normal;
	vec3 shading_normal;
	vec3 reflected;
	vec3 transmitted;
	float reflectance;
};

OpticalInterface interfaceDirections(vec3 direction, vec3 G, vec3 N, float eta) {
	const float F = dielectricFresnel(-dot(direction, N), eta);
	const vec3 transmitted = eta == 1.0 ? direction : (F == 1.0 ? vec3(0) : refract(direction, N, eta));
	return OpticalInterface(G, N, reflect(direction, N), transmitted, F);
}

OpticalInterface resolveInterface(vec3 direction, vec3 G, vec3 N, float ior) {
	const bool exiting = dot(direction, G) > 0.0;
	const float eta = ior <= 1.0 ? 1.0 : (exiting ? ior : 1.0 / ior);
	if (exiting) {
		G = -G;
		N = -N;
	}
	if (dot(G, N) > 0.0 && dot(direction, N) < -0.001) {
		const OpticalInterface surface = interfaceDirections(direction, G, N, eta);
		if (dot(surface.reflected, G) > 0.0 &&
			(surface.reflectance == 1.0 || dot(surface.transmitted, G) < 0.0))
			return surface;
	}
	// Re-evaluate the whole split on the real plane when a perturbed normal sends a ray across the wrong side.
	OpticalInterface surface = interfaceDirections(direction, G, G, eta);
	if (eta != 1.0 && dot(surface.transmitted, G) >= 0.0) {
		// At numerical grazing incidence there is no usable transmitted ray.
		surface.reflectance = 1.0;
		surface.transmitted = vec3(0);
	}
	return surface;
}

float primaryRayHit(rayQueryEXT rq, inout RayPayloadPrimary payload,
	float previous_distance, out OpticalInterface surface, bool apply_relief, bool apply_decals) {
	const float hitT = rayQueryGetIntersectionTEXT(rq, true);  //gl_HitTEXT;
	const float cone_width = ubo.ubo.ray_cone_width * (1.0 + previous_distance / max(hitT, 0.001));
	Geometry geom = readHitGeometry(rq, cone_width, rayQueryGetIntersectionBarycentricsEXT(rq, true));
	const vec3 rayDirection = rayQueryGetWorldRayDirectionEXT(rq); //gl_WorldRayDirectionEXT
	payload.hit_t = vec4(geom.pos, hitT);
	payload.prev_pos_t = vec4(geom.prev_pos, 0.);

	const Kusok kusok = getKusok(geom.kusok_index);
	const Material material = kusok.material;
	vec3 decal_position_object = geom.pos_object;
	TriplanarMapping projection;
	const bool triplanar = material.triplanar.x > 0.0;
	if (triplanar)
		projection = triplanarMapping(material, geom, rayDirection, apply_relief);

	if (kusok.material.tex_base_color == TEX_BASE_SKYBOX) {
		// Mark as non-geometry
		payload.hit_t.w = -payload.hit_t.w;
		payload.emissive.rgb = sampleSkybox(rayDirection);
		return 1.0;
	} else {
		if (apply_relief && !triplanar) {
			geom.uv = reliefMappingUV(rq, material, geom, decal_position_object);
		}

		payload.base_color_a = triplanar ? sampleTriplanar(material.tex_base_color, projection) :
			sampleTexture(material.tex_base_color, geom.uv, geom.uv_lods);
		payload.material_rmxx.r = (triplanar ? sampleTriplanar(material.tex_roughness, projection) :
			sampleTexture(material.tex_roughness, geom.uv, geom.uv_lods)).r * material.roughness;
		payload.material_rmxx.g = (triplanar ? sampleTriplanar(material.tex_metalness, projection) :
			sampleTexture(material.tex_metalness, geom.uv, geom.uv_lods)).r * material.metalness;

#if !defined(RAY_BOUNCE) || defined(LIGHTCACHE_SHADING_NORMAL)
		const uint tex_normal = material.tex_normalmap;
		vec3 T = geom.tangent.xyz;
		if (triplanar) {
			geom.normal_shading = triplanarNormal(material, geom, projection);
		} else if (tex_normal > 0 && dot(T,T) > .5) {
			T = normalize(T - dot(T, geom.normal_shading) * geom.normal_shading);
			const vec3 B = (geom.tangent.w < 0. ? -1. : 1.) * normalize(cross(geom.normal_shading, T));
			const mat3 TBN = mat3(T, B, geom.normal_shading);

// Get to KTX2 normal maps eventually
//#define KTX2
#ifdef KTX2
// We expect KTX2 normalmaps to have only 2 SNORM components.
// TODO: BC6H only can do signed or unsigned 16-bit floats. It can't normalize them on its own. So we either deal with
// sub-par 10bit precision for <1 values. Or do normalization manually in shader. Manual normalization implies prepa-
// ring normalmaps in a special way, i.e. scaling vector components to full f16 scale.
#define NORMALMAP_SNORM
#define NORMALMAP_2COMP
#endif

#ifdef NORMALMAP_SNORM // [-1..1]
			// TODO is this sampling correct for normal data?
			vec3 tnorm = sampleTexture(tex_normal, geom.uv, geom.uv_lods).xyz;
#else // Older UNORM [0..1]
			vec3 tnorm = sampleTexture(tex_normal, geom.uv, geom.uv_lods).xyz * 2. - 1.;
#endif

#ifndef NORMALMAP_2COMP
			// Older 8-bit PNG suffers from quantization.
			// Smoothen quantization by normalizing it
			tnorm = normalize(tnorm);
#endif

			tnorm.xy *= material.normal_scale;

			// Restore z based on scaled xy
			tnorm.z = sqrt(max(0., 1. - dot(tnorm.xy, tnorm.xy)));

			geom.normal_shading = normalize(TBN * tnorm);

#ifdef DEBUG_VALIDATE_EXTRA
			if (IS_INVALIDV(geom.normal_shading)) {
				debugPrintfEXT("ray_primary_hit.glsl:%d geom.tangent=(%f,%f,%f) T=(%f,%f,%f) nscale=%f tnorm=(%f,%f,%f) INVALID nshade=(%f,%f,%f)",
					__LINE__,
					PRIVEC3(geom.tangent.xyz),
					PRIVEC3(T),
					material.normal_scale,
					PRIVEC3(tnorm),
					PRIVEC3(geom.normal_shading)
				);
				// TODO ???
				geom.normal_shading = geom.normal_geometry;
			}
#endif
		}
#endif
	}

	if (material.wave_strength > 0.0)
		geom.normal_shading = waterNormal(geom.pos, geom.normal_geometry, geom.normal_shading,
			ubo.ubo.time, cone_width * hitT,
			vec2(material.wave_scale, material.wave_strength));

	payload.normals_gs.xy = normalEncode(geom.normal_geometry);
	payload.normals_gs.zw = normalEncode(geom.normal_shading);

#ifdef DEBUG_VALIDATE_EXTRA
	if (IS_INVALIDV(payload.normals_gs)) {
		debugPrintfEXT("ngeom=(%f,%f,%f) nshade=(%f,%f,%f) INVALID normals_gs=(%f,%f,%f,%f)",
			PRIVEC3(geom.normal_geometry),
			PRIVEC3(geom.normal_shading),
			PRIVEC4(payload.normals_gs));
	}
#endif

#if 1
	// Real correct emissive color
	//payload.emissive.rgb = kusok.emissive;
	//payload.emissive.rgb = kusok.emissive * SRGBtoLINEAR(payload.base_color_a.rgb);
	//payload.emissive.rgb = clamp((kusok.emissive * (1.0/3.0) / 20), 0, 1.0) * SRGBtoLINEAR(payload.base_color_a.rgb);
	//payload.emissive.rgb = (sqrt(sqrt(kusok.emissive)) * (1.0/3.0)) * SRGBtoLINEAR(payload.base_color_a.rgb);
	payload.emissive.rgb = (sqrt(kusok.emissive) / 8) * payload.base_color_a.rgb;
	//payload.emissive.rgb = kusok.emissive * payload.base_color_a.rgb;
#else
	// Fake texture color
	if (any(greaterThan(kusok.emissive, vec3(0.))))
		payload.emissive.rgb *= payload.base_color_a.rgb;
#endif

	const int model_index = rayQueryGetIntersectionInstanceIdEXT(rq, true);
	const ModelHeader model = getModelHeader(model_index);
	const vec4 color = model.color * kusok.material.base_color;

	payload.base_color_a *= color;
	payload.emissive.rgb *= color.rgb;

	// Keep the raw geometry normal in the payload for medium transitions and decals.
	if (material.refraction_ior > 0.0 || model.mode == MATERIAL_MODE_TRANSLUCENT) {
		surface = resolveInterface(rayDirection, geom.normal_geometry, geom.normal_shading, material.refraction_ior);
		if (material.refraction_ior > 0.0)
			payload.base_color_a.a = surface.reflectance;
	} else {
		payload.base_color_a.a = 1.0;
	}
	// Store material AO independently from roughness and metalness.
	float ao = 1.0;

	if (material.tex_ao > 0u) {
		const float texture_ao = (triplanar ? sampleTriplanar(material.tex_ao, projection) :
			sampleTexture(material.tex_ao, geom.uv, geom.uv_lods)).r;

		ao = mix(1.0, texture_ao, material.ao_strength);
	}

	payload.material_rmxx.b = ao;
	payload.material_rmxx.a = mix(1.0, ao, material.ao_direct_strength);

	const float decal_revealage = apply_decals
		? applyRtDecals(uint(geom.kusok_index), decal_position_object,
			payload.base_color_a, payload.material_rmxx, payload.emissive.rgb)
		: 1.0;

	if ((ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) != 0) {
		// White furnace mode: everything is diffuse and white
		payload.base_color_a.rgb = vec3(1.);
		payload.emissive.rgb = vec3(0.);
		payload.material_rmxx.rg = vec2(1., 0.);
		payload.material_rmxx.b = 1.0;
	}

	if (ubo.ubo.debug_display_only == DEBUG_DISPLAY_DISABLED) {
		// Nop
	} else if (ubo.ubo.debug_display_only == DEBUG_DISPLAY_SURFHASH) {
		const uint hash = xxhash32(geom.kusok_index);
		payload.emissive.rgb = vec3(0xff & (hash>>16), 0xff & (hash>>8), 0xff & hash) / 255.;
	} else if (ubo.ubo.debug_display_only == DEBUG_DISPLAY_TRIHASH) {
		const int primitive_index = rayQueryGetIntersectionPrimitiveIndexEXT(rq, true);
		const uint hash = xxhash32(geom.kusok_index + primitive_index * 2246822519U);
		payload.emissive.rgb = vec3(0xff & (hash>>16), 0xff & (hash>>8), 0xff & hash) / 255.;
	}
	return decal_revealage;
}

float primaryRayHit(rayQueryEXT rq, inout RayPayloadPrimary payload,
	float previous_distance, out OpticalInterface surface) {
	return primaryRayHit(rq, payload, previous_distance, surface, false,
		(ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_BLENDING_FOR_BOUNCES) == 0u);
}

float primaryRayHit(rayQueryEXT rq, inout RayPayloadPrimary payload, float previous_distance) {
	OpticalInterface surface;
	return primaryRayHit(rq, payload, previous_distance, surface);
}

float primaryRayHit(rayQueryEXT rq, inout RayPayloadPrimary payload) {
	return primaryRayHit(rq, payload, 0.0);
}

#endif // ifndef RAY_PRIMARY_HIT_GLSL_INCLUDED

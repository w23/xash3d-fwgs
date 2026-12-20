#version 460 core
#extension GL_GOOGLE_include_directive : require
#extension GL_EXT_nonuniform_qualifier : enable
#extension GL_EXT_shader_16bit_storage : require
#extension GL_EXT_ray_tracing: require

#define GLSL
#include "ray_interop.h"
#undef GLSL

layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) uniform samplerCube skybox;

layout(set = 0, binding = 30, std430) readonly buffer ModelHeaders { ModelHeader a[]; } model_headers;
layout(set = 0, binding = 31, std430) readonly buffer Kusochki { Kusok a[]; } kusochki;
layout(set = 0, binding = 32, std430) readonly buffer Indices { uint16_t a[]; } indices;
layout(set = 0, binding = 33, std430) readonly buffer Vertices { Vertex a[]; } vertices;

#include "ray_primary_common.glsl"

layout(location = PAYLOAD_LOCATION_PRIMARY) rayPayloadInEXT RayPayloadPrimary payload;
hitAttributeEXT vec2 bary;

#include "utils.glsl"
#include "ray_kusochki.glsl"
#include "color_spaces.glsl"

#include "rt_geometry.glsl"
#include "rt_decals.glsl"
#include "skybox.glsl"

vec4 sampleTexture(uint tex_index, vec2 uv, vec4 uv_lods) {
	return textureGrad(textures[nonuniformEXT(tex_index)], uv, uv_lods.xy, uv_lods.zw);
}

#include "relief_mapping.glsl"
#include "triplanar.glsl"

void main() {
	Geometry geom = readHitGeometry(bary, ubo.ubo.ray_cone_width);

	payload.hit_t = vec4(geom.pos, gl_HitTEXT);
	payload.prev_pos_t = vec4(geom.prev_pos, 0.);

	const Kusok kusok = getKusok(geom.kusok_index);
	vec3 decal_position_object = geom.pos_object;
	const bool triplanar = kusok.material.triplanar.x > 0.0;
	TriplanarMapping projection;
	if (triplanar)
		projection = triplanarMapping(kusok.material, geom, gl_WorldRayDirectionEXT, true);

	if (kusok.material.tex_base_color != TEX_BASE_SKYBOX && !triplanar) {
		geom.uv = reliefMappingUV(kusok.material, geom, decal_position_object);
	}

	float ao = 1.0;

	if (kusok.material.tex_ao > 0u) {
		const float texture_ao = (triplanar ? sampleTriplanar(kusok.material.tex_ao, projection) :
			sampleTexture(kusok.material.tex_ao, geom.uv, geom.uv_lods)).r;

		ao = mix(1.0, texture_ao, kusok.material.ao_strength);
	}

	payload.material_rmxx.b = ao;
	payload.material_rmxx.a = mix(1.0, ao, kusok.material.ao_direct_strength);

	if (kusok.material.tex_base_color == TEX_BASE_SKYBOX) {
		payload.emissive.rgb = sampleSkybox(gl_WorldRayDirectionEXT);
		return;
	} else {
		const vec4 color = getModelHeader(gl_InstanceID).color * kusok.material.base_color;
		payload.base_color_a = (triplanar ? sampleTriplanar(kusok.material.tex_base_color, projection) :
			sampleTexture(kusok.material.tex_base_color, geom.uv, geom.uv_lods)) * color;
		payload.material_rmxx.r = (triplanar ? sampleTriplanar(kusok.material.tex_roughness, projection) :
			sampleTexture(kusok.material.tex_roughness, geom.uv, geom.uv_lods)).r * kusok.material.roughness;
		payload.material_rmxx.g = (triplanar ? sampleTriplanar(kusok.material.tex_metalness, projection) :
			sampleTexture(kusok.material.tex_metalness, geom.uv, geom.uv_lods)).r * kusok.material.metalness;

		const uint tex_normal = kusok.material.tex_normalmap;
		vec3 T = geom.tangent.xyz;
		if (triplanar) {
			geom.normal_shading = triplanarNormal(kusok.material, geom, projection);
		} else if (tex_normal > 0 && dot(T,T) > .5) {
			T = normalize(T - dot(T, geom.normal_shading) * geom.normal_shading);
			const vec3 B = (geom.tangent.w < 0. ? -1. : 1.) * normalize(cross(geom.normal_shading, T));
			const mat3 TBN = mat3(T, B, geom.normal_shading);
			const vec3 tnorm = sampleTexture(tex_normal, geom.uv, geom.uv_lods).xyz * 2. - 1.; // TODO is this sampling correct for normal data?
			geom.normal_shading = normalize(TBN * tnorm);
		}
	}

	payload.normals_gs.xy = normalEncode(geom.normal_geometry);
	payload.normals_gs.zw = normalEncode(geom.normal_shading);

#if 1
	// Real correct emissive color
	//payload.emissive.rgb = kusok.emissive;
	payload.emissive.rgb = clamp(kusok.emissive / (1.0/3.0) / 25, 0, 1.5) * payload.base_color_a.rgb;
#else
	// Fake texture color
	if (any(greaterThan(kusok.emissive, vec3(0.))))
		payload.emissive.rgb = payload.base_color_a.rgb;
#endif
	applyRtDecals(uint(geom.kusok_index), decal_position_object,
		payload.base_color_a, payload.material_rmxx, payload.emissive.rgb);
}

#ifndef RT_DECALS_GLSL_INCLUDED
#define RT_DECALS_GLSL_INCLUDED

#include "alpha_blending.glsl"

layout(set = 0, binding = 34, std430) readonly buffer RtDecals { RtDecal a[]; } rt_decals;
layout(set = 0, binding = 35, std430) readonly buffer RtDecalHeads { uint a[]; } rt_decal_heads;

float applyRtDecals(uint kusok_index, vec3 position_object,
	inout vec4 base_color_a, inout vec4 material_rmxx, inout vec3 emissive)
{
	float revealage = 1.0;
	uint decal_id = rt_decal_heads.a[kusok_index];
	for (uint iteration = 0u; decal_id < MAX_RT_DECALS && iteration < MAX_RT_DECALS; ++iteration) {
		const RtDecal decal = rt_decals.a[decal_id];
		decal_id = decal.next_decal_id;

		const vec2 uv = vec2(
			dot(position_object, decal.projection_u.xyz) + decal.projection_u.w,
			dot(position_object, decal.projection_v.xyz) + decal.projection_v.w);
		if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0))))
			continue;

		const vec4 texture_color = textureLod(textures[nonuniformEXT(decal.tex_base_color)], uv, 0.0);
		const float alpha = decal.base_color.a * texture_color.a;
		const vec3 color = decal.base_color.rgb * texture_color.rgb;
		const vec2 roughness_metalness = vec2(
			textureLod(textures[nonuniformEXT(decal.tex_roughness)], uv, 0.0).r * decal.roughness,
			textureLod(textures[nonuniformEXT(decal.tex_metalness)], uv, 0.0).r * decal.metalness);
		float ao = 1.0;
		if (decal.tex_ao > 0u)
			ao = mix(1.0, textureLod(textures[nonuniformEXT(decal.tex_ao)], uv, 0.0).r, decal.ao_strength);

		base_color_a.rgb = mix(base_color_a.rgb, color, alpha);
		base_color_a.a = coveredAlpha(base_color_a.a, alpha);
		material_rmxx.rg = mix(material_rmxx.rg, roughness_metalness, alpha);
		material_rmxx.b = mix(material_rmxx.b, ao, alpha);
		material_rmxx.a = mix(material_rmxx.a, mix(1.0, ao, decal.ao_direct_strength), alpha);
		emissive *= 1.0 - alpha;
		revealage *= 1.0 - alpha;
	}
	return revealage;
}

#endif

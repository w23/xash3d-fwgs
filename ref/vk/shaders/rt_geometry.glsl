#ifndef RT_GEOMETRY_GLSL_INCLUDED
#define RT_GEOMETRY_GLSL_INCLUDED

#include "debug.glsl"
#include "utils.glsl"
#include "color_spaces.glsl"

// Taken from Journal of Computer Graphics Techniques, Vol. 10, No. 1, 2021.
// Improved Shader and Texture Level of Detail Using Ray Cones,
// by T. Akenine-Moller, C. Crassin, J. Boksansky, L. Belcour, A. Panteleev, and O. Wright
// https://jcgt.org/published/0010/01/01/
// P is the intersection point
// f is the triangle normal
// d is the ray cone direction
vec4 computeAnisotropicEllipseAxes(in vec3 P, in vec3 f,
	in vec3 d, in float rayConeRadiusAtIntersection,
	in vec3 positions[3], in vec2 txcoords[3],
	in vec2 interpolatedTexCoordsAtIntersection)
{
	vec4 texGradient;
	// Compute ellipse axes.
	vec3 a1 = d - dot(f, d) * f;
	vec3 p1 = a1 - dot(d, a1) * d;
	a1 *= rayConeRadiusAtIntersection / max(0.0001, length(p1));
	vec3 a2 = cross(f, a1);
	vec3 p2 = a2 - dot(d, a2) * d;
	a2 *= rayConeRadiusAtIntersection / max(0.0001, length(p2));
	// Compute texture coordinate gradients.
	vec3 eP, delta = P - positions[0];
	vec3 e1 = positions[1] - positions[0];
	vec3 e2 = positions[2] - positions[0];
	float oneOverAreaTriangle = 1.0 / dot(f, cross(e1, e2));
	eP = delta + a1;
	float u1 = dot(f, cross(eP, e2)) * oneOverAreaTriangle;
	float v1 = dot(f, cross(e1, eP)) * oneOverAreaTriangle;
	texGradient.xy = (1.0-u1-v1) * txcoords[0] + u1 * txcoords[1] +
	v1 * txcoords[2] - interpolatedTexCoordsAtIntersection;
	eP = delta + a2;
	float u2 = dot(f, cross(eP, e2)) * oneOverAreaTriangle;
	float v2 = dot(f, cross(e1, eP)) * oneOverAreaTriangle;
	texGradient.zw = (1.0-u2-v2) * txcoords[0] + u2 * txcoords[1] +
	v2 * txcoords[2] - interpolatedTexCoordsAtIntersection;
	return texGradient;
}

struct Geometry {
	vec3 pos;
	vec3 pos_object;
	vec3 prev_pos;

	vec2 uv;
	vec4 uv_lods;

	vec3 normal_geometry;
	vec3 normal_shading;
	vec4 tangent;
	// Derived at the hit, never stored in the vertex/G-buffer layout.
	mat3 object_to_world;
	vec3 footprint_u_object;
	vec3 footprint_v_object;

	int kusok_index;
};

#ifdef RAY_QUERY
Geometry readHitGeometry(rayQueryEXT rq, float ray_cone_width, vec2 bary) {
	const int model_index = rayQueryGetIntersectionInstanceIdEXT(rq, true);
	const int instance_kusochki_offset = rayQueryGetIntersectionInstanceCustomIndexEXT(rq, true);
	const int geometry_index = rayQueryGetIntersectionGeometryIndexEXT(rq, true);
	const int primitive_index = rayQueryGetIntersectionPrimitiveIndexEXT(rq, true);
	const mat4x3 objectToWorld = rayQueryGetIntersectionObjectToWorldEXT(rq, true);
	const vec3 ray_direction = rayQueryGetWorldRayDirectionEXT(rq);
	const float hit_t = rayQueryGetIntersectionTEXT(rq, true);
#else
Geometry readHitGeometry(vec2 bary, float ray_cone_width) {
	const int model_index = gl_InstanceID;
	const int instance_kusochki_offset = gl_InstanceCustomIndexEXT;
	const int geometry_index = gl_GeometryIndexEXT;
	const int primitive_index = gl_PrimitiveID;
	const mat4x3 objectToWorld = gl_ObjectToWorldEXT;
	const vec3 ray_direction = gl_WorldRayDirectionEXT;
	const float hit_t = gl_HitTEXT;
#endif

	Geometry geom;

	geom.kusok_index = instance_kusochki_offset + geometry_index;
	const Kusok kusok = getKusok(geom.kusok_index);

	const uint first_index_offset = kusok.index_offset + primitive_index * 3;
	const uint vi1 = uint(getIndex(first_index_offset+0)) + kusok.vertex_offset;
	const uint vi2 = uint(getIndex(first_index_offset+1)) + kusok.vertex_offset;
	const uint vi3 = uint(getIndex(first_index_offset+2)) + kusok.vertex_offset;

	const vec3 pos_object[3] = {
		GET_VERTEX(vi1).pos,
		GET_VERTEX(vi2).pos,
		GET_VERTEX(vi3).pos,
	};
	const vec3 pos[3] = {
		objectToWorld * vec4(pos_object[0], 1.f),
		objectToWorld * vec4(pos_object[1], 1.f),
		objectToWorld * vec4(pos_object[2], 1.f),
	};

	const ModelHeader model = getModelHeader(model_index);
	const vec3 prev_pos[3] = {
		(model.prev_transform * vec4(GET_VERTEX(vi1).prev_pos, 1.f)).xyz,
		(model.prev_transform * vec4(GET_VERTEX(vi2).prev_pos, 1.f)).xyz,
		(model.prev_transform * vec4(GET_VERTEX(vi3).prev_pos, 1.f)).xyz,
	};

	const vec2 uvs[3] = {
		GET_VERTEX(vi1).gl_tc,
		GET_VERTEX(vi2).gl_tc,
		GET_VERTEX(vi3).gl_tc,
	};

	geom.pos = baryMix(pos[0], pos[1], pos[2], bary);
	geom.pos_object = baryMix(pos_object[0], pos_object[1], pos_object[2], bary);
	geom.prev_pos = baryMix(prev_pos[0], prev_pos[1], prev_pos[2], bary);
	geom.uv = baryMix(uvs[0], uvs[1], uvs[2], bary);
	//TODO or not TODO? const vec2 texture_uv = texture_uv_stationary + push_constants.time * kusok.uv_speed;

	// NOTE: need to flip if back-facing
	geom.normal_geometry = normalize(cross(pos[2]-pos[0], pos[1]-pos[0]));

	// NOTE: only support rotations, for arbitrary transform would need to do transpose(inverse(mat3(gl_ObjectToWorldEXT)))
	const mat3 normalTransform = mat3(objectToWorld); // mat3(gl_ObjectToWorldEXT);
	geom.object_to_world = normalTransform;
	geom.normal_shading = normalize(normalTransform * baryMix(
		GET_VERTEX(vi1).normal,
		GET_VERTEX(vi2).normal,
		GET_VERTEX(vi3).normal,
		bary));

#ifdef DEBUG_VALIDATE_EXTRA
	if (IS_INVALIDV(geom.normal_shading)) {
		debugPrintfEXT("rt_geometry.glsl:%d model=%d geom=%d prim=%d v1n=(%f,%f,%f) v2n=(%f,%f,%f) v3n=(%f,%f,%f) nt=(%f,%f,%f;%f,%f,%f;%f,%f,%f) INVALID nshade=(%f,%f,%f)",
			__LINE__,
			model_index, geometry_index, primitive_index,
			PRIVEC3(GET_VERTEX(vi1).normal),
			PRIVEC3(GET_VERTEX(vi2).normal),
			PRIVEC3(GET_VERTEX(vi3).normal),
			PRIVEC3(normalTransform[0]),
			PRIVEC3(normalTransform[1]),
			PRIVEC3(normalTransform[2])
		);
		// TODO ???
		geom.normal_shading = geom.normal_geometry;
	}
#endif

	// Handedness is constant over a triangle; do not normalize it with xyz.
	geom.tangent = vec4(normalize(normalTransform * baryMix(
		GET_VERTEX(vi1).tangent.xyz,
		GET_VERTEX(vi2).tangent.xyz,
		GET_VERTEX(vi3).tangent.xyz,
		bary)), GET_VERTEX(vi1).tangent.w);

	if (IS_INVALIDV(geom.normal_geometry)) {
		// This shouldn't happen -- such triangles are pre-filtere-out in vk_brush.c
#ifdef DEBUG_VALIDATE_EXTRA
		const vec3 e0 = pos[2] - pos[0];
		const vec3 e1 = pos[1] - pos[0];
		debugPrintfEXT("readHitGeometry(model=%d geom=%d prim=%d) pos[0]=(%f,%f,%f) e0=(%f,%f,%f), e1=(%f,%f,%f) INVALID normal_geometry=(%f,%f,%f)",
			model_index, geometry_index, primitive_index,
			PRIVEC3(pos[0]), PRIVEC3(e0), PRIVEC3(e1), PRIVEC3(geom.normal_geometry));
#endif
		// TODO is this correct?
		geom.normal_geometry = geom.normal_shading;
	}

	geom.uv_lods = computeAnisotropicEllipseAxes(geom.pos, geom.normal_geometry, ray_direction, ray_cone_width * hit_t, pos, uvs, geom.uv);
	geom.footprint_u_object = vec3(0);
	geom.footprint_v_object = vec3(0);
	if (kusok.material.triplanar.x > 0.0) {
		// A stable cone footprint also at normal incidence, where the projected ray is zero.
		vec3 footprint_axis = ray_direction - geom.normal_geometry * dot(ray_direction, geom.normal_geometry);
		if (dot(footprint_axis, footprint_axis) < 1e-8)
			footprint_axis = cross(geom.normal_geometry,
				abs(geom.normal_geometry.z) < 0.9 ? vec3(0, 0, 1) : vec3(0, 1, 0));
		footprint_axis = normalize(footprint_axis);
		const float radius = ray_cone_width * hit_t;
		geom.footprint_u_object = transpose(normalTransform) * footprint_axis * radius /
			max(abs(dot(ray_direction, geom.normal_geometry)), 0.0001);
		geom.footprint_v_object = transpose(normalTransform) * cross(geom.normal_geometry, footprint_axis) * radius;
	}

	return geom;
}

#ifdef RAY_QUERY
struct MiniGeometry {
	vec2 uv;
	uint kusok_index;
	vec4 vertex_color_srgb;
};

MiniGeometry readCandidateMiniGeometry(rayQueryEXT rq) {
		const uint instance_kusochki_offset = rayQueryGetIntersectionInstanceCustomIndexEXT(rq, false);
		const uint geometry_index = rayQueryGetIntersectionGeometryIndexEXT(rq, false);
		const uint kusok_index = instance_kusochki_offset + geometry_index;
		const Kusok kusok = getKusok(kusok_index);

		const uint primitive_index = rayQueryGetIntersectionPrimitiveIndexEXT(rq, false);
		const uint first_index_offset = kusok.index_offset + primitive_index * 3;
		const uint vi1 = uint(getIndex(first_index_offset+0)) + kusok.vertex_offset;
		const uint vi2 = uint(getIndex(first_index_offset+1)) + kusok.vertex_offset;
		const uint vi3 = uint(getIndex(first_index_offset+2)) + kusok.vertex_offset;
		const vec2 uvs[3] = {
			GET_VERTEX(vi1).gl_tc,
			GET_VERTEX(vi2).gl_tc,
			GET_VERTEX(vi3).gl_tc,
		};
		const vec2 bary = rayQueryGetIntersectionBarycentricsEXT(rq, false);
		const vec2 uv = baryMix(uvs[0], uvs[1], uvs[2], bary);

		/*
		const vec4 colors[3] = {
			SRGBtoLINEAR(unpackUnorm4x8(GET_VERTEX(vi1).color)),
			SRGBtoLINEAR(unpackUnorm4x8(GET_VERTEX(vi2).color)),
			SRGBtoLINEAR(unpackUnorm4x8(GET_VERTEX(vi3).color)),
		};
		*/
		const vec4 colors_srgb[3] = {
			unpackUnorm4x8(GET_VERTEX(vi1).color),
			unpackUnorm4x8(GET_VERTEX(vi2).color),
			unpackUnorm4x8(GET_VERTEX(vi3).color),
		};

		MiniGeometry ret;
		ret.uv = uv;
		ret.kusok_index = kusok_index;
		ret.vertex_color_srgb = baryMix(colors_srgb[0], colors_srgb[1], colors_srgb[2], bary);
		return ret;
}
#endif // #ifdef RAY_QUERY

#ifdef RAY_QUERY
struct AlphaCandidateGeometry {
	vec2 uv;
	uint kusok_index;
};

AlphaCandidateGeometry readCandidateAlphaGeometry(rayQueryEXT rq) {
	const uint instance_kusochki_offset = rayQueryGetIntersectionInstanceCustomIndexEXT(rq, false);
	const uint geometry_index = rayQueryGetIntersectionGeometryIndexEXT(rq, false);
	const uint kusok_index = instance_kusochki_offset + geometry_index;
	const Kusok kusok = getKusok(kusok_index);

	const uint primitive_index = rayQueryGetIntersectionPrimitiveIndexEXT(rq, false);
	const uint first_index_offset = kusok.index_offset + primitive_index * 3;
	const uint vi1 = uint(getIndex(first_index_offset+0)) + kusok.vertex_offset;
	const uint vi2 = uint(getIndex(first_index_offset+1)) + kusok.vertex_offset;
	const uint vi3 = uint(getIndex(first_index_offset+2)) + kusok.vertex_offset;
	const vec2 bary = rayQueryGetIntersectionBarycentricsEXT(rq, false);

	AlphaCandidateGeometry ret;
	ret.uv = baryMix(
		GET_VERTEX(vi1).gl_tc,
		GET_VERTEX(vi2).gl_tc,
		GET_VERTEX(vi3).gl_tc,
		bary);
	ret.kusok_index = kusok_index;
	return ret;
}
#endif

#endif // RT_GEOMETRY_GLSL_INCLUDED

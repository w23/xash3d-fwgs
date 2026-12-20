// Common definitions for both shaders and native code
#ifndef RAY_INTEROP_H_INCLUDED
#define RAY_INTEROP_H_INCLUDED

#define LIST_SPECIALIZATION_CONSTANTS(X) \
	X(0, uint, MAX_POINT_LIGHTS, 256) \
	X(1, uint, MAX_EMISSIVE_KUSOCHKI, 256) \
	X(2, uint, MAX_VISIBLE_POINT_LIGHTS, 63) \
	X(3, uint, MAX_VISIBLE_SURFACE_LIGHTS, 255) \
	X(4, float, LIGHT_GRID_CELL_SIZE, 128.) \
	X(5, uint, MAX_LIGHT_CLUSTERS, 262144) \
	X(6, uint, MAX_TEXTURES, 4096) \
	X(7, uint, SBT_RECORD_SIZE, 32) \

#ifndef GLSL
#include "xash3d_types.h"
#include "vk_const.h"
#define MAX_EMISSIVE_KUSOCHKI 256
#define uint uint32_t
#define vec2 vec2_t
#define vec2 vec2_t
#define vec3 vec3_t
#define vec4 vec4_t
#define mat4 matrix4x4
typedef int ivec3[3];
typedef int ivec2[2];
#define TOKENPASTE(x, y) x ## y
#define TOKENPASTE2(x, y) TOKENPASTE(x, y)
#define PAD(x) float TOKENPASTE2(pad_, __LINE__)[x];
#define STRUCT struct

enum {
#define DECLARE_SPECIALIZATION_CONSTANT(index, type, name, default_value) \
	SPEC_##name##_INDEX = index,
LIST_SPECIALIZATION_CONSTANTS(DECLARE_SPECIALIZATION_CONSTANT)
#undef DECLARE_SPECIALIZATION_CONSTANT
};

#else // if GLSL else
#extension GL_EXT_shader_8bit_storage : require

#define PAD(x)
#define STRUCT

#define DECLARE_SPECIALIZATION_CONSTANT(index, type, name, default_value) \
	layout (constant_id = index) const type name = default_value;
LIST_SPECIALIZATION_CONSTANTS(DECLARE_SPECIALIZATION_CONSTANT)
#undef DECLARE_SPECIALIZATION_CONSTANT

#endif // not GLSL

struct Vertex {
	vec3 pos;
	vec3 prev_pos;
	vec3 normal;
	vec4 tangent; // xyz: tangent, w: bitangent handedness
	vec2 gl_tc;
	vec2 lm_tc;
	uint color;
};

#define GEOMETRY_BIT_OPAQUE 0x01
#define GEOMETRY_BIT_ALPHA_TEST 0x02
#define GEOMETRY_BIT_BLEND 0x04
#define GEOMETRY_BIT_REFRACTIVE 0x08
#define GEOMETRY_BIT_CASTS_SHADOW 0x10

#define SHADER_OFFSET_MISS_REGULAR 0
#define SHADER_OFFSET_MISS_SHADOW 1
#define SHADER_OFFSET_MISS_EMPTY 2

#define SHADER_OFFSET_HIT_REGULAR 0
#define SHADER_OFFSET_HIT_ALPHA_TEST 1
#define SHADER_OFFSET_HIT_ADDITIVE 2

#define SHADER_OFFSET_HIT_REGULAR_BASE 0
#define SHADER_OFFSET_HIT_SHADOW_BASE 3

#define MATERIAL_MODE_OPAQUE 0
#define MATERIAL_MODE_OPAQUE_ALPHA_TEST 1
#define MATERIAL_MODE_TRANSLUCENT 2
#define MATERIAL_MODE_BLEND_ADD 3
#define MATERIAL_MODE_BLEND_MIX 4
#define MATERIAL_MODE_BLEND_GLOW 5
#define MATERIAL_MODE_DECAL 6
#define MATERIAL_MODE_COUNT 7

// Engine geometry property independent of optical parameters.
#define SURFACE_FLAG_LIQUID 1u
#define WATER_REFRACTION_IOR 1.333

// Last slot is reserved for the runtime test volume.
#define MAX_FOG_VOLUMES 17

struct FogVolume {
	vec4 mins_density; // world AABB minimum, extinction per world unit
	vec4 maxs_g; // world AABB maximum, phase asymmetry
	vec4 albedo; // linear RGB single-scattering albedo, edge fade width in world units
};

#define TEX_BASE_SKYBOX 0x0f000000u

struct Material {
	uint tex_base_color;

	// TODO can be combined into a single texture
	uint tex_roughness;
	uint tex_metalness;
	uint tex_normalmap;

	// TODO:
	// uint tex_emissive;
	// uint tex_detail;

	float roughness;
	float metalness;
	float normal_scale;
	float refraction_ior;

	float wave_scale;
	float wave_strength;
	uint surface_flags;
	uint tex_ao;

	float ao_strength;
	uint tex_height;
	float height_scale;
	float height_center;
	float ao_direct_strength;
	PAD(3)

	// x: enabled, y: units per tile, z: blend exponent, w: reserved.
	vec4 triplanar;

	vec4 base_color;
	vec4 liquid_fog; // Texture fog RGB and exponential density; zero for non-liquids.
};

struct ModelHeader {
	mat4 prev_transform;
	vec4 color;
	uint mode;
	uint lightmap_uv_valid;
	vec2 lightmap_uv;
};

struct Kusok {
	// Geometry data, static
	uint index_offset;
	uint vertex_offset;

	// material below consists of scalar fields only, so it's not aligned to vec4.
	// Alignt it here to vec4 explicitly, so that later vector fields are properly aligned (for simplicity).
	uint _padding0[2];

	// Per-kusok because individual surfaces can be patched
	// TODO? still move to material, or its own table? As this can be dynamic
	vec3 emissive;
	PAD(1)

	// TODO reference into material table
	STRUCT Material material;
};

#define RT_DECAL_INVALID_ID 0xffffffffu
#define MAX_RT_DECALS 4096u

struct RtDecal {
	uint next_decal_id;
	uint tex_base_color;
	float roughness;
	float metalness;
	vec4 base_color;
	vec4 projection_u;
	vec4 projection_v;
	uint tex_roughness;
	uint tex_metalness;
	uint tex_ao;
	float ao_strength;
	float ao_direct_strength;
	PAD(3)
};

struct PointLight {
	vec4 origin_r2; // vec4(center.xyz, radius²)
	vec4 color_stopdot;
	vec4 dir_stopdot2;

	// TODO move to either dedicated array, or section of array (by-index type delimiter)
	uint environment; // Is directional-only environment light
	uint full_direct; // Flashlights bypass the local-light reservoir.
	PAD(2)
};

struct PolygonLight {
	vec4 plane;

	vec3 center;
	float area;

	vec3 emissive;
	uint vertices_count_offset;
};

struct LightsMetadata {
	uint num_polygons;
	uint num_point_lights;
	uint single_environment_light;
	PAD(1)
	ivec3 grid_min_cell;
	PAD(1)
	ivec3 grid_size;
	PAD(1)
	STRUCT PointLight point_lights[MAX_POINT_LIGHTS];
	STRUCT PolygonLight polygons[MAX_EMISSIVE_KUSOCHKI];
	vec4 polygon_vertices[MAX_EMISSIVE_KUSOCHKI * 7]; // vec3 but aligned
};

struct LightCluster {
	uint8_t num_point_lights;
	uint8_t num_polygons;
	uint8_t num_near_point_lights;
	uint8_t num_near_polygons;
	uint8_t point_lights[MAX_VISIBLE_POINT_LIGHTS];
	uint8_t polygons[MAX_VISIBLE_SURFACE_LIGHTS];
};

#define PUSH_FLAG_LIGHTMAP_ONLY 0x01

#define DEBUG_DISPLAY_DISABLED 0
#define DEBUG_DISPLAY_BASECOLOR 1
#define DEBUG_DISPLAY_BASEALPHA 2
#define DEBUG_DISPLAY_EMISSIVE 3
#define DEBUG_DISPLAY_NSHADE 4
#define DEBUG_DISPLAY_NGEOM 5
#define DEBUG_DISPLAY_LIGHTING 6
#define DEBUG_DISPLAY_SURFHASH 7
#define DEBUG_DISPLAY_DIRECT 8
#define DEBUG_DISPLAY_DIRECT_DIFF 9
#define DEBUG_DISPLAY_DIRECT_SPEC 10
#define DEBUG_DISPLAY_INDIRECT 11
#define DEBUG_DISPLAY_INDIRECT_DIFF 12
#define DEBUG_DISPLAY_INDIRECT_SPEC 13
#define DEBUG_DISPLAY_TRIHASH 14
#define DEBUG_DISPLAY_MATERIAL 15
#define DEBUG_DISPLAY_DIFFUSE 16
#define DEBUG_DISPLAY_SPECULAR 17
#define DEBUG_DISPLAY_SHADOW_DIFF 18
#define DEBUG_DISPLAY_SHADOW_SPEC 19
#define DEBUG_DISPLAY_SHADOW_SIGMA_DIFF 20
#define DEBUG_DISPLAY_SHADOW_SIGMA_SPEC 21
#define DEBUG_DISPLAY_BLOOM_SOURCE 22
#define DEBUG_DISPLAY_BLOOM 23
#define DEBUG_DISPLAY_VOLUMETRIC 24
// add more when needed

#define DEBUG_FLAG_WHITE_FURNACE (1<<0)

#define RENDERER_FLAG_ONLY_DIFFUSE_GI (1<<0)
#define RENDERER_FLAG_SEPARATED_REFLECTION (1<<1)
#define RENDERER_FLAG_DENOISE_GI_BY_SH (1<<2)
#define RENDERER_FLAG_DISABLE_GI (1<<3)
#define RENDERER_FLAG_SPATIAL_RECONSTRUCTION (1<<4)

#define RENDERER_FLAG_DISABLE_REFLECTION (1<<5)
#define RENDERER_FLAG_DISABLE_LIGHTCACHE_UPDATE (1<<6)
#define RENDERER_FLAG_GI_POISSON (1<<7)
#define RENDERER_FLAG_GI_SH_BLUR (1<<8)
#define RENDERER_FLAG_FIREFLY_REJECTION (1<<9)
#define RENDERER_FLAG_REFLECTION_RECONSTRUCTION (1<<10)

#define RENDERER_FLAG_GI_SH_TEMPORAL (1<<11)
#define RENDERER_FLAG_DISABLE_REPROJECTION (1<<12)
#define RENDERER_FLAG_PROJECTED_SAMPLING (1<<13)
#define RENDERER_FLAG_RESTIR (1<<14)
#define RENDERER_FLAG_DISABLE_BLENDING_FOR_BOUNCES (1<<15)
#define RENDERER_FLAG_AREA_LOD (1<<16)

struct UniformBuffer {
	mat4 inv_proj, inv_view;
	mat4 prev_inv_proj, prev_inv_view;
	mat4 view, proj, prev_view, prev_proj;
	ivec2 res;
	float ray_cone_width;
	uint random_seed;
	uint frame_counter;
	float skybox_exposure;

	uint debug_display_only;
	uint debug_flags;

	uint renderer_flags;
	uint blue_noise_2d_texture;
	uint bounce_count;
	uint lightcache_init_frame;

	float auto_exposure_min;
	float auto_exposure_max;
	uint bloom_enabled;
	float time;
	vec4 fog_color;
	vec4 fog_params;
	vec4 sky_fog_params;
	uint fog_enabled;
	uint fog_liquid; // Camera fog comes from a liquid rather than global/custom fog.
	float fog_sky_half_size;
	uint _fog_padding; // Explicit in GLSL too: following scalars must start at byte 640.

	uint water_volumetric;
	uint fog_volume_count;
	uint volumetric_divisor;
	uint volumetric_steps;
	uint volumetric_light_samples;
	float volumetric_history;
	float volumetric_distance;
	float water_volume_cone;
	STRUCT FogVolume fog_volumes[MAX_FOG_VOLUMES];
	vec4 restir; // Geometric threshold, target roughness floor, confidence ratio, near sampler (1=projected).
	float restir_restart_probability;
	uint restir_spatial;
	float restir_diffuse_radius;
	float restir_specular_radius_scale;
	uint restir_temporal;
	uint restir_candidates;
	float restir_temporal_reset_threshold;
	uint spatial_fast;
	float spatial_fast_radius;
	float spatial_fast_firefly_sigma;
	uint spatial_fast_bilateral;
	uint spatial_sampling_flags; // bit 0: donor permutation, bit 1: temporal Poisson rotation.
	vec4 area_lod; // x: area/distance squared threshold; y: shadow brightness cutoff; z: disk shadows; w: reserved.

};

#undef PAD
#undef STRUCT

#ifndef GLSL
#undef uint
#undef vec2
#undef vec3
#undef vec4
#undef TOKENPASTE
#undef TOKENPASTE2
#endif

#endif // RAY_INTEROP_H_INCLUDED

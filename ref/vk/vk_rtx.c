#include "vk_rtx.h"

#include "shaders/ray_interop.h" // DEBUG_DISPLAY_...

#include "vulkan/VResource.h"
#include "vk_ray_accel.h"
#include "vulkan/VBuffer.h"
#include "vk_common.h"
#include "vk_core.h"
#include "vk_cvar.h"
#include "vk_fog.h"
#include "vk_light.h"
#include "vk_brush.h"
#include "vk_math.h"
#include "vulkan/VMeatpipe.h"
#include "vk_ray_internal.h"
#include "r_textures.h"
#include "vulkan/VCombuf.h"
#include "vk_logs.h"
#include "rt_kusochki.h"
#include "rt_decals.h"
#include "vk_mapents.h"

#include "std/profiler.h"

#include "xash3d_mathlib.h"
#include "pmove.h"

#include <string.h>
#include <math.h>
#include <stdio.h>

#define LOG_MODULE rt

#define MAX_FRAMES_IN_FLIGHT 2

#define MIN_FRAME_WIDTH 1280
#define MIN_FRAME_HEIGHT 800

static struct {
	struct {
		// Holds UniformBuffer data
		vk_buffer_t buffer;
		uint32_t unit_size;

		vk_resource_buffer_t *resource;
		Producer producer;

		struct UniformBuffer current;
	} uniform;

	// TODO with proper intra-cmdbuf sync we don't really need 2x images
	unsigned frame_number;

	struct vk_meatpipe_s *meatpipe;
	rt_resource_t *meatpipe_out;
	qboolean projected_sampling, requested_projected_sampling;
	qboolean restir, requested_restir;
	qboolean area_lod, requested_area_lod;

	matrix4x4 prev_proj, prev_view;
	matrix4x4 prev_inv_proj, prev_inv_view;

	qboolean reload_pipeline;
	qboolean discontinuity;
	qboolean lightcache_needs_init;
	uint32_t lightcache_init_frame;

	int max_frame_width, max_frame_height;
	qboolean fog_test_active;
	vec3_t fog_test_origin;

	struct {
		cvar_t *rt_debug_display_only;
		uint32_t rt_debug_display_only_value;

		cvar_t *rt_debug_flags;
		uint32_t rt_debug_flags_value;

		cvar_t *rt_debug_fixed_random_seed;
	} debug;
} g_rtx = {0};

void VK_RayClearTestFogVolume( void ) {
	g_rtx.fog_test_active = false;
	if (rt_fog_volume_test) gEngine.Cvar_Set("rt_fog_volume_test", "0");
}

void VK_RayNewMapBegin( void ) {
	// TODO it seems like these are unnecessary leftovers. Moreover, they are actively harmful,
	// as they recreate things that are in fact pretty much static. Untangle this.
	g_rtx.lightcache_needs_init = true;
	VK_RayClearTestFogVolume();
	RT_VkAccelNewMap();
	RT_RayModel_Clear();
}

void VK_RayFrameBegin( void ) {
	ASSERT(vk_core.rtx);

	XVK_RayModel_ClearForNextFrame();
	RT_LightsFrameBegin();
}

static void parseDebugDisplayValue( void ) {
	if (!(g_rtx.debug.rt_debug_display_only->flags & FCVAR_CHANGED))
		return;

	g_rtx.debug.rt_debug_display_only->flags &= ~FCVAR_CHANGED;

	const char *cvalue = g_rtx.debug.rt_debug_display_only->string;
#define LIST_DISPLAYS(X) \
	X(VOLUMETRIC, "filtered volumetric single scattering only") \
	X(BLOOM_SOURCE, "thresholded HDR bloom source") \
	X(BLOOM, "HDR bloom halo only") \
	X(BASECOLOR, "material base_color value") \
	X(BASEALPHA, "material alpha value") \
	X(EMISSIVE, "emissive color") \
	X(NSHADE, "shading normal") \
	X(NGEOM, "geometry normal") \
	X(LIGHTING, "all lighting, direct and indirect, w/o base_color") \
	X(SURFHASH, "each surface has random color") \
	X(DIRECT, "direct lighting only, both diffuse and specular") \
	X(DIRECT_DIFF, "direct diffuse lighting only") \
	X(DIRECT_SPEC, "direct specular lighting only") \
	X(INDIRECT, "indirect lighting only (bounced), diffuse and specular together") \
	X(INDIRECT_DIFF, "indirect diffuse only") \
	X(INDIRECT_SPEC, "indirect specular only") \
	X(TRIHASH, "each triangle is drawn with random color") \
	X(MATERIAL, "red = roughness, green = metalness") \
	X(DIFFUSE, "direct + indirect diffuse, spatially denoised") \
	X(SPECULAR, "direct + indirect specular, spatially denoised") \
	X(SHADOW_DIFF, "Heitz filtered diffuse visibility") \
	X(SHADOW_SPEC, "Heitz filtered specular visibility") \
	X(SHADOW_SIGMA_DIFF, "Heitz diffuse filter sigma, white = maximum") \
	X(SHADOW_SIGMA_SPEC, "Heitz specular filter sigma, white = maximum") \

#define X(suffix, info) \
	if (0 == Q_stricmp(cvalue, #suffix)) { \
		WARN("setting debug display to %s", "DEBUG_DISPLAY_"#suffix); \
		g_rtx.debug.rt_debug_display_only_value = DEBUG_DISPLAY_##suffix; \
		return; \
	}
LIST_DISPLAYS(X)
#undef X

	if (Q_strlen(cvalue) > 0) {
		gEngine.Con_Printf("Invalid rt_debug_display_only mode %s. Valid modes are:\n", cvalue);
#define X(suffix, info) gEngine.Con_Printf("\t%s -- %s\n", #suffix, info);
LIST_DISPLAYS(X)
#undef X
	}

	g_rtx.debug.rt_debug_display_only_value = DEBUG_DISPLAY_DISABLED;
//#undef LIST_DISPLAYS
}

static void parseDebugFlags( void ) {
	if (!(g_rtx.debug.rt_debug_flags->flags & FCVAR_CHANGED))
		return;

	g_rtx.debug.rt_debug_flags->flags &= ~FCVAR_CHANGED;
	g_rtx.debug.rt_debug_flags_value = 0;

#define LIST_DEBUG_FLAGS(X) \
	X(WHITE_FURNACE, "white furnace mode: diffuse white materials, diffuse sky light only") \

	const char *cvalue = g_rtx.debug.rt_debug_flags->string;
#define X(suffix, info) \
	if (0 == Q_stricmp(cvalue, #suffix)) { \
		WARN("setting debug flags to %s", "DEBUG_FLAG_"#suffix); \
		g_rtx.debug.rt_debug_flags_value |= DEBUG_FLAG_##suffix; \
	} else
LIST_DEBUG_FLAGS(X)
#undef X

	/* else: no valid flags found */
	if (Q_strlen(cvalue) > 0) {
		gEngine.Con_Printf("Invalid rt_debug_flags value %s. Valid flags are:\n", cvalue);
#define X(suffix, info) gEngine.Con_Printf("\t%s -- %s\n", #suffix, info);
LIST_DEBUG_FLAGS(X)
#undef X
	}

//#undef LIST_DEBUG_FLAGS
}

static uint32_t getRandomSeed( void ) {
	if (g_rtx.debug.rt_debug_fixed_random_seed->string[0])
		return (uint32_t)g_rtx.debug.rt_debug_fixed_random_seed->value;

	return (uint32_t)gEngine.COM_RandomLong(0, INT32_MAX);
}

static float volumeCvar(cvar_t *cvar, float fallback, float low, float high) {
	return isfinite(cvar->value) ? bound(low, cvar->value, high) : fallback;
}

static void addTestFogVolume(void) {
	const int argc = gEngine.Cmd_Argc();
	if (argc != 1 && argc != 2 && argc != 3 && argc != 6 && argc != 7 && argc != 8) {
		gEngine.Con_Printf("Usage: rt_fog_volume_add [radius [density [r g b [anisotropy [fade]]]]]\nRadius and fade are world units; colour is linear RGB 0..1.\n");
		return;
	}
	const float low[] = {0.01f, 0.f, 0.f, 0.f, 0.f, -0.95f, 0.f};
	const float high[] = {1000000.f, 1.f, 1.f, 1.f, 1.f, 0.95f, 1000000.f};
	float value[7] = {0};
	for (int i = 0; i < argc - 1; ++i) {
		char trailing;
		if (sscanf(gEngine.Cmd_Argv(i + 1), "%f%c", &value[i], &trailing) != 1 ||
			!isfinite(value[i]) || value[i] < low[i] || value[i] > high[i]) {
			gEngine.Con_Printf("Invalid fog argument %d: expected finite value in %g..%g; volume unchanged\n", i + 1, low[i], high[i]);
			return;
		}
	}
	// Validate the complete request before changing any live settings.
	if (argc >= 2) gEngine.Cvar_Set("rt_fog_volume_radius", gEngine.Cmd_Argv(1));
	if (argc >= 3) gEngine.Cvar_Set("rt_fog_volume_density", gEngine.Cmd_Argv(2));
	if (argc >= 6) {
		char color[96];
		Q_snprintf(color, sizeof(color), "%.9g %.9g %.9g", value[2], value[3], value[4]);
		gEngine.Cvar_Set("rt_fog_volume_color", color);
	}
	if (argc >= 7) gEngine.Cvar_Set("rt_fog_volume_anisotropy", gEngine.Cmd_Argv(6));
	if (argc == 8) gEngine.Cvar_Set("rt_fog_volume_fade", gEngine.Cmd_Argv(7));
	g_rtx.fog_test_active = false;
	gEngine.Cvar_Set("rt_fog_volume_test", "1");
	g_rtx.discontinuity = true;
}

static void testFogColor(vec3_t color) {
	char trailing;
	if (sscanf(rt_fog_volume_color->string, "%f %f %f %c", &color[0], &color[1], &color[2], &trailing) != 3 ||
		!isfinite(color[0]) || !isfinite(color[1]) || !isfinite(color[2])) {
		VectorSet(color, 0.95f, 0.95f, 0.95f);
		return;
	}
	for (int i = 0; i < 3; ++i) color[i] = bound(0.f, color[i], 1.f);
}

static void removeTestFogVolume(void) {
	g_rtx.fog_test_active = false;
	gEngine.Cvar_Set("rt_fog_volume_test", "0");
	g_rtx.discontinuity = true;
}

static void produceUboResource(struct Producer* p, struct vk_combuf_s *combuf, const FrameContext *ctx) {
	// TODO using frame_sequence is only accidental synchronization. It should be done via e.g. resource->consumed or smth.
	const size_t ubo_slot_offset = (ctx->frame_sequence % MAX_FRAMES_IN_FLIGHT) * g_rtx.uniform.unit_size;
	struct UniformBuffer *const ubo = PTR_CAST(struct UniformBuffer, (char*)g_rtx.uniform.buffer.mapped + ubo_slot_offset);
	g_rtx.uniform.resource->offset = ubo_slot_offset;
	memcpy(ubo, &g_rtx.uniform.current, sizeof(struct UniformBuffer));
	ubo->frame_counter = ctx->frame_sequence;
}

static struct UniformBuffer prepareUniformBuffer( const vk_ray_frame_render_args_t *args, float fov_angle_y, int frame_width, int frame_height ) {
	struct UniformBuffer ret = {0};
	ret.time = gp_cl->time;
	R_GetSceneFogParams( ret.fog_color, ret.fog_params, false );
	R_GetSceneFogParams( ret.fog_color, ret.sky_fog_params, true );
	ret.fog_enabled = CVAR_TO_BOOL( vk_fog );
	ret.fog_liquid = g_fog.fogEnabled && !FBitSet( gp_host->features, ENGINE_QUAKE_COMPATIBLE );
	ret.fog_sky_half_size = (int)( WORLDMODEL ? MOVEVARS->zmax * 1.73f : 2048.0f ) >> 1;
	ret.blue_noise_2d_texture = (uint32_t)tglob.blueNoise2DTexture;
	ret.bounce_count = (uint32_t)bound(0, (int)rt_bounces->value, 64);
	ret.lightcache_init_frame = g_rtx.lightcache_init_frame;
	Matrix4x4_ToArrayFloatGL(*args->view, (float*)ret.view);
	Matrix4x4_ToArrayFloatGL(*args->projection, (float*)ret.proj);
	matrix4x4 proj_inv, view_inv;
	Matrix4x4_Invert_Full(proj_inv, *args->projection);
	Matrix4x4_ToArrayFloatGL(proj_inv, (float*)ret.inv_proj);

	// TODO there's a more efficient way to construct an inverse view matrix
	// from vforward/right/up vectors and origin in g_camera
	Matrix4x4_Invert_Full(view_inv, *args->view);
	Matrix4x4_ToArrayFloatGL(view_inv, (float*)ret.inv_view);

	// previous frame matrices
	Matrix4x4_ToArrayFloatGL(g_rtx.prev_proj, (float*)ret.prev_proj);
	Matrix4x4_ToArrayFloatGL(g_rtx.prev_view, (float*)ret.prev_view);
	Matrix4x4_ToArrayFloatGL(g_rtx.prev_inv_proj, (float*)ret.prev_inv_proj);
	Matrix4x4_ToArrayFloatGL(g_rtx.prev_inv_view, (float*)ret.prev_inv_view);
	Matrix4x4_Copy(g_rtx.prev_proj, *args->projection);
	Matrix4x4_Copy(g_rtx.prev_view, *args->view);
	Matrix4x4_Copy(g_rtx.prev_inv_view, view_inv);
	Matrix4x4_Copy(g_rtx.prev_inv_proj, proj_inv);

	ret.res[0] = frame_width;
	ret.res[1] = frame_height;
	ret.ray_cone_width = atanf((2.0f*tanf(DEG2RAD(fov_angle_y) * 0.5f)) / (float)frame_height);
	ret.skybox_exposure = R_TexturesGetSkyboxInfo().exposure;
	ret.bloom_enabled = CVAR_TO_BOOL(rt_bloom);
	// Keep clamp bounds positive and ordered, including for invalid cvar input.
	ret.auto_exposure_min = bound(1.f / 16777216.f, rt_auto_exposure_min->value, 16777216.f);
	ret.auto_exposure_max = bound(ret.auto_exposure_min, rt_auto_exposure_max->value, 16777216.f);
	ret.restir[0] = RT_LightsNearThreshold();
	ret.area_lod[0] = ret.restir[0];
	ret.area_lod[1] = volumeCvar(rt_area_lod_shadow_threshold, 0.001f, 0.f, 1000000.f);
	ret.area_lod[2] = CVAR_TO_BOOL(rt_area_lod_shadow_disk) ? 1.f : 0.f;
	ret.area_lod[3] = 0.f;
	ret.restir[1] = volumeCvar(rt_restir_roughness, 0.35f, 0.05f, 1.f);
	ret.restir[2] = volumeCvar(rt_restir_confidence_ratio, 0.3f, 0.f, 1000000.f);
	ret.restir[3] = rt_projected_sampling->value == 1.f ? 1.f : 2.f;
	const float direct_history = rt_restir_history->value;
	ret.restir_restart_probability = isfinite(direct_history) ? 1.f / Q_max(direct_history, 1.f) : 1.f / 2000.f;
	ret.spatial_fast = CVAR_TO_BOOL(rt_restir_spatial_fast);
	ret.spatial_sampling_flags = (CVAR_TO_BOOL(rt_restir_permutation) ? 1u : 0u) |
		(CVAR_TO_BOOL(rt_restir_poisson_temporal) ? 2u : 0u);
	ret.spatial_fast_bilateral = CVAR_TO_BOOL(rt_restir_spatial_fast_bilateral);
	ret.spatial_fast_firefly_sigma = volumeCvar(rt_restir_spatial_fast_firefly_sigma, 1.f, 0.f, 16.f);
	ret.spatial_fast_radius = volumeCvar(rt_restir_spatial_fast_radius, 4.f, 0.f, 1024.f);
	ret.restir_spatial = CVAR_TO_BOOL(rt_restir_spatial);
	ret.restir_temporal = CVAR_TO_BOOL(rt_restir_temporal);
	ret.restir_temporal_reset_threshold = volumeCvar(rt_restir_temporal_reset_threshold, 0.7f, 0.f, 1.f);
	ret.restir_candidates = (uint32_t)volumeCvar(rt_restir_candidates, 16.f, 0.f, 65535.f);
	ret.restir_diffuse_radius = volumeCvar(rt_restir_diffuse_radius, 12.f, 0.f, 1024.f);
	ret.restir_specular_radius_scale = volumeCvar(rt_restir_specular_radius_scale, 1.f, 0.f, 64.f);

	if (g_rtx.uniform.current.res[0] != frame_width || g_rtx.uniform.current.res[1] != frame_height)
		g_rtx.discontinuity = true;

	// A change of signal representation must not blend in the previous mode.
	cvar_t *const temporal_settings[] = {vk_gi_sh_blur, rt_gi_sh_temporal,
		rt_gi_poisson, rt_denoise_gi_by_sh, rt_separated_reflection, rt_disable_reprojection,
		rt_disable_gi, rt_disable_blending_for_bounces, rt_spatial_reconstruction, rt_bounces, rt_projected_sampling,
		rt_restir_permutation, rt_restir_poisson_temporal, rt_restir_spatial_fast_bilateral, rt_restir_spatial_fast_firefly_sigma, rt_restir_spatial_fast, rt_restir, rt_restir_light_threshold, rt_restir_roughness,
		rt_area_lod, rt_area_lod_threshold, rt_area_lod_shadow_threshold, rt_area_lod_shadow_disk,
		rt_water_volumetric, rt_fog_volume_test, rt_fog_volume_density, rt_volumetric_divisor,
		rt_fog_volume_color, rt_fog_volume_radius, rt_fog_volume_anisotropy, rt_fog_volume_fade,
		rt_volumetric_steps, rt_volumetric_light_samples, rt_volumetric_history,
		rt_volumetric_distance, rt_water_volume_cone, vk_fog};
	for (size_t i = 0; i < sizeof(temporal_settings) / sizeof(temporal_settings[0]); ++i) {
		if (temporal_settings[i]->flags & FCVAR_CHANGED) {
			temporal_settings[i]->flags &= ~FCVAR_CHANGED;
			g_rtx.discontinuity = true;
		}
	}

	parseDebugDisplayValue();
	if (g_rtx.debug.rt_debug_display_only_value) {
		ret.debug_display_only = g_rtx.debug.rt_debug_display_only_value;
	} else {
		ret.debug_display_only = r_lightmap->value != 0 ? DEBUG_DISPLAY_LIGHTING : DEBUG_DISPLAY_DISABLED;
	}

	parseDebugFlags();
	ret.debug_flags = g_rtx.debug.rt_debug_flags_value;

	ret.volumetric_divisor = (uint32_t)volumeCvar(rt_volumetric_divisor, 3.f, 2.f, 3.f);
	ret.volumetric_steps = (uint32_t)volumeCvar(rt_volumetric_steps, 16.f, 4.f, 64.f);
	ret.volumetric_light_samples = (uint32_t)volumeCvar(rt_volumetric_light_samples, 1.f, 0.f, 4.f);
	ret.volumetric_history = volumeCvar(rt_volumetric_history, 0.85f, 0.f, 0.95f);
	ret.volumetric_distance = volumeCvar(rt_volumetric_distance, 2048.f, 16.f, 10000.f);
	ret.water_volume_cone = DEG2RAD(volumeCvar(rt_water_volume_cone, 6.f, 0.f, 30.f));
	if (!CVAR_TO_BOOL(rt_fog_volume_test)) {
		g_rtx.fog_test_active = false;
	} else if (!g_rtx.fog_test_active) {
		for (int i = 0; i < 3; ++i) g_rtx.fog_test_origin[i] = view_inv[i][3];
		g_rtx.fog_test_active = true;
		g_rtx.discontinuity = true;
		gEngine.Con_Printf("Fog test cube at %.1f %.1f %.1f (radius %.3f world units, density %.5f, color %s, anisotropy %.3f)\n",
			g_rtx.fog_test_origin[0], g_rtx.fog_test_origin[1], g_rtx.fog_test_origin[2],
			rt_fog_volume_radius->value, rt_fog_volume_density->value, rt_fog_volume_color->string, rt_fog_volume_anisotropy->value);
	}
	if (ret.fog_enabled && !(ret.debug_flags & DEBUG_FLAG_WHITE_FURNACE)) {
		ret.water_volumetric = CVAR_TO_BOOL(rt_water_volumetric);
		ret.fog_volume_count = Q_min(g_map_entities.fog_volume_count, MAX_FOG_VOLUMES - 1);
		for (uint32_t i = 0; i < ret.fog_volume_count; ++i) {
			struct FogVolume *v = &ret.fog_volumes[i];
			VectorCopy(g_map_entities.fog_volumes[i].mins, v->mins_density);
			VectorCopy(g_map_entities.fog_volumes[i].maxs, v->maxs_g);
			VectorCopy(g_map_entities.fog_volumes[i].albedo, v->albedo);
			v->albedo[3] = g_map_entities.fog_volumes[i].fade;
			v->mins_density[3] = g_map_entities.fog_volumes[i].density;
			v->maxs_g[3] = g_map_entities.fog_volumes[i].anisotropy;
		}
		if (g_rtx.fog_test_active) {
			struct FogVolume *v = &ret.fog_volumes[ret.fog_volume_count++];
			const float radius = volumeCvar(rt_fog_volume_radius, 196.8504f, 0.01f, 1000000.f);
			vec3_t color;
			testFogColor(color);
			for (int i = 0; i < 3; ++i) {
				v->mins_density[i] = g_rtx.fog_test_origin[i] - radius;
				v->maxs_g[i] = g_rtx.fog_test_origin[i] + radius;
				v->albedo[i] = color[i];
			}
			v->mins_density[3] = volumeCvar(rt_fog_volume_density, 0.0002f, 0.f, 1.f);
			v->maxs_g[3] = volumeCvar(rt_fog_volume_anisotropy, 0.2f, -0.95f, 0.95f);
			v->albedo[3] = volumeCvar(rt_fog_volume_fade, 0.f, 0.f, 1000000.f);
		}
	}

	ret.random_seed = getRandomSeed();

#define SET_RENDERER_FLAG(cvar,flag) (CVAR_TO_BOOL(cvar) ? flag : 0)
	ret.renderer_flags = SET_RENDERER_FLAG(rt_only_diffuse_gi, RENDERER_FLAG_ONLY_DIFFUSE_GI) |
						  SET_RENDERER_FLAG(rt_separated_reflection, RENDERER_FLAG_SEPARATED_REFLECTION) |
						  SET_RENDERER_FLAG(rt_denoise_gi_by_sh, RENDERER_FLAG_DENOISE_GI_BY_SH) |
						  SET_RENDERER_FLAG(rt_disable_gi, RENDERER_FLAG_DISABLE_GI) |
						  SET_RENDERER_FLAG(rt_disable_blending_for_bounces, RENDERER_FLAG_DISABLE_BLENDING_FOR_BOUNCES) |
						  SET_RENDERER_FLAG(rt_spatial_reconstruction, RENDERER_FLAG_REFLECTION_RECONSTRUCTION) |
						  SET_RENDERER_FLAG(rt_gi_poisson, RENDERER_FLAG_GI_POISSON) |
						  SET_RENDERER_FLAG(vk_gi_sh_blur, RENDERER_FLAG_GI_SH_BLUR) |
						  SET_RENDERER_FLAG(rt_gi_sh_temporal, RENDERER_FLAG_GI_SH_TEMPORAL) |
						  SET_RENDERER_FLAG(rt_disable_reprojection, RENDERER_FLAG_DISABLE_REPROJECTION) |
						  ((g_rtx.restir ? rt_projected_sampling->value == 1.f : g_rtx.projected_sampling) ? RENDERER_FLAG_PROJECTED_SAMPLING : 0) |
						  (g_rtx.restir ? RENDERER_FLAG_RESTIR : 0) |
						  (g_rtx.area_lod ? RENDERER_FLAG_AREA_LOD : 0) |
						  RENDERER_FLAG_FIREFLY_REJECTION;
#undef SET_RENDERER_FLAG

	return ret;
}

typedef struct {
	const vk_ray_frame_render_args_t* render_args;
	int frame_index;
	uint32_t frame_counter;
	float fov_angle_y;
	int frame_width, frame_height;
} perform_tracing_args_t;

static r_vk_image_t* performTracing( vk_combuf_t *combuf, const perform_tracing_args_t* args) {
	APROF_SCOPE_DECLARE_BEGIN(perform, __FUNCTION__);
	const VkCommandBuffer cmdbuf = combuf->cmdbuf;
	DEBUG_BEGIN(cmdbuf, "yay tracing");

	if (R_BrushPrepareLightcache(combuf, g_rtx.lightcache_needs_init))
		g_rtx.lightcache_init_frame = args->frame_counter;
	g_rtx.lightcache_needs_init = false;

	g_rtx.uniform.current = prepareUniformBuffer(args->render_args, args->fov_angle_y, args->frame_width, args->frame_height);

	ASSERT(g_rtx.meatpipe);
	r_vk_image_t *const ret = R_VkMeatpipeDispatch(g_rtx.meatpipe, (vk_meatpipe_dispatch_t){
		.combuf = combuf,
		.frame_sequence = args->frame_counter,
		.frame_set_slot = args->frame_index,
		.width = args->frame_width,
		.height = args->frame_height,
		.is_discontinuous = g_rtx.discontinuity,
	});

	if (g_rtx.discontinuity) {
		DEBUG("discontinuity => false");
		g_rtx.discontinuity = false;
	}

	DEBUG_END(cmdbuf);
	APROF_SCOPE_END(perform);

	return ret;
}

static void destroyMeatpipe(void) {
	R_VkMeatpipeDestroy(g_rtx.meatpipe);
	g_rtx.meatpipe = NULL;
}

static qboolean reloadMeatpipe(void) {
	const qboolean area_lod = CVAR_TO_BOOL(rt_area_lod);
	const qboolean projected = !area_lod && CVAR_TO_BOOL(rt_projected_sampling);
	const qboolean restir = !area_lod && CVAR_TO_BOOL(rt_restir);
	g_rtx.requested_projected_sampling = CVAR_TO_BOOL(rt_projected_sampling);
	g_rtx.requested_restir = CVAR_TO_BOOL(rt_restir);
	g_rtx.requested_area_lod = area_lod;
	struct vk_meatpipe_s *const newpipe = R_VkMeatpipeCreateFromFile(restir ? "rt_restir.meat" : projected ? "rt_projected.meat" : "rt.meat");
	if (!newpipe)
		return false;

	if (!R_VkMeatpipeAcquireResources(newpipe, g_rtx.max_frame_width, g_rtx.max_frame_height))
		goto fail;

	destroyMeatpipe();

	g_rtx.meatpipe = newpipe;
	g_rtx.projected_sampling = projected;
	g_rtx.restir = restir;
	g_rtx.area_lod = area_lod;
	g_rtx.discontinuity = true;
	g_rtx.lightcache_needs_init = true;
	g_rtx.meatpipe_out = R_VkResourceFindByName("dest");
	ASSERT(g_rtx.meatpipe_out);

	return true;

fail:
	R_VkMeatpipeDestroy(newpipe);
	return false;
}

static void reloadOrResizeIfNeeded(const vk_ray_frame_render_args_t* args) {
	qboolean need_resize = false;

	if (g_rtx.max_frame_width < args->dst->width) {
		g_rtx.max_frame_width = ALIGN_UP(args->dst->width, 16);
		WARN("Increasing max_frame_width to %d", g_rtx.max_frame_width);
		need_resize = true;
	}

	if (g_rtx.max_frame_height < args->dst->height) {
		g_rtx.max_frame_height = ALIGN_UP(args->dst->height, 16);
		WARN("Increasing max_frame_height to %d", g_rtx.max_frame_height);
		need_resize = true;
	}

	if (g_rtx.reload_pipeline || g_rtx.requested_projected_sampling != CVAR_TO_BOOL(rt_projected_sampling) ||
		g_rtx.requested_restir != CVAR_TO_BOOL(rt_restir) ||
		g_rtx.requested_area_lod != CVAR_TO_BOOL(rt_area_lod)) {
		WARN("Reloading RTX shaders/pipelines");
		XVK_CHECK(vkDeviceWaitIdle(vk_core.device));

		if (reloadMeatpipe())
			need_resize = false;

		g_rtx.reload_pipeline = false;
	}

	if (need_resize) {
		if (!R_VkMeatpipeAcquireResources(g_rtx.meatpipe, g_rtx.max_frame_width, g_rtx.max_frame_height)) {
			ERR("Unable to reacquire resources and resize RT framebuffer. Bad things will happen.");
		}
		g_rtx.lightcache_needs_init = true;
		need_resize = false;
	}

	ASSERT(args->dst->width <= g_rtx.max_frame_width);
	ASSERT(args->dst->height <= g_rtx.max_frame_height);
}

void VK_RayFrameEnd(const vk_ray_frame_render_args_t* args)
{
	APROF_SCOPE_DECLARE_BEGIN(ray_frame_end, __FUNCTION__);

	ASSERT(vk_core.rtx);
	// ubo should contain two matrices
	// FIXME pass these matrices explicitly to let RTX module handle ubo itself

	g_rtx.frame_number++;

	reloadOrResizeIfNeeded(args);

	// TODO dynamic scaling based on perf
	const int frame_width = args->dst->width;
	const int frame_height = args->dst->height;

	// Do not draw when we have no swapchain
	if (!args->dst->image)
		goto tail;

	if (RT_VkAccelIsEmpty()) {
		R_VkImageClear( args->dst, args->combuf, NULL );
	} else {
		const perform_tracing_args_t trace_args = {
			.render_args = args,
			.frame_index = (g_rtx.frame_number % 2),
			.frame_counter = g_rtx.frame_number,
			.fov_angle_y = args->fov_angle_y,
			.frame_width = frame_width,
			.frame_height = frame_height,
		};
		r_vk_image_t *const result = performTracing( args->combuf, &trace_args );
		ASSERT(g_rtx.meatpipe_out);
		const r_vkimage_blit_args blit_args = {
			.src = {
				.image = result,
				.width = frame_width,
				.height = frame_height,
			},
			.dst = {
				.image = args->dst,
			},
		};

		R_VkImageBlit( args->combuf, &blit_args );
	}

tail:
	APROF_SCOPE_END(ray_frame_end);
}

static void reloadPipeline( void ) {
	g_rtx.reload_pipeline = true;
}

qboolean VK_RayInit( void )
{
	ASSERT(vk_core.rtx);
	// TODO complain and cleanup on failure

	g_rtx.max_frame_width = MIN_FRAME_WIDTH;
	g_rtx.max_frame_height = MIN_FRAME_HEIGHT;

	if (!RT_VkAccelInit())
		return false;

	// FIXME shutdown accel
	if (!RT_DynamicModelInit())
		return false;

	g_rtx.uniform.unit_size = ALIGN_UP(sizeof(struct UniformBuffer), v_device_info.properties.limits.minUniformBufferOffsetAlignment);

	if (!VK_BufferCreate("ray uniform.buffer", &g_rtx.uniform.buffer, g_rtx.uniform.unit_size * MAX_FRAMES_IN_FLIGHT,
		VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT,
		VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT | VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT))
	{
		// TODO cleanup
		return false;
	}

	g_rtx.uniform.producer = (Producer) {
		.name = "ubo",
		.produce = produceUboResource,
	};

	g_rtx.uniform.resource = R_VkBufferRegisterAsResource((r_vkbuffer_register_as_resource_t){
		.name = "ubo",
		.type = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
		.buffer = &g_rtx.uniform.buffer,
		.offset = 0, // Will be set dynamically each frame
		.size = sizeof(struct UniformBuffer),
		.producer = &g_rtx.uniform.producer,
	});

	if (!RT_KusochkiInit()) {
		// TODO cleanup
		return false;
	}

	if (!RT_DecalsInit()) {
		return false;
	}

	R_BrushPrepareLightcache(NULL, true);
	reloadMeatpipe();
	if (!g_rtx.meatpipe)
		return false;

	RT_RayModel_Clear();

	gEngine.Cmd_AddCommand("rt_debug_reload_pipelines", reloadPipeline, "Reload RT pipelines");
	gEngine.Cmd_AddCommand("rt_fog_volume_add", addTestFogVolume, "Place/reposition test fog: [radius [density [r g b [anisotropy [fade]]]]]");
	gEngine.Cmd_AddCommand("rt_fog_volume_remove", removeTestFogVolume, "Remove the runtime test fog cube (map fog is retained)");

#define X(name, info) #name ", "
	g_rtx.debug.rt_debug_display_only = gEngine.Cvar_Get("rt_debug_display_only", "", FCVAR_GLCONFIG,
		"Display only the specified channel (" LIST_DISPLAYS(X) "etc)");

	g_rtx.debug.rt_debug_flags = gEngine.Cvar_Get("rt_debug_flags", "", FCVAR_GLCONFIG,
		"Enable shader debug flags (" LIST_DEBUG_FLAGS(X) "etc)");
#undef X

	g_rtx.debug.rt_debug_fixed_random_seed = gEngine.Cvar_Get("rt_debug_fixed_random_seed", "", FCVAR_GLCONFIG,
		"Fix random seed value for RT monte carlo sampling. Used for reproducible regression testing");

	return true;
}

void VK_RayShutdown( void ) {
	ASSERT(vk_core.rtx);
	gEngine.Cmd_RemoveCommand("rt_fog_volume_add");
	gEngine.Cmd_RemoveCommand("rt_fog_volume_remove");

	destroyMeatpipe();
	R_BrushLightcacheShutdown();

	RT_DecalsShutdown();
	RT_KusochkiShutdown();
	VK_BufferDestroy(&g_rtx.uniform.buffer);

	RT_VkAccelShutdown();
	RT_DynamicModelShutdown();
}

void RT_FrameDiscontinuity( void ) {
	DEBUG("%s", __FUNCTION__);
	g_rtx.discontinuity = true;
}

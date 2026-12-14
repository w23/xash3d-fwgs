#pragma once

#include "cvardef.h"

#include "xash3d_types.h" // required for ref_api.h
#include "const.h" // required for ref_api.h
#include "com_model.h" // required for ref_api.h
#include "ref_api.h"

// from engine/common/cvar.h
#define FCVAR_READ_ONLY		(1<<17)	// cannot be set by user at all, and can't be requested by CvarGetPointer from game dlls

#define CVAR_TO_BOOL( x )		((x) && ((x)->value != 0.0f) ? true : false )

void VK_LoadCvars( void );
void VK_LoadCvarsAfterInit( void );

#define DECLARE_CVAR(X) \
	X(cl_lightstyle_lerping) \
	X(r_dlight_virtual_radius) \
	X(r_lighting_modulate) \
	X(r_lightmap) \
	X(r_infotool) \
	X(vk_fog) \
	X(vk_device_target_id) \
	X(vk_debug_log) \
	X(rt_capable) \
	X(rt_force_disable) \
	X(rt_enable) \
	X(rt_bounces) \
	X(rt_bloom) \
	X(rt_water_volumetric) \
	X(rt_fog_volume_test) \
	X(rt_fog_volume_density) \
	X(rt_fog_volume_color) \
	X(rt_fog_volume_radius) \
	X(rt_fog_volume_anisotropy) \
	X(rt_fog_volume_fade) \
	X(rt_volumetric_divisor) \
	X(rt_volumetric_steps) \
	X(rt_volumetric_light_samples) \
	X(rt_volumetric_history) \
	X(rt_volumetric_distance) \
	X(rt_water_volume_cone) \
	X(rt_auto_exposure_min) \
	X(rt_auto_exposure_max) \
	X(rt_only_diffuse_gi) \
	X(rt_separated_reflection) \
	X(rt_denoise_gi_by_sh) \
	X(rt_disable_gi) \
	X(rt_spatial_reconstruction) \
	X(vk_gi_sh_blur) \
	X(rt_gi_sh_temporal) \
	X(rt_gi_poisson) \
	X(rt_disable_reprojection) \
	X(rt_projected_sampling) \
	X(rt_direct_ris) \
	X(rt_direct_ris_threshold) \
	X(rt_direct_ris_roughness) \
	X(rt_direct_ris_confidence_ratio) \
	X(rt_direct_ris_history) \
	X(rt_direct_ris_spatial) \
	X(rt_spatial_reconstruction_fast) \
	X(rt_spatial_fast_firefly_sigma) \
	X(rt_spatial_fast_bilateral) \
	X(rt_restir_permutation) \
	X(rt_spatial_poisson_temporal) \
	X(rt_spatial_reconstruction_fast_radius) \
	X(rt_direct_ris_temporal) \
	X(rt_direct_ris_temporal_reset_threshold) \
	X(rt_direct_ris_candidates) \
	X(rt_direct_ris_diffuse_radius) \
	X(rt_direct_ris_specular_radius_scale) \

#define EXTERN_CVAR(cvar) extern cvar_t *cvar;
DECLARE_CVAR(EXTERN_CVAR)
#undef EXTERN_CVAR

DECLARE_ENGINE_SHARED_CVAR_LIST()

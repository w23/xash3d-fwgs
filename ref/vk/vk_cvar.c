#include "vk_cvar.h"
#include "vk_common.h"
#include "vk_core.h"
#include "vk_logs.h"

#define NONEXTERN_CVAR(cvar) cvar_t *cvar;
DECLARE_CVAR(NONEXTERN_CVAR)
#undef NONEXTERN_CVAR

DEFINE_ENGINE_SHARED_CVAR_LIST()

static void setDebugLog( void ) {
	const int argc = gEngine.Cmd_Argc();
	const char *const modules = argc > 1 ? gEngine.Cmd_Argv(1) : "";
	gEngine.Cvar_Set("vk_debug_log_", modules);
	R_LogSetVerboseModules( modules );
}

void VK_LoadCvars( void )
{
#define gEngfuncs gEngine // ...
	RETRIEVE_ENGINE_SHARED_CVAR_LIST()

	r_dlight_virtual_radius = gEngine.Cvar_Get( "r_dlight_virtual_radius", "3", FCVAR_GLCONFIG, "increase dlight radius virtually by this amount" );
	r_lighting_modulate = gEngine.Cvar_Get( "r_lighting_modulate", "0.6", FCVAR_ARCHIVE, "lightstyles modulate scale" );
	cl_lightstyle_lerping = gEngine.pfnGetCvarPointer( "cl_lightstyle_lerping" );
	r_lightmap = gEngine.Cvar_Get( "r_lightmap", "0", FCVAR_CHEAT, "lightmap debugging tool" );
	vk_fog = gEngine.Cvar_Get( "vk_fog", "1", FCVAR_GLCONFIG, "allow rendering fog in raster mode" );
	r_infotool = gEngine.Cvar_Get( "r_infotool", "0", FCVAR_CHEAT, "DEBUG: print entity info under crosshair" );
	rt_force_disable = gEngine.Cvar_Get( "rt_force_disable", "0", FCVAR_GLCONFIG, "Force disable Ray Tracing" );
	vk_device_target_id = gEngine.Cvar_Get( "vk_device_target_id", "", FCVAR_GLCONFIG, "Selected video device id" );

	vk_debug_log = gEngine.Cvar_Get("vk_debug_log_", "", FCVAR_GLCONFIG | FCVAR_READ_ONLY, "");
	R_LogSetVerboseModules( vk_debug_log->string );

	gEngine.Cmd_AddCommand("vk_debug_log", setDebugLog, "Set modules to enable debug logs for");
}

void VK_LoadCvarsAfterInit( void )
{
	rt_capable = gEngine.Cvar_Get( "rt_capable", vk_core.rtx ? "1" : "0", FCVAR_READ_ONLY, "" );

	if (vk_core.rtx) {
		rt_enable = gEngine.Cvar_Get( "rt_enable", "1", FCVAR_GLCONFIG, "Enable or disable Ray Tracing mode" );
		rt_bounces = gEngine.Cvar_Get( "rt_bounces", "3", FCVAR_GLCONFIG, "Path tracing ray bounces" );
		rt_single_environment_light = gEngine.Cvar_Get("rt_single_environment_light", "1", FCVAR_GLCONFIG, "Reserve slot 0 for one environment light, replace it on addition and always sample it in every cluster");
		rt_bloom = gEngine.Cvar_Get("rt_bloom", "1", FCVAR_GLCONFIG, "Enable HDR bloom");
		rt_water_volumetric = gEngine.Cvar_Get("rt_water_volumetric", "1", FCVAR_GLCONFIG, "Replace liquid fog with lit single scattering and absorption");
		rt_fog_volume_test = gEngine.Cvar_Get("rt_fog_volume_test", "0", 0, "Place a stationary fog cube at the camera on 0 to 1 transition (10m sides by default); 0 removes it");
		rt_fog_volume_density = gEngine.Cvar_Get("rt_fog_volume_density", "0.0002", 0, "Test fog extinction per Half-Life world unit");
		rt_fog_volume_color = gEngine.Cvar_Get("rt_fog_volume_color", "0.95 0.95 0.95", 0, "Test fog linear RGB scattering albedo, each component 0 to 1");
		rt_fog_volume_radius = gEngine.Cvar_Get("rt_fog_volume_radius", "196.8504", 0, "Test cube half extent from its centre in Half-Life world units");
		rt_fog_volume_anisotropy = gEngine.Cvar_Get("rt_fog_volume_anisotropy", "0.2", 0, "Test fog phase asymmetry, -0.95 to 0.95");
		rt_fog_volume_fade = gEngine.Cvar_Get("rt_fog_volume_fade", "0", 0, "Test fog boundary fade width in world units, 0 for hard edges");
		rt_volumetric_divisor = gEngine.Cvar_Get("rt_volumetric_divisor", "3", FCVAR_GLCONFIG, "Volumetric width/height divisor: 2 or 3");
		rt_volumetric_steps = gEngine.Cvar_Get("rt_volumetric_steps", "16", FCVAR_GLCONFIG, "Stratified samples per intersected medium interval, 4 to 64");
		rt_volumetric_light_samples = gEngine.Cvar_Get("rt_volumetric_light_samples", "1", FCVAR_GLCONFIG, "Local light visibility samples per volume sample, 1 to 4; 0 evaluates all lights; directional lights are always evaluated");
		rt_volumetric_history = gEngine.Cvar_Get("rt_volumetric_history", "0.85", FCVAR_GLCONFIG, "Volumetric temporal history weight, 0 to 0.95");
		rt_volumetric_distance = gEngine.Cvar_Get("rt_volumetric_distance", "2048", FCVAR_GLCONFIG, "Maximum camera path length for volumetric scattering");
		rt_water_volume_cone = gEngine.Cvar_Get("rt_water_volume_cone", "6", FCVAR_GLCONFIG, "Underwater sunlight cone half angle in degrees, 0 to 30");
		rt_auto_exposure_min = gEngine.Cvar_Get("rt_auto_exposure_min", "0.25", FCVAR_GLCONFIG, "Minimum auto-exposure multiplier (1/16777216 to 16777216)");
		rt_auto_exposure_max = gEngine.Cvar_Get("rt_auto_exposure_max", "4.0", FCVAR_GLCONFIG, "Maximum auto-exposure multiplier (at least rt_auto_exposure_min, up to 16777216)");
		rt_only_diffuse_gi = gEngine.Cvar_Get("rt_only_diffuse_gi", "", FCVAR_GLCONFIG, "Make global illumination only diffuse");
		rt_separated_reflection = gEngine.Cvar_Get("rt_separated_reflection", "", FCVAR_GLCONFIG, "Add separated high quality reflection pass");
		rt_denoise_gi_by_sh = gEngine.Cvar_Get("rt_denoise_gi_by_sh", "1", FCVAR_GLCONFIG, "Denoise global illumination by spherical harmonics");
		rt_disable_gi = gEngine.Cvar_Get("rt_disable_gi", "", FCVAR_GLCONFIG, "Disable global illumination calculation");
		rt_spatial_reconstruction = gEngine.Cvar_Get("rt_spatial_reconstruction", "1", FCVAR_GLCONFIG, "Reconstruct light-cache reflections with spatial reuse");
		vk_gi_sh_blur = gEngine.Cvar_Get("vk_gi_sh_blur", "1", FCVAR_GLCONFIG, "Enable rotated bilateral blur of indirect diffuse SH coefficients");
		rt_gi_sh_temporal = gEngine.Cvar_Get("rt_gi_sh_temporal", "1", FCVAR_GLCONFIG, "Accumulate indirect diffuse SH history before spatial blur");
		rt_gi_poisson = gEngine.Cvar_Get("rt_gi_poisson", "1", FCVAR_GLCONFIG, "Enable Poisson reconstruction of indirect diffuse SH");
		rt_disable_reprojection = gEngine.Cvar_Get("rt_disable_reprojection", "0", FCVAR_GLCONFIG, "Disable direct light, diffuse SH and reflection temporal filtering; preserve path reservoir reuse");
		rt_projected_sampling = gEngine.Cvar_Get("rt_projected_sampling", "0", FCVAR_GLCONFIG, "Use stochastic direct lighting with adaptive temporal accumulation");
		rt_disable_blending_for_bounces = gEngine.Cvar_Get("rt_disable_blending_for_bounces", "1", FCVAR_GLCONFIG, "Skip secondary-ray blending except for reflections with roughness <= 0.05");
		rt_restir = gEngine.Cvar_Get("rt_restir", "0", FCVAR_GLCONFIG, "Experimental mandatory near lighting plus temporal ReSTIR residual and lobe reconstruction");
		rt_area_lod = gEngine.Cvar_Get("rt_area_lod", "1", FCVAR_GLCONFIG, "Use Area Light LOD with a dithered distant disk approximation; overrides ReSTIR and projected sampling");
		rt_area_lod_threshold = gEngine.Cvar_Get("rt_area_lod_threshold", "0.05", FCVAR_GLCONFIG, "Area/distance squared threshold for the LTC approximation radius (0.0001 to 16); lower extends full LTC");
		rt_area_lod_shadow_threshold = gEngine.Cvar_Get("rt_area_lod_shadow_threshold", "0.001", FCVAR_GLCONFIG, "Skip local lights and shadow rays below this unshadowed linear-light brightness in Area Light LOD mode; 0 disables the cutoff");
		rt_area_lod_shadow_disk = gEngine.Cvar_Get("rt_area_lod_shadow_disk", "1", FCVAR_GLCONFIG, "Distant LTC shadows: 0 traces to the source center, 1 samples an equal-area disk (sphere lights use their visible cone)");
		rt_restir_light_threshold = gEngine.Cvar_Get("rt_restir_light_threshold", "0.05", FCVAR_GLCONFIG, "Area/distance squared threshold for the mandatory direct-light radius (0.0001 to 16)");
		rt_restir_roughness = gEngine.Cvar_Get("rt_restir_roughness", "0.35", FCVAR_GLCONFIG, "Minimum roughness for specular reservoir selection only (0.05 to 1)");
		rt_restir_confidence_ratio = gEngine.Cvar_Get("rt_restir_confidence_ratio", "0.3", FCVAR_GLCONFIG, "Reset a direct reservoir when relative brightness change exceeds this fraction; 0.3 allows +/-30 percent (0 to 1000000)");
		rt_restir_history = gEngine.Cvar_Get("rt_restir_history", "2000", FCVAR_GLCONFIG, "Mean direct reservoir lifetime in updates: random restart probability is 1/value; minimum 1, no hard history cap");
		rt_restir_spatial_fast_radius = gEngine.Cvar_Get("rt_restir_spatial_fast_radius", "7", FCVAR_GLCONFIG, "Fast specular radius and adaptive reflection radius limit in pixels; diffuse uses rt_restir_diffuse_radius");
		rt_restir_permutation = gEngine.Cvar_Get("rt_restir_permutation", "0", FCVAR_GLCONFIG, "Enable XOR-3 donor permutation for all ReSTIR reservoir channels");
		rt_restir_poisson_temporal = gEngine.Cvar_Get("rt_restir_poisson_temporal", "1", FCVAR_GLCONFIG, "Vary spatial Poisson rotation across frames; 0 keeps a stable per-pixel angle");
		rt_restir_spatial_fast_bilateral = gEngine.Cvar_Get("rt_restir_spatial_fast_bilateral", "1", FCVAR_GLCONFIG, "Post-spatial 5x5 bilateral filter using packed surface gates");
		rt_restir_spatial_fast_firefly_sigma = gEngine.Cvar_Get("rt_restir_spatial_fast_firefly_sigma", "1", FCVAR_GLCONFIG, "Fast firefly upper limit: outer-ring mean plus this many sigma; 0 clamps to mean");
		rt_restir_spatial_fast = gEngine.Cvar_Get("rt_restir_spatial_fast", "1", FCVAR_GLCONFIG, "Use packed spatial reconstruction for ReSTIR and reflections");
		rt_restir_spatial = gEngine.Cvar_Get("rt_restir_spatial", "1", FCVAR_GLCONFIG, "Reconstruct ReSTIR LTC lobes spatially; 0 restores raw material-shaded ReSTIR");
		rt_restir_candidates = gEngine.Cvar_Get("rt_restir_candidates", "16", FCVAR_GLCONFIG, "Fresh stochastic light proposals per direct reservoir update (0 to 65535); 0 reuses history only");
		rt_restir_temporal_reset_threshold = gEngine.Cvar_Get("rt_restir_temporal_reset_threshold", "0.5", FCVAR_GLCONFIG, "Remap spatial confidence [threshold,1] to temporal trust [0,1]; below threshold resets radiance history (0 to 1)");
		rt_restir_temporal = gEngine.Cvar_Get("rt_restir_temporal", "1", FCVAR_GLCONFIG, "Accumulate spatial ReSTIR radiance using paired unshadowed LTC relighting confidence");
		rt_restir_diffuse_radius = gEngine.Cvar_Get("rt_restir_diffuse_radius", "12", FCVAR_GLCONFIG, "Direct diffuse lobe Poisson radius in pixels");
		rt_restir_specular_radius_scale = gEngine.Cvar_Get("rt_restir_specular_radius_scale", "1", FCVAR_GLCONFIG, "Scale the reflection reconstruction radius for direct specular lobes");
	} else {
		rt_enable = gEngine.Cvar_Get( "rt_enable", "0", FCVAR_READ_ONLY, "DISABLED: Ray tracing is not supported by your hardware/drivers" );
	}
}

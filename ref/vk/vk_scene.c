#include "vk_scene.h"
#include "vk_brush.h"
#include "vk_studio.h"
#include "vk_lightmap.h"
#include "vk_const.h"
#include "vk_render.h"
#include "vk_geometry.h"
#include "vk_studio.h"
#include "vk_common.h"
#include "vk_core.h"
#include "vk_sprite.h"
#include "vk_beams.h"
#include "r_decals.h"
#include "vk_light.h"
#include "vk_rtx.h"
#include "r_textures.h"
#include "vk_cvar.h"
#include "vk_fog.h"
#include "vk_renderstate.h"
#include "vk_materials.h"
#include "camera.h"
#include "vk_mapents.h"
#include "std/profiler.h"
#include "vk_entity_data.h"
#include "vk_logs.h"

#include "ref_params.h"
#include "entity_types.h"
#include "eiface.h"
#include "pmove.h"
#include "xash3d_mathlib.h"

#include <stdlib.h> // qsort
#include <memory.h>

#define LOG_MODULE misc

#define PROFILER_SCOPES(X) \
	X(scene_render, "VK_SceneRender"); \
	X(draw_viewmodel, "draw viewmodel"); \
	X(draw_worldbrush, "draw worldbrush"); \
	X(draw_opaques, "draw opaque entities"); \
	X(draw_opaque_beams, "draw opaque beams"); \
	X(draw_translucent, "draw translucent entities"); \
	X(draw_transparent_beams, "draw transparent beams"); \

#define SCOPE_DECLARE(scope, name) APROF_SCOPE_DECLARE(scope)
PROFILER_SCOPES(SCOPE_DECLARE)
#undef SCOPE_DECLARE

typedef struct vk_trans_entity_s {
	struct cl_entity_s *entity;
	int render_mode;
} vk_trans_entity_t;

typedef struct draw_list_s {
	struct cl_entity_s	*solid_entities[MAX_SCENE_ENTITIES];	// opaque moving or alpha brushes
	vk_trans_entity_t trans_entities[MAX_SCENE_ENTITIES];	// translucent brushes or studio models kek
	struct cl_entity_s	*beam_entities[MAX_SCENE_ENTITIES];
	uint		num_solid_entities;
	uint		num_trans_entities;
	uint		num_beam_entities;
} draw_list_t;

static struct {
	draw_list_t	draw_stack[MAX_SCENE_STACK];
	int		draw_stack_pos;
	draw_list_t	*draw_list;
} g_lists;

static void preloadModels( void ) {
	const int num_models = gp_cl->nummodels;

	// Load all models at once
	DEBUG( "Num models: %d:", num_models );
	for( int i = 0; i < num_models; i++ )
	{
		model_t	*m;
		if(( m = gp_cl->models[i + 1]) == NULL )
			continue;

		const qboolean is_worldmodel = i == 0;

		DEBUG( "  %d: name=%s, type=%d, submodels=%d, nodes=%d, surfaces=%d, nummodelsurfaces=%d", i, m->name, m->type, m->numsubmodels, m->numnodes, m->numsurfaces, m->nummodelsurfaces);

		R_VkMaterialsLoadForModel(m);

		switch (m->type) {
			case mod_brush:
				if (!R_BrushModelLoad(m, is_worldmodel))
					gEngine.Host_Error( "Couldn't load brush model %s\n", m->name );
				break;

			case mod_studio:
				if (!R_StudioModelPreload(m))
					gEngine.Host_Error( "Couldn't preload studio model %s\n", m->name );
				break;

			default:
				break;
		}
	}
}

static void loadMap(const model_t* const map, qboolean force_reload) {
	VK_EntityDataClear();

	// Depends on VK_EntityDataClear()
	R_StudioCacheClear();
	R_GeometryBuffer_MapClear();

	VK_ClearLightmap();

	// This is to ensure that we have computed lightstyles properly
	VK_RunLightStyles((lightstyle_t *)ENGINE_GET_PARM( PARM_GET_LIGHTSTYLES_PTR ));

	if (vk_core.rtx)
		VK_RayNewMapBegin();

	RT_LightsNewMap(map);

	// TODO doesn't really need to exist: sprite instance models are static
	R_SpriteNewMapFIXME();

	// Load light entities and patch data prior to loading map brush model
	XVK_ParseMapEntities();

	// Load PBR materials (depends on wadlist from parsed map entities)
	R_VkMaterialsReload();

	// Parse patch data
	// Depends on loaded materials. Must preceed loading brush models.
	XVK_ParseMapPatches();

	RT_LightsLoadBegin(map);
	preloadModels();
	// Marks all loaded lights as static. Should happen after preloadModels(), where brush models are loaded.
	RT_LightsLoadEnd();

	// Can only do after preloadModels(), as we need to know whether there are SURF_DRAWSKY
	R_TextureSetupSky( MOVEVARS->skyName, force_reload );

	// TODO should we do something like R_BrushEndLoad?
	VK_UploadLightmap();
}

static void reloadPatches( void ) {
	INFO("Reloading patches and materials");

	// FIXME R_VkStagingFlushSync();

	XVK_CHECK(vkDeviceWaitIdle( vk_core.device ));

	R_BrushModelDestroyAll();

	const model_t *const map = WORLDMODEL;
	const qboolean force_reload = true;
	loadMap(map, force_reload);
}

cl_entity_t* R_GetEntityByIndex(int index)
{
	if (index > 0 && index < globals.max_entities)
		return globals.entities + index;

	return NULL;
}

model_t* R_ModelHandle(int index)
{
	if (index > 0 && index < gp_cl->nummodels)
		return gp_cl->models[index];

	return NULL;
}

void R_InitModelsPolys ( void )
{
	// copypaste from GL_BuildLightmaps
	int	i, j = 0;
	model_t	*m;

	for( i = 0; i < gp_cl->nummodels; i++ )
	{
		if(( m = R_ModelHandle( i + 1 )) == NULL )
			continue;

		if( m->name[0] == '*' || m->type != mod_brush )
			continue;

		for( j = 0; j < m->numsurfaces; j++ )
		{
			// clearing all decal chains
			m->surfaces[j].pdecals = NULL;
			m->surfaces[j].visframe = 0;

			//GL_CreateSurfaceLightmap( m->surfaces + j, m ); // TODO: it is really needed?

			if( m->surfaces[j].flags & SURF_DRAWTURB )
				continue;

			R_BuildPolygonFromSurface( m, m->surfaces + j );
		}
	}
}

void VK_SceneInit( void )
{
	PROFILER_SCOPES(APROF_SCOPE_INIT);

	g_lists.draw_list = g_lists.draw_stack;
	g_lists.draw_stack_pos = 0;

	if (vk_core.rtx) {
		gEngine.Cmd_AddCommand("rt_debug_reload_patches", reloadPatches, "Reload patched entities, lights and extra PBR materials");
	}
}

#define R_ModelOpaque( rm )	( rm == kRenderNormal )
static int R_FIXME_GetEntityRenderMode( cl_entity_t *ent )
{
	//int		i, opaque, trans;
	//mstudiotexture_t	*ptexture;
	model_t		*model;
	//studiohdr_t	*phdr;

	/* TODO
	if( ent->player ) // check it for real playermodel
		model = R_StudioSetupPlayerModel( ent->curstate.number - 1 );
	else */ model = ent->model;

	if( R_ModelOpaque( ent->curstate.rendermode ))
	{
		if(( model && model->type == mod_brush ) && FBitSet( model->flags, MODEL_TRANSPARENT ))
			return kRenderTransAlpha;
	}

	/* TODO studio models hack
	ptexture = (mstudiotexture_t *)((byte *)phdr + phdr->textureindex);

	for( opaque = trans = i = 0; i < phdr->numtextures; i++, ptexture++ )
	{
		// ignore chrome & additive it's just a specular-like effect
		if( FBitSet( ptexture->flags, STUDIO_NF_ADDITIVE ) && !FBitSet( ptexture->flags, STUDIO_NF_CHROME ))
			trans++;
		else opaque++;
	}

	// if model is more additive than opaque
	if( trans > opaque )
		return kRenderTransAdd;
	*/
	return ent->curstate.rendermode;
}

void R_SceneMapDestroy( void ) {
	// Make sure no rendering is happening
	XVK_CHECK(vkDeviceWaitIdle( vk_core.device ));

	R_BrushModelDestroyAll();
}

static void R_ClearModelDecalChains( void )
{
	int i, j;
	model_t *m;

	for( i = 0; i < gp_cl->nummodels; i++ )
	{
		if(( m = R_ModelHandle( i + 1 )) == NULL )
			continue;

		if( m->name[0] == '*' || m->type != mod_brush )
			continue;

		for( j = 0; j < m->numsurfaces; j++ )
			m->surfaces[j].pdecals = NULL;
	}
}

// tell the renderer what new map is started
void R_NewMap( void ) {
	memset( &g_fog, 0, sizeof( g_fog ));
	const model_t *const map = WORLDMODEL;

	// Existence of cache.data for the world means that we've already have loaded this map
	// and this R_NewMap call is from within loading of a saved game.
	const qboolean is_save_load = !!map->cache.data;

	INFO( "R_NewMap(%s) is_save_load=%d", map->name, is_save_load );

	// New map causes entites to be reallocated regardless of whether it was save-load.
	// This realloc invalidates all previous entity data and pointers.
	// Make sure that EntityData doesn't accidentally reference old pointers.
	VK_EntityDataClear();

	R_ClearDecals();
	R_ClearModelDecalChains();

	RT_FrameDiscontinuity();

	// Skip clearing already loaded data if the map hasn't changed.
	if (is_save_load) {
		// Map and patch volumes are already loaded, but runtime fog must not survive a load.
		VK_RayClearTestFogVolume();
		return;
	}

	// Make sure that we're not rendering anything before starting to mess with GPU objects
	XVK_CHECK(vkDeviceWaitIdle(vk_core.device));
	const qboolean force_reload = false;
	loadMap(map, force_reload);

	R_StudioResetPlayerModels();

	R_InitModelsPolys();
}

qboolean R_AddEntity( struct cl_entity_s *clent, int type )
{
	/* if( !r_drawentities->value ) */
	/* 	return false; // not allow to drawing */
	int render_mode;

	if( FBitSet( clent->curstate.effects, EF_NODRAW ))
		return false; // done

	// Beams are handled separately via beam_entities list
	if( type == ET_BEAM )
	{
		if( g_lists.draw_list->num_beam_entities >= ARRAYSIZE(g_lists.draw_list->beam_entities) )
		{
			gEngine.Con_Printf( S_ERROR "Too many beams %d!\n", g_lists.draw_list->num_beam_entities );
			return false;
		}

		g_lists.draw_list->beam_entities[g_lists.draw_list->num_beam_entities] = clent;
		g_lists.draw_list->num_beam_entities++;
		return true;
	}

	if( !clent || !clent->model )
		return false; // if set to invisible, skip

	render_mode = R_FIXME_GetEntityRenderMode( clent );

	/* TODO
	if( !R_ModelOpaque( clent->curstate.rendermode ) && CL_FxBlend( clent ) <= 0 )
		return true; // invisible

	switch( type )
	{
	case ET_FRAGMENTED:
		r_stats.c_client_ents++;
		break;
	case ET_TEMPENTITY:
		r_stats.c_active_tents_count++;
		break;
	default: break;
	}
	*/

	if( render_mode == kRenderNormal )
	{
		if( g_lists.draw_list->num_solid_entities >= ARRAYSIZE(g_lists.draw_list->solid_entities) )
			return false;

		g_lists.draw_list->solid_entities[g_lists.draw_list->num_solid_entities] = clent;
		g_lists.draw_list->num_solid_entities++;
	}
	else
	{
		if( g_lists.draw_list->num_trans_entities >= ARRAYSIZE(g_lists.draw_list->trans_entities) )
			return false;

		g_lists.draw_list->trans_entities[g_lists.draw_list->num_trans_entities] = (vk_trans_entity_t){ clent, render_mode };
		g_lists.draw_list->num_trans_entities++;
	}

	return true;
}

void R_ProcessEntData( qboolean allocate, cl_entity_t *entities, unsigned int max_entities )
{
	if( !allocate )
	{
		g_lists.draw_list->num_solid_entities = 0;
		g_lists.draw_list->num_trans_entities = 0;
		g_lists.draw_list->num_beam_entities = 0;
	}

	{
		globals.max_entities = max_entities;
		globals.entities = entities;
	}

	if( gEngine.drawFuncs->R_ProcessEntData )
		gEngine.drawFuncs->R_ProcessEntData( allocate );
}

void R_ClearScreen( void )
{
	g_lists.draw_list->num_solid_entities = 0;
	g_lists.draw_list->num_trans_entities = 0;
	g_lists.draw_list->num_beam_entities = 0;

	// clear the scene befor start new frame
	if( gEngine.drawFuncs->R_ClearScene != NULL )
		gEngine.drawFuncs->R_ClearScene();

}

void R_PushScene( void )
{
	if( ++g_lists.draw_stack_pos >= MAX_SCENE_STACK )
		gEngine.Host_Error( "draw stack overflow\n" );
	g_lists.draw_list = &g_lists.draw_stack[g_lists.draw_stack_pos];
}

void R_PopScene( void )
{
	if( --g_lists.draw_stack_pos < 0 )
		gEngine.Host_Error( "draw stack underflow\n" );
	g_lists.draw_list = &g_lists.draw_stack[g_lists.draw_stack_pos];
}

// clear the render entities before each frame
void R_ClearScene( void )
{
	g_lists.draw_list->num_solid_entities = 0;
	g_lists.draw_list->num_trans_entities = 0;
	g_lists.draw_list->num_beam_entities = 0;
}


void R_RenderScene( void )
{
	PRINT_NOT_IMPLEMENTED();
}

static void R_RotateForEntity( matrix4x4 out, const cl_entity_t *e )
{
	float	scale = 1.0f;

	// TODO we should be able to remove this, as worldmodel is draw in a separate code path
	if( e == globals.entities )
	{
		Matrix4x4_LoadIdentity(out);
		return;
	}

	if( e->model->type != mod_brush && e->curstate.scale > 0.0f )
		scale = e->curstate.scale;

	Matrix4x4_CreateFromEntity( out, e->angles, e->origin, scale );
}

// FIXME find a better place for this function
static int R_RankForRenderMode( int rendermode )
{
	switch( rendermode )
	{
	case kRenderTransTexture:
		return 1;	// draw second
	case kRenderTransAdd:
		return 2;	// draw third
	case kRenderGlow:
		return 3;	// must be last!
	}
	return 0;
}

/*
===============
R_TransEntityCompare

Sorting translucent entities by rendermode then by distance

FIXME find a better place for this function
===============
*/
static int R_TransEntityCompare( const void *a, const void *b)
{
	vk_trans_entity_t *tent1, *tent2;
	cl_entity_t	*ent1, *ent2;
	vec3_t		vecLen, org;
	float		dist1, dist2;
	int		rendermode1;
	int		rendermode2;

	tent1 = (vk_trans_entity_t*)a;
	tent2 = (vk_trans_entity_t*)b;

	ent1 = tent1->entity;
	ent2 = tent2->entity;

	rendermode1 = tent1->render_mode;
	rendermode2 = tent2->render_mode;

	// sort by distance
	if( ent1->model->type != mod_brush || rendermode1 != kRenderTransAlpha )
	{
		VectorAverage( ent1->model->mins, ent1->model->maxs, org );
		VectorAdd( ent1->origin, org, org );
		VectorSubtract( g_camera.vieworg, org, vecLen );
		dist1 = DotProduct( vecLen, vecLen );
	}
	else dist1 = 1000000000;

	if( ent2->model->type != mod_brush || rendermode2 != kRenderTransAlpha )
	{
		VectorAverage( ent2->model->mins, ent2->model->maxs, org );
		VectorAdd( ent2->origin, org, org );
		VectorSubtract( g_camera.vieworg, org, vecLen );
		dist2 = DotProduct( vecLen, vecLen );
	}
	else dist2 = 1000000000;

	if( dist1 > dist2 )
		return -1;
	if( dist1 < dist2 )
		return 1;

	// then sort by rendermode
	if( R_RankForRenderMode( rendermode1 ) > R_RankForRenderMode( rendermode2 ))
		return 1;
	if( R_RankForRenderMode( rendermode1 ) < R_RankForRenderMode( rendermode2 ))
		return -1;

	return 0;
}

// FIXME where should this function be
#define RP_NORMALPASS() true // FIXME ???
int CL_FxBlend( cl_entity_t *e ) // FIXME do R_SetupFrustum: , vec3_t vforward )
{
	int	blend = 0;
	float	offset, dist;
	vec3_t	tmp;

	offset = ((int)e->index ) * 363.0f; // Use ent index to de-sync these fx

	switch( e->curstate.renderfx )
	{
	case kRenderFxPulseSlowWide:
		blend = e->curstate.renderamt + 0x40 * sin( gp_cl->time * 2 + offset );
		break;
	case kRenderFxPulseFastWide:
		blend = e->curstate.renderamt + 0x40 * sin( gp_cl->time * 8 + offset );
		break;
	case kRenderFxPulseSlow:
		blend = e->curstate.renderamt + 0x10 * sin( gp_cl->time * 2 + offset );
		break;
	case kRenderFxPulseFast:
		blend = e->curstate.renderamt + 0x10 * sin( gp_cl->time * 8 + offset );
		break;
	case kRenderFxFadeSlow:
		if( RP_NORMALPASS( ))
		{
			if( e->curstate.renderamt > 0 )
				e->curstate.renderamt -= 1;
			else e->curstate.renderamt = 0;
		}
		blend = e->curstate.renderamt;
		break;
	case kRenderFxFadeFast:
		if( RP_NORMALPASS( ))
		{
			if( e->curstate.renderamt > 3 )
				e->curstate.renderamt -= 4;
			else e->curstate.renderamt = 0;
		}
		blend = e->curstate.renderamt;
		break;
	case kRenderFxSolidSlow:
		if( RP_NORMALPASS( ))
		{
			if( e->curstate.renderamt < 255 )
				e->curstate.renderamt += 1;
			else e->curstate.renderamt = 255;
		}
		blend = e->curstate.renderamt;
		break;
	case kRenderFxSolidFast:
		if( RP_NORMALPASS( ))
		{
			if( e->curstate.renderamt < 252 )
				e->curstate.renderamt += 4;
			else e->curstate.renderamt = 255;
		}
		blend = e->curstate.renderamt;
		break;
	case kRenderFxStrobeSlow:
		blend = 20 * sin( gp_cl->time * 4 + offset );
		if( blend < 0 ) blend = 0;
		else blend = e->curstate.renderamt;
		break;
	case kRenderFxStrobeFast:
		blend = 20 * sin( gp_cl->time * 16 + offset );
		if( blend < 0 ) blend = 0;
		else blend = e->curstate.renderamt;
		break;
	case kRenderFxStrobeFaster:
		blend = 20 * sin( gp_cl->time * 36 + offset );
		if( blend < 0 ) blend = 0;
		else blend = e->curstate.renderamt;
		break;
	case kRenderFxFlickerSlow:
		blend = 20 * (sin( gp_cl->time * 2 ) + sin( gp_cl->time * 17 + offset ));
		if( blend < 0 ) blend = 0;
		else blend = e->curstate.renderamt;
		break;
	case kRenderFxFlickerFast:
		blend = 20 * (sin( gp_cl->time * 16 ) + sin( gp_cl->time * 23 + offset ));
		if( blend < 0 ) blend = 0;
		else blend = e->curstate.renderamt;
		break;
	case kRenderFxHologram:
	case kRenderFxDistort:
		VectorCopy( e->origin, tmp );
		VectorSubtract( tmp, g_camera.vieworg, tmp );
		dist = DotProduct( tmp, g_camera.vforward );

		// turn off distance fade
		if( e->curstate.renderfx == kRenderFxDistort )
			dist = 1;

		if( dist <= 0 )
		{
			blend = 0;
		}
		else
		{
			e->curstate.renderamt = 180;
			if( dist <= 100 ) blend = e->curstate.renderamt;
			else blend = (int) ((1.0f - ( dist - 100 ) * ( 1.0f / 400.0f )) * e->curstate.renderamt );
			blend += gEngine.COM_RandomLong( -32, 31 );
		}
		break;
	default:
		blend = e->curstate.renderamt;
		break;
	}

	blend = bound( 0, blend, 255 );

	return blend;
}

static void Matrix4x4_SetOrigin( matrix4x4 out, float x, float y, float z )
{
	out[0][3] = x;
	out[1][3] = y;
	out[2][3] = z;
}

static void drawEntity( cl_entity_t *ent, int render_mode )
{
	const model_t *mod = ent->model;
	matrix4x4 model;

	if (!mod)
		return;

	// handle studiomodels with custom rendermodes on texture
	const float blend = render_mode == kRenderNormal ? 1.f : CL_FxBlend( ent ) / 255.0f;

	// TODO ref_gl does this earlier (when adding entity), can we too?
	if( blend <= 0.0f && !(mod->type == mod_brush && R_BrushModelHasRefraction(mod)) )
		return;

	switch (mod->type)
	{
		case mod_brush:
			R_RotateForEntity( model, ent );

			// If this is potentially a func_any model
			if (ent->model->name[0] == '*') {
				for (int i = 0; i < g_map_entities.func_any_count; ++i) {
					xvk_mapent_func_any_t *const fw = g_map_entities.func_any + i;
					if (Q_strcmp(ent->model->name, fw->model) == 0 && fw->origin_patched) {
						/* DEBUG("ent->index=%d (%s) mapent:%d off=%f %f %f", */
						/* 		ent->index, ent->model->name, fw->entity_index, */
						/* 		fw->origin[0], fw->origin[1], fw->origin[2]); */
						Matrix3x4_LoadIdentity(model);
						Matrix4x4_SetOrigin(model, fw->origin[0], fw->origin[1], fw->origin[2]);
						break;
					}
				}
			}

			R_BrushModelDraw( ent, render_mode, blend, model );
			break;

		case mod_studio:
			// TODO R_RotateForEntity ?
			VK_StudioDrawModel( ent, render_mode, blend );
			break;

		case mod_sprite:
			R_VkSpriteDrawModel( ent, blend );
			break;

		case mod_alias:
		case mod_bad:
			PRINT_NOT_IMPLEMENTED();
			break;
	}
}

static float g_frametime = 0;

void VK_SceneRender( const ref_viewpass_t *rvp ) {
	APROF_SCOPE_BEGIN_EARLY(scene_render);
	const cl_entity_t* const local_player = globals.entities + gp_cl->playernum + 1;

	g_frametime = /*FIXME VK RP_NORMALPASS( )) ? */
	gp_cl->time - gp_cl->oldtime
	/* FIXME VK : 0.f */;

	VK_RenderSetupCamera( rvp );
	R_CheckFog( rvp );

	if( !CVAR_TO_BOOL( rt_enable ))
	{
		VK_UpdateLightmapsIfNeeded();
	}
	R_AllowFog( true );

	VK_RenderDebugLabelBegin( "opaque" );

	// Draw view model
	{
		APROF_SCOPE_BEGIN(draw_viewmodel);
		R_RunViewmodelEvents();
		R_DrawViewModel();
		APROF_SCOPE_END(draw_viewmodel);
	}

	// Draw world brush
	{
		APROF_SCOPE_BEGIN(draw_worldbrush);
		cl_entity_t *world = globals.entities + 0;
		if( world && world->model )
		{
			const float blend = 1.f;
			R_BrushModelDraw( world, kRenderNormal, blend, NULL );
		}
		APROF_SCOPE_END(draw_worldbrush);
	}

	{
		// Draw flashlight for local player
		if( FBitSet( local_player->curstate.effects, EF_DIMLIGHT )) {
			RT_LightAddFlashlight(local_player, true);
		}
	}

	APROF_SCOPE_BEGIN(draw_opaques);
	// Draw opaque entities
	for (int i = 0; i < g_lists.draw_list->num_solid_entities; ++i)
	{
		cl_entity_t *ent = g_lists.draw_list->solid_entities[i];
		drawEntity(ent, kRenderNormal);

		// Draw flashlight for other players
		if( FBitSet( ent->curstate.effects, EF_DIMLIGHT ) && ent != local_player) {
			RT_LightAddFlashlight(ent, false);
		}
	}
	APROF_SCOPE_END(draw_opaques);
	R_DecalsFlush();

	// Draw opaque beams
	APROF_SCOPE_BEGIN(draw_opaque_beams);
	gEngine.CL_DrawEFX( g_frametime, false );
	APROF_SCOPE_END(draw_opaque_beams);

	VK_RenderDebugLabelEnd();

	VK_RenderDebugLabelBegin( "tranparent" );

	{
		APROF_SCOPE_BEGIN(draw_translucent);
		// sort translucents entities by rendermode and distance
		qsort( g_lists.draw_list->trans_entities, g_lists.draw_list->num_trans_entities, sizeof( vk_trans_entity_t ), R_TransEntityCompare );

		// Draw transparent ents
		for (int i = 0; i < g_lists.draw_list->num_trans_entities; ++i)
		{
			const vk_trans_entity_t *ent = g_lists.draw_list->trans_entities + i;
			drawEntity(ent->entity, ent->render_mode);
		}
		APROF_SCOPE_END(draw_translucent);
	}
	R_DecalsFlush();

	// Draw transparent beams
	APROF_SCOPE_BEGIN(draw_transparent_beams);
	gEngine.CL_DrawEFX( g_frametime, true );
	APROF_SCOPE_END(draw_transparent_beams);

	VK_RenderDebugLabelEnd();

	if (r_infotool->value > 0)
		XVK_CameraDebugPrintCenterEntity();

	APROF_SCOPE_END(scene_render);
}

void CL_DrawBeams( int fTrans, BEAM *active_beams )
{
	BEAM	*pBeam;
	int	i, flags;

	// FIXME VK pglDepthMask( fTrans ? GL_FALSE : GL_TRUE );

	// server beams don't allocate beam chains
	// all params are stored in cl_entity_t
	for( i = 0; i < g_lists.draw_list->num_beam_entities; i++ )
	{
		cl_entity_t *currentbeam = g_lists.draw_list->beam_entities[i];
		flags = currentbeam->curstate.rendermode & 0xF0;

		if( fTrans && FBitSet( flags, FBEAM_SOLID ))
			continue;

		if( !fTrans && !FBitSet( flags, FBEAM_SOLID ))
			continue;

		R_BeamDrawCustomEntity( currentbeam, g_frametime );
		// FIXME VK r_stats.c_view_beams_count++;
	}

	// draw temporary entity beams
	for( pBeam = active_beams; pBeam; pBeam = pBeam->next )
	{
		if( fTrans && FBitSet( pBeam->flags, FBEAM_SOLID ))
			continue;

		if( !fTrans && !FBitSet( pBeam->flags, FBEAM_SOLID ))
			continue;

		R_BeamDraw( pBeam, g_frametime );
	}
}

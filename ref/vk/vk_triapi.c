#include "vk_triapi.h"
#include "vk_geometry.h"
#include "vk_render.h"
#include "vk_sprite.h" // R_GetSpriteTexture
#include "vk_logs.h"

#include "xash3d_mathlib.h"

#define MAX_TRIAPI_VERTICES 1024
#define MAX_TRIAPI_INDICES 4096

static struct {
	vk_vertex_t vertices[MAX_TRIAPI_VERTICES];
	uint16_t indices[MAX_TRIAPI_INDICES];

	int num_vertices;
	int primitive_mode;
	int texture_index;
	int lightmap_index;

	vk_render_type_e render_type;

	qboolean initialized;
} g_triapi = {0};

void TriSetTexture( int texture_index ) {
	 g_triapi.texture_index = texture_index;
}

void TriSetLightmap( int lightmap_index ) {
	 g_triapi.lightmap_index = lightmap_index;
}

int TriSpriteTexture( model_t *pSpriteModel, int frame )
{
	int	gl_texturenum;

	if(( gl_texturenum = R_GetSpriteTexture( pSpriteModel, frame )) <= 0 )
		return 0;

	TriSetTexture( gl_texturenum );

	return 1;
}

void TriRenderMode( int render_mode ) {
	switch( render_mode )
	{
	case kRenderTransAlpha:
		g_triapi.render_type = kVkRenderType_A_1mA_R;
		break;
	case kRenderTransColor:
	case kRenderTransTexture:
		g_triapi.render_type = kVkRenderType_A_1mA_RW;
		break;
	case kRenderGlow:
	case kRenderTransAdd:
		g_triapi.render_type = kVkRenderType_A_1_R;
		break;
	case kRenderNormal:
	default:
		g_triapi.render_type = kVkRenderTypeSolid;
		break;
	}
}

void TriRenderType( int render_type ) {
	ASSERT(render_type >= 0 && render_type < kVkRenderType_COUNT);

	g_triapi.render_type = render_type;
}

void TriBegin( int primitive_mode ) {
	ASSERT(!g_triapi.primitive_mode);

	switch(primitive_mode) {
		case TRI_TRIANGLES: break;
		case TRI_TRIANGLE_STRIP: break;
		case TRI_QUADS: break;
		case TRI_POLYGON: break;
		default:
			gEngine.Con_Printf(S_ERROR "TriBegin: unsupported primitive_mode %d\n", primitive_mode);
			return;
	}

	vk_vertex_t *const ve = g_triapi.vertices + 0;
	if (g_triapi.num_vertices > 1)
		*ve = g_triapi.vertices[g_triapi.num_vertices-1];

	if (!g_triapi.initialized) {
		Vector4Set(ve->color, 255, 255, 255, 255);
		ve->tangent[3] = 1.f;
		g_triapi.initialized = true;
	}

	g_triapi.primitive_mode = primitive_mode + 1;
	g_triapi.num_vertices = 0;
}

static int genTrianglesIndices(void) {
	int num_indices = 0;
	uint16_t *const dst_idx = g_triapi.indices;
	const int num_vertices = g_triapi.num_vertices - (g_triapi.num_vertices % 3);

	for (int i = 0; i < num_vertices; i += 3) {
		if (num_indices > MAX_TRIAPI_INDICES - 3) {
			gEngine.Con_Printf(S_ERROR "Triapi ran out of indices space, max %d (vertices=%d)\n", MAX_TRIAPI_INDICES, g_triapi.num_vertices);
			break;
		}

		dst_idx[num_indices++] = i;
		dst_idx[num_indices++] = i + 1;
		dst_idx[num_indices++] = i + 2;
	}

	return num_indices;
}

static int genQuadsIndices(void) {
	int num_indices = 0;
	uint16_t *const dst_idx = g_triapi.indices;
	for (int i = 0; i < g_triapi.num_vertices - 3; i+=4) {
		if (num_indices > MAX_TRIAPI_INDICES - 6) {
			gEngine.Con_Printf(S_ERROR "Triapi ran out of indices space, max %d (vertices=%d)\n", MAX_TRIAPI_INDICES, g_triapi.num_vertices);
			break;
		}

		dst_idx[num_indices++] = 0 + i;
		dst_idx[num_indices++] = 1 + i;
		dst_idx[num_indices++] = 2 + i;

		dst_idx[num_indices++] = 0 + i;
		dst_idx[num_indices++] = 2 + i;
		dst_idx[num_indices++] = 3 + i;
	}
	return num_indices;
}

static int genTriangleStripIndices(void) {
	int num_indices = 0;
	uint16_t *const dst_idx = g_triapi.indices;
	for (int i = 2; i < g_triapi.num_vertices; ++i) {
		if (num_indices > MAX_TRIAPI_INDICES - 3) {
			gEngine.Con_Printf(S_ERROR "Triapi ran out of indices space, max %d (vertices=%d)\n", MAX_TRIAPI_INDICES, g_triapi.num_vertices);
			break;
		}

		if( i & 1 )
		{
			// draw triangle [n-1 n-2 n]
			dst_idx[num_indices++] = i - 1;
			dst_idx[num_indices++] = i - 2;
			dst_idx[num_indices++] = i;
		}
		else
		{
			// draw triangle [n-2 n-1 n]
			dst_idx[num_indices++] = i - 2;
			dst_idx[num_indices++] = i - 1;
			dst_idx[num_indices++] = i;
		}
	}
	return num_indices;
}

static int genPolygonIndices(void) {
	int num_indices = 0;
	uint16_t *const dst_idx = g_triapi.indices;
	int num_vertices = g_triapi.num_vertices;

	if (num_vertices < 3)
		return 0;

	for (int i = 1; i < num_vertices - 1; ++i) {
		if (num_indices > MAX_TRIAPI_INDICES - 3) {
			gEngine.Con_Printf(S_ERROR "Triapi ran out of indices space, max %d (vertices=%d)\n",
				MAX_TRIAPI_INDICES, g_triapi.num_vertices);
			break;
		}

		// Triangle fan: (0, i, i+1)
		dst_idx[num_indices++] = 0;
		dst_idx[num_indices++] = i;
		dst_idx[num_indices++] = i + 1;
	}

	return num_indices;
}

void TriEnd( void ) {
	if (!g_triapi.primitive_mode)
		return;

	const vk_vertex_t *const v = g_triapi.vertices + g_triapi.num_vertices - 1;
	const vec4_t color = {v->color[0] / 255.f, v->color[1] / 255.f, v->color[2] / 255.f, 1.f};
	TriEndEx( color, "unnamed triapi" );
}

void TriEndEx( const vec4_t color, const char* name ) {
	if (!g_triapi.primitive_mode)
		return;

	int num_indices = 0;
	switch(g_triapi.primitive_mode - 1) {
		case TRI_TRIANGLES: num_indices = genTrianglesIndices(); break;
		case TRI_TRIANGLE_STRIP: num_indices = genTriangleStripIndices(); break;
		case TRI_QUADS: num_indices = genQuadsIndices(); break;
		case TRI_POLYGON: num_indices = genPolygonIndices(); break;
		default:
			gEngine.Con_Printf(S_ERROR "TriEnd: unsupported primitive_mode %d\n", g_triapi.primitive_mode - 1);
			break;
	}

	if (num_indices) {
		R_RenderDrawOnce((r_draw_once_t){
			.name = name,
			.vertices = g_triapi.vertices,
			.indices = g_triapi.indices,
			.vertices_count = g_triapi.num_vertices,
			.indices_count = num_indices,
			.render_type = g_triapi.render_type,
			.material = R_VkMaterialGetForTexture(g_triapi.texture_index),
			.ye_olde_texture = g_triapi.texture_index,
			.lightmap = g_triapi.lightmap_index,
			.emissive = (const vec4_t*)color,
			.color = (const vec4_t*)color,
		});
	}

	g_triapi.num_vertices = 0;
	g_triapi.primitive_mode = 0;
}

void TriTexCoord2f( float u, float v ) {
	vk_vertex_t *const ve = g_triapi.vertices + g_triapi.num_vertices;
	Vector2Set(ve->gl_tc, u, v);
}

void TriLightmapCoord2f( float u, float v ) {
	vk_vertex_t *const ve = g_triapi.vertices + g_triapi.num_vertices;
	Vector2Set(ve->lm_tc, u, v);
}

void TriVertex3fv( const float *v ) {
	TriVertex3f(v[0], v[1], v[2]);
}

void TriVertex3f( float x, float y, float z ) {
	// TODO 2D mode: the REF_API_VERSION 19 contract says R_Set2DOffset must translate
	// everything drawn in 2D mode, including TriAPI. This is not implemented here yet:
	// 2D TriAPI currently goes through TriEndEx -> R_RenderDrawOnce with an identity
	// model matrix into the regular 3D pipeline, i.e. screen-pixel coordinates get
	// multiplied by the perspective projection. Note we have never actually observed a
	// game using TriAPI in 2D mode, so this stays unimplemented until such a use case
	// shows up. When it does, the cleanest fix is to route 2D-mode TriAPI vertices into
	// the g2d overlay pipeline (vk_overlay.c): convert vk_vertex_t -> vertex_2d_t at
	// TriEnd time, batching by texture/blend mode like 2D pics, and add
	// vk_renderstate.offset_2d to x/y there (like the soft renderer does in r_triapi.c).
	if (g_triapi.num_vertices == MAX_TRIAPI_VERTICES - 1) {
		ERROR_THROTTLED(1, "vk TriApi: trying to emit more than %d vertices in one batch\n", MAX_TRIAPI_VERTICES);
		return;
	}

	vk_vertex_t *const ve = g_triapi.vertices + g_triapi.num_vertices;
	VectorSet(ve->pos, x, y, z);

	// Emit vertex preserving previous vertex values
	++g_triapi.num_vertices;
	g_triapi.vertices[g_triapi.num_vertices] = g_triapi.vertices[g_triapi.num_vertices-1];
}

void TriColor4ub_( byte r, byte g, byte b, byte a ) {
	Vector4Set(g_triapi.vertices[g_triapi.num_vertices].color, r, g, b, a);
}

void TriColor4f( float r, float g, float b, float a ) {
	TriColor4ub_(
		clampi32(r*255.f, 0, 255),
		clampi32(g*255.f, 0, 255),
		clampi32(b*255.f, 0, 255),
		clampi32(a*255.f, 0, 255));
}

void TriNormal3fv( const float *v ) {
	TriNormal3f(v[0], v[1], v[2]);
}

void TriNormal3f( float x, float y, float z ) {
	vk_vertex_t *const ve = g_triapi.vertices + g_triapi.num_vertices;
	VectorSet(ve->normal, x, y, z);
}

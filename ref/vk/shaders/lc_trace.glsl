#ifndef LC_TRACE_GLSL
#define LC_TRACE_GLSL

const float LC_TRACE_DISTANCE = 10000.0;

// Cache and screen paths share the alpha-test policy and ray interval.
void lcTraceRay(rayQueryEXT query, vec3 origin, vec3 direction, bool liquid_exits) {
    uint mask = GEOMETRY_BIT_OPAQUE | GEOMETRY_BIT_ALPHA_TEST;

    if (liquid_exits) {
        mask |= GEOMETRY_BIT_REFRACTIVE;
    }
    rayQueryInitializeEXT(query, tlas, gl_RayFlagsCullFrontFacingTrianglesEXT, mask, origin, 0.0, direction,
                          LC_TRACE_DISTANCE);

    while (rayQueryProceedEXT(query)) {
        uint index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false) +
                          rayQueryGetIntersectionGeometryIndexEXT(query, false));
        Material material = getKusok(index).material;

        if (liquid_exits &&
            getModelHeader(rayQueryGetIntersectionInstanceIdEXT(query, false)).mode == MATERIAL_MODE_TRANSLUCENT) {
            // Brush normals point out of the liquid. Its inside is Vulkan front-facing.
            if ((material.surface_flags & SURFACE_FLAG_LIQUID) != 0u) {
                rayQueryConfirmIntersectionEXT(query);
            }
            continue;
        }
        AlphaCandidateGeometry geometry = readCandidateAlphaGeometry(query);
        uint texture_id = material.tex_base_color;
        // Sky uses a sentinel material ID, not an index into textures.
        if (texture_id == TEX_BASE_SKYBOX ||
            textureLod(textures[nonuniformEXT(texture_id)], geometry.uv, 2.0).a >= 0.1) {
            rayQueryConfirmIntersectionEXT(query);
        }
    }
}

void lcTraceRay(rayQueryEXT query, vec3 origin, vec3 direction) {
    lcTraceRay(query, origin, direction, false);
}

#endif

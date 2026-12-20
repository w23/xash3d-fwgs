#ifndef RELIEF_MAPPING_GLSL_INCLUDED
#define RELIEF_MAPPING_GLSL_INCLUDED

const int RELIEF_LINEAR_STEPS = 12;
const int RELIEF_BINARY_STEPS = 4;

// sampleTexture uses explicit ray-cone gradients.
// Decals use the same planar displacement; depth and hit position stay geometric.
#ifdef RAY_QUERY
vec2 reliefMappingUV(rayQueryEXT rq, Material material, Geometry geom, out vec3 decal_position_object) {
#else
vec2 reliefMappingUV(Material material, Geometry geom, out vec3 decal_position_object) {
#endif
    decal_position_object = geom.pos_object;

    if (material.tex_height == 0u || material.height_scale <= 0.0) {
        return geom.uv;
    }

    // Read triangle data only when relief is enabled for this hit.
#ifdef RAY_QUERY
    const uint primitive_index = uint(rayQueryGetIntersectionPrimitiveIndexEXT(rq, true));

    const mat4x3 object_to_world = rayQueryGetIntersectionObjectToWorldEXT(rq, true);
    const vec3 ray_direction = rayQueryGetWorldRayDirectionEXT(rq);
#else
    const uint primitive_index = uint(gl_PrimitiveID);

    const mat4x3 object_to_world = gl_ObjectToWorldEXT;
    const vec3 ray_direction = gl_WorldRayDirectionEXT;
#endif

    const Kusok kusok = getKusok(geom.kusok_index);
    const uint first_index = kusok.index_offset + primitive_index * 3u;
    const uint vi0 = uint(getIndex(first_index)) + kusok.vertex_offset;
    const uint vi1 = uint(getIndex(first_index + 1u)) + kusok.vertex_offset;
    const uint vi2 = uint(getIndex(first_index + 2u)) + kusok.vertex_offset;

    const vec3 p0_object = GET_VERTEX(vi0).pos;
    const vec3 p1_object = GET_VERTEX(vi1).pos;
    const vec3 p2_object = GET_VERTEX(vi2).pos;
    const vec3 p0 = object_to_world * vec4(p0_object, 1.0);
    const vec3 p1 = object_to_world * vec4(p1_object, 1.0);
    const vec3 p2 = object_to_world * vec4(p2_object, 1.0);
    const vec2 uv0 = GET_VERTEX(vi0).gl_tc;
    const vec2 uv1 = GET_VERTEX(vi1).gl_tc;
    const vec2 uv2 = GET_VERTEX(vi2).gl_tc;

    const vec3 e1 = p1 - p0;
    const vec3 e2 = p2 - p0;
    const vec2 duv1 = uv1 - uv0;
    const vec2 duv2 = uv2 - uv0;

    // Orient the virtual height toward the incident side of the triangle.
    vec3 N = geom.normal_geometry;

    if (dot(ray_direction, N) >= 0.0) {
        N = -N;
    }

    const float area = dot(N, cross(e1, e2));
    const float uv_area = duv1.x * duv2.y - duv1.y * duv2.x;

    if (abs(area) <= 1e-10 || abs(uv_area) <= 1e-10) {
        return geom.uv;
    }

    // Convert the world-space layer height to a local UV span along the ray.
    const float ndotray = min(dot(N, ray_direction), -0.05);
    const float ray_weight1 = dot(N, cross(ray_direction, e2));
    const float ray_weight2 = dot(N, cross(e1, ray_direction));
    const vec2 uv_along_ray = duv1 * ray_weight1 + duv2 * ray_weight2;
    vec2 uv_span = uv_along_ray / (area * ndotray) * material.height_scale;

    if (all(equal(uv_span, vec2(0)))) {
        return geom.uv;
    }

    // Bound grazing-angle excursions to one UV tile over the whole virtual layer.
    const float max_uv_span = max(abs(uv_span.x), abs(uv_span.y));

    uv_span /= max(1.0, max_uv_span);

    // Invert the triangle UV mapping so independently projected decals follow POM.
    const vec2 span_weights = vec2(
        uv_span.x * duv2.y - uv_span.y * duv2.x,
        duv1.x * uv_span.y - duv1.y * uv_span.x) / uv_area;
    const vec3 position_span_object =
        (p1_object - p0_object) * span_weights.x +
        (p2_object - p0_object) * span_weights.y;

    // Start on the upper boundary, in front of the geometric surface.
    const vec2 top_uv = geom.uv + uv_span * (1.0 - material.height_center);
    const float top_height = sampleTexture(material.tex_height, top_uv, geom.uv_lods).r;

    if (top_height >= 1.0) {
        decal_position_object += position_span_object * (1.0 - material.height_center);
        return top_uv;
    }

    // Find the first interval that crosses the height field.
    float depth_before = 0.0;
    float depth_after = 1.0;

    for (int i = 1; i <= RELIEF_LINEAR_STEPS; ++i) {
        const float depth = float(i) / float(RELIEF_LINEAR_STEPS);
        const vec2 sample_uv = top_uv - uv_span * depth;
        const float height = sampleTexture(material.tex_height, sample_uv, geom.uv_lods).r;

        if (depth >= 1.0 - height) {
            depth_after = depth;
            break;
        }

        depth_before = depth;
    }

    // Refine the crossing while keeping both ends of the interval.
    for (int i = 0; i < RELIEF_BINARY_STEPS; ++i) {
        const float depth = (depth_before + depth_after) * 0.5;
        const vec2 sample_uv = top_uv - uv_span * depth;
        const float height = sampleTexture(material.tex_height, sample_uv, geom.uv_lods).r;

        if (depth >= 1.0 - height) {
            depth_after = depth;
        } else {
            depth_before = depth;
        }
    }

    decal_position_object += position_span_object * (1.0 - material.height_center - depth_after);
    return top_uv - uv_span * depth_after;
}

#endif

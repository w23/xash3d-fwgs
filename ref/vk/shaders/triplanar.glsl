#ifndef TRIPLANAR_GLSL_INCLUDED
#define TRIPLANAR_GLSL_INCLUDED

// All state is computed from the hit. No brush UVs or extra vertex attributes.
struct TriplanarMapping {
    vec3 weights;
    vec3 normal;
    vec2 uv[3];
    vec4 gradients[3];
    mat3 basis[3];
};

// +Y normal-map slopes follow -V, as in the brush material path.
mat3 triplanarBasis(int axis, vec3 N) {
    float s = N[axis] < 0.0 ? -1.0 : 1.0;
    if (axis == 0) return mat3(vec3(0, s, 0), vec3(0, 0, 1), vec3(s, 0, 0));
    if (axis == 1) return mat3(vec3(0, 0, s), vec3(1, 0, 0), vec3(0, s, 0));
    return mat3(vec3(s, 0, 0), vec3(0, 1, 0), vec3(0, 0, s));
}

vec2 triplanarProject(vec3 p, mat3 basis) {
    return vec2(dot(p, basis[0]), -dot(p, basis[1]));
}

float triplanarHeight(Material material, TriplanarMapping mapping, vec2 spans[3], float depth) {
    float height = 0.0;
    for (int axis = 0; axis < 3; ++axis) {
        if (mapping.weights[axis] > 0.0)
            height += mapping.weights[axis] * sampleTexture(material.tex_height,
                mapping.uv[axis] + spans[axis] * (1.0 - material.height_center - depth),
                mapping.gradients[axis]).r;
    }
    return height;
}

// Evaluate the blended height field at every common ray-march position. Blending
// the final UV offsets/depths of three unrelated hits would not find this surface.
float triplanarReliefDepth(Material material, TriplanarMapping mapping, vec2 spans[3]) {
    if (triplanarHeight(material,mapping,spans,0.0) >= 1.0) return 0.0;
    float before = 0.0, after = 1.0;
    for (int step = 1; step <= 12; ++step) {
        float depth = float(step) / 12.0;
        if (depth >= 1.0 - triplanarHeight(material,mapping,spans,depth)) {
            after = depth;
            break;
        }
        before = depth;
    }
    for (int step = 0; step < 4; ++step) {
        float depth = (before + after) * 0.5;
        if (depth >= 1.0 - triplanarHeight(material,mapping,spans,depth)) after = depth;
        else before = depth;
    }
    return after;
}

TriplanarMapping triplanarMapping(Material material, Geometry geom, vec3 ray_direction, bool relief) {
    TriplanarMapping mapping;
    mapping.normal = normalize(transpose(geom.object_to_world) * geom.normal_shading);
    mapping.weights = pow(abs(mapping.normal), vec3(material.triplanar.z));
    mapping.weights /= dot(mapping.weights, vec3(1));
    // Continuous removal of insignificant projections; no dominant-axis switching.
    mapping.weights = max(mapping.weights - vec3(0.001), vec3(0));
    mapping.weights /= dot(mapping.weights, vec3(1));
    float size = max(material.triplanar.y, 0.001);
    vec3 span = vec3(0);
    if (relief && material.tex_height > 0u && material.height_scale > 0.0) {
        vec3 D = transpose(geom.object_to_world) * ray_direction;
        vec3 N = dot(D, mapping.normal) < 0.0 ? mapping.normal : -mapping.normal;
        // One smooth virtual slab; projection weights are fixed at the initial hit.
        // A triangle-plane denominator would reintroduce brush shading seams.
        span = (D - N * dot(D, N)) / min(dot(D, N), -0.05) * material.height_scale / size;
        span /= max(1.0, max(max(abs(span.x), abs(span.y)), abs(span.z)));
    }
    vec2 spans[3];
    for (int axis = 0; axis < 3; ++axis) {
        mapping.basis[axis] = triplanarBasis(axis, mapping.normal);
        mapping.uv[axis] = triplanarProject(geom.pos_object / size, mapping.basis[axis]);
        mapping.gradients[axis] = vec4(
            triplanarProject(geom.footprint_u_object / size, mapping.basis[axis]),
            triplanarProject(geom.footprint_v_object / size, mapping.basis[axis]));
        spans[axis] = triplanarProject(span, mapping.basis[axis]);
    }
    if (relief && material.tex_height > 0u && material.height_scale > 0.0 && dot(span,span) > 1e-16) {
        float depth = triplanarReliefDepth(material,mapping,spans);
        for (int axis = 0; axis < 3; ++axis)
            mapping.uv[axis] += spans[axis] * (1.0 - material.height_center - depth);
    }
    return mapping;
}

vec4 sampleTriplanar(uint texture_index, TriplanarMapping mapping) {
    vec4 value = vec4(0);
    for (int axis = 0; axis < 3; ++axis) {
        if (mapping.weights[axis] > 0.0)
            value += mapping.weights[axis] * sampleTexture(texture_index, mapping.uv[axis], mapping.gradients[axis]);
    }
    return value;
}

vec3 triplanarNormal(Material material, Geometry geom, TriplanarMapping mapping) {
    if (material.tex_normalmap == 0u || material.normal_scale == 0.0) return geom.normal_shading;
    vec3 result = vec3(0);
    for (int axis = 0; axis < 3; ++axis) {
        if (mapping.weights[axis] <= 0.0) continue;
        // PNG normal maps use the same UNORM decode as the existing material path.
        vec3 sampled = sampleTexture(material.tex_normalmap, mapping.uv[axis], mapping.gradients[axis]).xyz * 2.0 - 1.0;
        sampled /= max(length(sampled), 1e-8);
        vec2 slope = sampled.xy * material.normal_scale;
        float len2 = dot(slope, slope);
        if (len2 > 0.9999) slope *= sqrt(0.9999 / len2);
        vec3 detail = mapping.basis[axis] * vec3(slope, sqrt(max(0.0, 1.0 - dot(slope, slope))));
        vec3 projection_normal = mapping.basis[axis][2];
        vec3 rotation = cross(projection_normal, mapping.normal);
        // Shortest-arc rotation makes a neutral detail map return exactly the smooth normal.
        detail += cross(rotation, detail) + cross(rotation, cross(rotation, detail)) /
            (1.0 + dot(projection_normal, mapping.normal));
        result += mapping.weights[axis] * detail;
    }
    return dot(result,result) > 1e-12 ? normalize(geom.object_to_world * result) : geom.normal_shading;
}

#endif

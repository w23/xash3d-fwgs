#ifndef WATER_CAUSTICS_GLSL
#define WATER_CAUSTICS_GLSL

// KdotJPG's OpenSimplex2S (CC0-1.0): https://github.com/KdotJPG/OpenSimplex2/blob/master/glsl/OpenSimplex2S.glsl
// Permutation polynomial hash by Stefan Gustavson.
vec4 waterCausticPermute(vec4 value) {
    return value * (value * 34.0 + 133.0);
}

vec3 waterCausticGradient(float hash) {
    // Expanded rhombic dodecahedron gradient set.
    vec3 cube = mod(floor(hash / vec3(1.0, 2.0, 4.0)), 2.0) * 2.0 - 1.0;
    vec3 cuboct = cube;

    cuboct[int(hash / 16.0)] = 0.0;
    float type = mod(floor(hash / 8.0), 2.0);
    vec3 rhomb = mix(cube, cuboct + cross(cube, cuboct), type);

    return (cuboct * 1.22474487139 + rhomb) * ((1.0 - 0.042942436724648037 * type) * 3.5946317686139184);
}

// One half of the body-centered cubic lattice. Output is (gradient, value).
vec4 waterCausticNoisePart(vec3 p) {
    vec3 cell = floor(p);
    vec4 local = vec4(p - cell, 2.5);

    // Pick the closer vertex from each pair of opposite cube corners.
    vec3 v1 = cell + floor(dot(local, vec4(0.25)));
    vec3 v2 = cell + vec3(1, 0, 0) + vec3(-1, 1, 1) * floor(dot(local, vec4(-0.25, 0.25, 0.25, 0.35)));
    vec3 v3 = cell + vec3(0, 1, 0) + vec3(1, -1, 1) * floor(dot(local, vec4(0.25, -0.25, 0.25, 0.35)));
    vec3 v4 = cell + vec3(0, 0, 1) + vec3(1, 1, -1) * floor(dot(local, vec4(0.25, 0.25, -0.25, 0.35)));

    vec4 hashes = waterCausticPermute(mod(vec4(v1.x, v2.x, v3.x, v4.x), 289.0));

    hashes = waterCausticPermute(mod(hashes + vec4(v1.y, v2.y, v3.y, v4.y), 289.0));
    hashes = mod(waterCausticPermute(mod(hashes + vec4(v1.z, v2.z, v3.z, v4.z), 289.0)), 48.0);

    vec3 d1 = p - v1;
    vec3 d2 = p - v2;
    vec3 d3 = p - v3;
    vec3 d4 = p - v4;
    vec3 g1 = waterCausticGradient(hashes.x);
    vec3 g2 = waterCausticGradient(hashes.y);
    vec3 g3 = waterCausticGradient(hashes.z);
    vec3 g4 = waterCausticGradient(hashes.w);
    vec4 a = max(0.75 - vec4(dot(d1, d1), dot(d2, d2), dot(d3, d3), dot(d4, d4)), 0.0);
    vec4 a2 = a * a;
    vec4 a4 = a2 * a2;
    vec4 extrapolation = vec4(dot(d1, g1), dot(d2, g2), dot(d3, g3), dot(d4, g4));
    vec3 derivative = mat4x3(g1, g2, g3, g4) * a4 - 8.0 * (mat4x3(d1, d2, d3, d4) * (a2 * a * extrapolation));

    return vec4(derivative, dot(a4, extrapolation));
}

vec4 waterCausticNoise(vec3 p) {
    return waterCausticNoisePart(p) + waterCausticNoisePart(p + 144.5);
}

// Gradient warp inspired by KdotJPG's "Water Corrosion with BCC Noise": https://www.shadertoy.com/view/wlc3zr
float waterCausticProjection(vec2 uv, float phase) {
    const mat3 improve_xy =
        mat3(0.788675134594813, -0.211324865405187, -0.577350269189626, -0.211324865405187, 0.788675134594813,
             -0.577350269189626, 0.577350269189626, 0.577350269189626, 0.577350269189626);

    // The rotation is orthonormal, so the gradient warp can stay in lattice space.
    vec3 p = improve_xy * vec3(uv, 0.0) + phase;
    vec3 warp = waterCausticNoise(p).xyz / 16.0;

    return waterCausticNoise(p - warp).w;
}

float waterCausticFocus(vec3 position, vec3 geometry_normal, float pixel_radius, float time) {
    const float cell_size = 24.0;
    float detail = 1.0 - smoothstep(0.05, 0.25, pixel_radius / cell_size);

    if (detail <= 0.0) {
        return 1.0;
    }

    // The phase moves along the lattice diagonal and wraps at the hash period (289).
    float phase = mod(time, 578.0) * 0.5;
    vec3 p = position / cell_size;

    // Squared weights smoothly fade out near edge-on projections so they can be skipped.
    vec3 weights = max(abs(geometry_normal) - 0.2, 0.0);

    weights *= weights;
    vec3 values = vec3(0.0);

    if (weights.x > 0.0) {
        values.x = waterCausticProjection(p.yz, phase);
    }
    if (weights.y > 0.0) {
        values.y = waterCausticProjection(p.xz, phase);
    }
    if (weights.z > 0.0) {
        values.z = waterCausticProjection(p.xy, phase);
    }

    float pattern = dot(weights, values) / dot(weights, vec3(1.0));

    return 1.0 + detail * clamp(pattern, -1.0, 1.0);
}

vec3 waterCausticIrradiance(ivec2 pix, vec3 geometry_normal) {
    float water_mask = imageLoad(emissive, pix).w;

    if (!(water_mask > 0.0)) {
        return vec3(0);
    }

    vec4 position = imageLoad(position_t, pix);
    float focus = waterCausticFocus(position.xyz, geometry_normal, ubo.ubo.ray_cone_width * position.w, ubo.ubo.time);

    return vec3(water_mask * focus);
}

#endif

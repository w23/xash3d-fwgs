#ifndef VOLUMETRIC_MEDIUM_GLSL
#define VOLUMETRIC_MEDIUM_GLSL

bool volumeBoxInterval(vec3 origin, vec3 direction, float distance, FogVolume v, out vec2 interval) {
    interval = vec2(0.0, distance);
    for (int axis = 0; axis < 3; ++axis) {
        if (abs(direction[axis]) < 1e-8) {
            if (origin[axis] < v.mins_density[axis] || origin[axis] > v.maxs_g[axis]) {
                return false;
            }
        } else {
            vec2 t = (vec2(v.mins_density[axis], v.maxs_g[axis]) - origin[axis]) / direction[axis];

            interval.x = max(interval.x, min(t.x, t.y));
            interval.y = min(interval.y, max(t.x, t.y));
        }
    }
    return interval.y > interval.x && v.mins_density.w > 0.0;
}

float volumeDensityWeight(FogVolume v, vec3 position) {
    vec3 inside = min(position - v.mins_density.xyz, v.maxs_g.xyz - position);
    float edge = min(inside.x, min(inside.y, inside.z));

    if (edge < 0.0) {
        return 0.0;
    }
    if (v.albedo.w <= 0.0) {
        return 1.0;
    }
    return smoothstep(0.0, v.albedo.w, edge);
}

float volumeIntegratedDensity(FogVolume v, vec3 origin, vec3 direction, vec2 interval) {
    float length = interval.y - interval.x;

    if (v.albedo.w <= 0.0) {
        return length;
    }
    // Fixed midpoint quadrature also handles overlapping edge ramps and rays
    // starting inside the volume; constant-density boxes remain exact.
    const int steps = 16;
    float sum = 0.0;

    for (int j = 0; j < steps; ++j) {
        sum += volumeDensityWeight(v, origin + direction * (interval.x + (float(j) + 0.5) * length / float(steps)));
    }
    return length * sum / float(steps);
}

float volumeOpticalDepth(vec3 origin, vec3 direction, float distance, out uint mask) {
    float depth = 0.0;

    mask = 0u;
    for (uint i = 0u; i < ubo.ubo.fog_volume_count; ++i) {
        vec2 interval;

        if (volumeBoxInterval(origin, direction, distance, ubo.ubo.fog_volumes[i], interval)) {
            FogVolume v = ubo.ubo.fog_volumes[i];

            depth += v.mins_density.w * volumeIntegratedDensity(v, origin, direction, interval);
            mask |= 1u << i;
        }
    }
    return depth;
}

float volumeAirTransmission(vec3 origin, vec3 direction, float distance) {
    uint mask;

    return exp(-volumeOpticalDepth(origin, direction, distance, mask));
}

ivec2 volumeResolution() {
    int divisor = int(ubo.ubo.volumetric_divisor);

    return (ubo.ubo.res + divisor - 1) / divisor;
}

// Volume samples now coincide with full-resolution primary pixel centres.
// For divisor 2 this is 1.5, rather than the old independent ray at 1.0.
float volumeSampleOffset() {
    return float(ubo.ubo.volumetric_divisor / 2u) + 0.5;
}

bool volumeEnabled() {
    return ubo.ubo.water_volumetric != 0u || ubo.ubo.fog_volume_count != 0u;
}

// Whole-path signatures must agree before borrowing radiance across a water edge.
float volumeGuideWeight(vec4 a, vec4 b) {
    if (a.z != b.z || a.w != b.w) {
        return 0.0;
    }
    float depth = abs(a.x - b.x) / max(1.0, min(a.x, b.x) * 0.03);

    depth += abs(a.y - b.y) / max(2.0, min(a.y, b.y) * 0.03);
    return exp(-depth);
}
#endif

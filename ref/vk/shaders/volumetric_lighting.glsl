#ifndef VOLUMETRIC_LIGHTING_GLSL
#define VOLUMETRIC_LIGHTING_GLSL

layout(set = 0, binding = 40, std430) readonly buffer VolumeLights { LightsMetadata m; } lights;
layout(set = 0, binding = 41, align = 1) readonly buffer VolumeClusters { LightCluster clusters_[MAX_LIGHT_CLUSTERS]; } light_grid;

const float shadow_offset_fudge = 0.02;
#include "light_common.glsl"

uint volume_seed;

float volumeRandom() {
    volume_seed = pcg(volume_seed);
    return (float(volume_seed >> 8u) + 0.5) / 16777216.0;
}

float volumePhase(float cosine, float g) {
    float d = max(1.0 + g * g - 2.0 * g * cosine, 0.0025);

    return (1.0 - g * g) / (12.56637061436 * d * sqrt(d));
}

vec3 volumeCone(vec3 axis, float angle, vec2 xi) {
    vec3 tangent = normalize(cross(abs(axis.z) < 0.9 ? vec3(0, 0, 1) : vec3(0, 1, 0), axis));
    vec3 bitangent = cross(axis, tangent);
    // Normalized solid-angle distribution. No brightness change with cone size.
    float cosine = mix(1.0, cos(angle), xi.x);
    float sine = sqrt(max(1.0 - cosine * cosine, 0.0));
    float phi = 6.28318530718 * xi.y;

    return normalize(axis * cosine + sine * (tangent * cos(phi) + bitangent * sin(phi)));
}

bool volumeCluster(vec3 position, out uint cluster) {
    ivec3 cell = ivec3(floor(position / LIGHT_GRID_CELL_SIZE)) - lights.m.grid_min_cell;

    cluster = 0u;
    if (any(lessThan(cell, ivec3(0))) || any(greaterThanEqual(cell, lights.m.grid_size))) {
        return false;
    }
    cluster = uint(cell.x + cell.y * lights.m.grid_size.x + cell.z * lights.m.grid_size.x * lights.m.grid_size.y);
    return cluster < MAX_LIGHT_CLUSTERS;
}

// First opaque occluder or liquid boundary. Glass follows the existing direct-light
// shadow convention; alpha-tested fences are checked separately over this segment.
bool volumeWaterBoundary(vec3 position, vec3 direction, float maximum, out float distance, out bool liquid) {
    rayQueryEXT query;
    rayQueryInitializeEXT(query, tlas, 0u, GEOMETRY_BIT_CASTS_SHADOW | GEOMETRY_BIT_REFRACTIVE, position, 0.01,
                          direction, max(maximum - 0.02, 0.011));
    while (rayQueryProceedEXT(query)) {
        uint index = rayQueryGetIntersectionInstanceCustomIndexEXT(query, false) +
                     rayQueryGetIntersectionGeometryIndexEXT(query, false);
        if ((getKusok(index).material.surface_flags & SURFACE_FLAG_LIQUID) != 0u) {
            rayQueryConfirmIntersectionEXT(query);
        }
    }
    liquid = false;
    distance = maximum;
    if (rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionTriangleEXT) {
        return false;
    }
    distance = rayQueryGetIntersectionTEXT(query, true);
    uint index = rayQueryGetIntersectionInstanceCustomIndexEXT(query, true) +
                 rayQueryGetIntersectionGeometryIndexEXT(query, true);
    liquid = (getKusok(index).material.surface_flags & SURFACE_FLAG_LIQUID) != 0u;
    return true;
}

struct VolumeLightSample {
    vec3 direction;
    vec3 air_direction;
    vec3 value;
    float distance;
    bool environment;
};

vec3 volumeVisibility(VolumeLightSample light, vec3 position, bool water, float water_density) {
    if (!water) {
        bool blocked = light.environment ? shadowedSky(position, light.direction)
                                         : shadowed(position, light.direction, light.distance);
        return vec3(blocked ? 0.0 : volumeAirTransmission(position, light.direction, light.distance));
    }

    float water_distance;
    bool liquid;
    bool hit = volumeWaterBoundary(position, light.direction, light.distance, water_distance, liquid);

    if (shadowTestAlphaMask(position, light.direction, max(water_distance - 0.02, 0.01))) {
        return vec3(0);
    }
    if (hit && !liquid) {
        return vec3(0);
    }
    if (light.environment && (!hit || !liquid)) {
        return vec3(0);
    }

    float transmission = exp(-water_density * water_distance);

    if (hit) {
        vec3 exit_position = position + light.direction * water_distance;
        vec3 outside = light.environment ? light.air_direction : light.direction;
        vec3 start = exit_position + outside * 0.03;
        float remaining = light.environment ? 10000.0 : max(light.distance - water_distance, 0.03);
        bool blocked = light.environment ? shadowedSky(start, outside) : shadowed(start, outside, remaining);

        if (blocked) {
            return vec3(0);
        }
        // Mean Fresnel transmission of the unresolved water interface.
        transmission *= 0.98 * volumeAirTransmission(start, outside, remaining);
    }
    return vec3(transmission);
}

VolumeLightSample volumeLight(uint id, bool polygon, vec3 position, vec3 view_ray, float g, bool water) {
    VolumeLightSample light_sample;

    light_sample.direction = light_sample.air_direction = vec3(0, 0, 1);
    light_sample.value = vec3(0);
    light_sample.distance = 10000.0;
    light_sample.environment = false;
    if (polygon) {
        PolygonLight light = lights.m.polygons[id];
        vec3 delta = light.center - position;
        float distance2 = dot(delta, delta);

        if (distance2 < 0.0004 || light.area <= 0.0) {
            return light_sample;
        }
        light_sample.distance = sqrt(distance2);
        light_sample.direction = delta / light_sample.distance;
        // Centroid approximation of the emitter's projected solid angle. The cap
        // avoids a point-source singularity near large polygonal emitters.
        float omega =
            min(6.28318530718, light.area * max(-dot(light.plane.xyz, light_sample.direction), 0.0) / distance2);
        light_sample.value = light.emissive * omega;
    } else {
        PointLight light = lights.m.point_lights[id];

        light_sample.environment = light.environment != 0u;
        float omega;

        if (light_sample.environment) {
            light_sample.air_direction = normalize(light.dir_stopdot2.xyz);
            // In air retain the light's actual angular size. Water adds its own
            // deliberately approximate rough-transmission cone below.
            float source_angle = acos(clamp(light.dir_stopdot2.w, -1.0, 1.0));

            light_sample.air_direction =
                volumeCone(light_sample.air_direction, source_angle, vec2(volumeRandom(), volumeRandom()));
            light_sample.direction = light_sample.air_direction;
            omega = 6.28318530718 * max(1.0 - light.dir_stopdot2.w, 0.0);
            if (water) {
                if (light_sample.air_direction.z <= 0.0) {
                    return light_sample;
                }
                vec3 axis = -refract(-light_sample.air_direction, vec3(0, 0, 1), 1.0 / WATER_REFRACTION_IOR);
                // World-anchored sequence, independent of screen-space pixel motion.
                vec2 xi = rand3_f01(uvec3(ivec3(floor(position / 4.0)))).xy;

                xi = fract(xi + float(ubo.ubo.frame_counter & 255u) * vec2(0.754877666, 0.569840296));
                light_sample.direction =
                    volumeCone(normalize(axis), ubo.ubo.water_volume_cone, vec2(1.0 - sqrt(1.0 - xi.x), xi.y));
            }
        } else {
            vec3 delta = light.origin_r2.xyz - position;
            float distance2 = dot(delta, delta);

            if (distance2 < 0.0004) {
                return light_sample;
            }
            light_sample.distance = sqrt(distance2);
            light_sample.direction = delta / light_sample.distance;
            float x = clamp(light.origin_r2.w / distance2, 0.0, 1.0);

            omega = 6.28318530718 * x / (1.0 + sqrt(1.0 - x));
            if (light.color_stopdot.w > light.dir_stopdot2.w) {
                omega *= clamp((dot(light_sample.direction, light.dir_stopdot2.xyz) - light.dir_stopdot2.w) /
                                   (light.color_stopdot.w - light.dir_stopdot2.w),
                               0.0, 1.0);
            }
        }
        light_sample.value = light.color_stopdot.rgb * omega;
    }
    light_sample.value *= volumePhase(dot(light_sample.direction, view_ray), g);
    return light_sample;
}

float volumeLightWeight(vec3 color) {
    return dot(max(color, vec3(0)), vec3(0.2126, 0.7152, 0.0722));
}

vec3 volumeIncidentLight(vec3 position, vec3 view_ray, float g, bool water, float water_density) {
    uint cluster;
    bool clustered = volumeCluster(position, cluster);
    uint points = clustered ? uint(light_grid.clusters_[cluster].num_point_lights) : lights.m.num_point_lights;
    uint polygons = clustered ? uint(light_grid.clusters_[cluster].num_polygons) : lights.m.num_polygons;
    uint samples = ubo.ubo.volumetric_light_samples;
    VolumeLightSample selected[4];
    float total = 0.0;
    vec3 exhaustive = vec3(0);

    // Every directional source is eligible even when BSP/PVS lists exclude the
    // sunlight below water. Other sources use the renderer's spatial light lists.
    for (uint j = 0u; j < lights.m.num_point_lights + points + polygons; ++j) {
        bool polygon = j >= lights.m.num_point_lights + points;
        uint id;

        if (j < lights.m.num_point_lights) {
            id = j;
            if (lights.m.point_lights[id].environment == 0u) {
                continue;
            }
        } else if (!polygon) {
            uint offset = j - lights.m.num_point_lights;

            id = clustered ? uint(light_grid.clusters_[cluster].point_lights[offset]) : offset;
            if (id >= lights.m.num_point_lights || lights.m.point_lights[id].environment != 0u) {
                continue;
            }
        } else {
            uint offset = j - lights.m.num_point_lights - points;

            id = clustered ? uint(light_grid.clusters_[cluster].polygons[offset]) : offset;
            if (id >= lights.m.num_polygons) {
                continue;
            }
        }
        VolumeLightSample light = volumeLight(id, polygon, position, view_ray, g, water);
        float weight = volumeLightWeight(light.value);

        if (!(weight > 0.0) || isnan(weight) || isinf(weight)) {
            continue;
        }
        // Directional lights are always traced and never compete with local
        // lights for reservoir weight or visibility samples.
        if (samples == 0u || light.environment) {
            exhaustive += light.value * volumeVisibility(light, position, water, water_density);
        } else {
            total += weight;
            for (uint k = 0u; k < samples; ++k) {
                if (volumeRandom() * total < weight) {
                    selected[k] = light;
                }
            }
        }
    }
    if (samples == 0u) {
        return exhaustive;
    }
    if (!(total > 0.0)) {
        return exhaustive;
    }
    vec3 result = vec3(0);

    for (uint k = 0u; k < samples; ++k) {
        result += selected[k].value * (total / max(volumeLightWeight(selected[k].value), 1e-20)) *
                  volumeVisibility(selected[k], position, water, water_density);
    }
    return exhaustive + result / float(samples);
}

vec3 volumeIntegrateInterval(vec3 origin, vec3 direction, vec2 interval, float distance, float fog_distance, RayFog fog,
                             bool sky, bool first, bool water, FogVolume volume, vec3 sigma_s, float g,
                             inout vec4 anchor) {
    if (interval.y <= interval.x || volumeLightWeight(sigma_s) <= 0.0) {
        return vec3(0);
    }
    if (anchor.w == 0.0) {
        anchor = vec4(origin + direction * (interval.x + interval.y) * 0.5, 1.0);
    }
    float step_length = (interval.y - interval.x) / float(ubo.ubo.volumetric_steps);
    float fog_ratio = fog_distance / max(distance, 0.001);
    vec3 radiance = vec3(0);

    for (uint step = 0u; step < ubo.ubo.volumetric_steps; ++step) {
        float t = interval.x + (float(step) + volumeRandom()) * step_length;
        float transmission = rtFogSegmentTransmission(fog, t * fog_ratio, sky, first);

        if (!water) {
            transmission *= volumeAirTransmission(origin, direction, t);
        }
        if (transmission < 0.0001) {
            continue;
        }
        vec3 position = origin + direction * t;
        float density_weight = water ? 1.0 : volumeDensityWeight(volume, position);

        if (density_weight <= 0.0) {
            continue;
        }
        vec3 incident = volumeIncidentLight(position, direction, g, water, max(fog.params.x, 0.0));

        radiance += transmission * sigma_s * density_weight * incident * step_length;
    }
    return radiance;
}

vec3 volumeIntegrateSegment(vec3 origin, vec3 direction, float distance, float fog_distance, float path_length,
                            RayFog fog, bool sky, bool first, inout vec4 anchor) {
    float end = min(distance, max(ubo.ubo.volumetric_distance - path_length, 0.0));

    if (end <= 0.0) {
        return vec3(0);
    }
    if (fog.liquid) {
        if (!rtLiquidVolumetric(fog)) {
            return vec3(0);
        }
        // Original texture colour is the scattering albedo. The remaining
        // extinction is absorption, so a dark unlit liquid never emits fog colour.
        vec3 sigma_s = max(fog.params.x, 0.0) * clamp(fog.color.rgb, vec3(0), vec3(1)) * 0.9;
        FogVolume unused_volume = FogVolume(vec4(0), vec4(0), vec4(0));

        return volumeIntegrateInterval(origin, direction, vec2(0.0, end), distance, fog_distance, fog, sky, first, true,
                                       unused_volume, sigma_s, 0.65, anchor);
    }
    vec3 result = vec3(0);

    for (uint i = 0u; i < ubo.ubo.fog_volume_count; ++i) {
        FogVolume volume = ubo.ubo.fog_volumes[i];
        vec2 interval;

        if (volumeBoxInterval(origin, direction, end, volume, interval)) {
            result +=
                volumeIntegrateInterval(origin, direction, interval, distance, fog_distance, fog, sky, first, false,
                                        volume, volume.mins_density.w * volume.albedo.rgb, volume.maxs_g.w, anchor);
        }
    }
    return result;
}
#endif

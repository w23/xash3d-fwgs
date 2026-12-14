#extension GL_GOOGLE_include_directive : require
#extension GL_EXT_shader_16bit_storage : require
#extension GL_EXT_ray_query : require

#define GLSL
#include "ray_interop.h"
#undef GLSL

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 1) uniform accelerationStructureEXT tlas;
layout(set = 0, binding = 2) uniform UBO { UniformBuffer ubo; } ubo;
layout(set = 0, binding = 6) uniform sampler2D textures[MAX_TEXTURES];
layout(set = 0, binding = 7) readonly buffer SBOLights { LightsMetadata m; } lights;
layout(set = 0, binding = 8, align = 1) readonly buffer UBOLightClusters { LightCluster clusters_[MAX_LIGHT_CLUSTERS]; } light_grid;
layout(set = 0, binding = 10, rgba32f) uniform readonly image2D position_t;
layout(set = 0, binding = 11, rgba16f) uniform readonly image2D normals_gs;
layout(set = 0, binding = 12, rgba8) uniform readonly image2D material_rmxx;
layout(set = 0, binding = 13, rgba8) uniform readonly image2D base_color_a;
layout(set = 0, binding = 14, rgba32f) uniform readonly image2D geometry_prev_position;
#if defined(RIS_REPROJECT)
layout(set = 0, binding = 48, rgba32f) uniform readonly image2D prev_temporal_direct_ris_uv;
layout(set = 0, binding = 49, rgba32f) uniform writeonly image2D out_ris_reproject_uv;
layout(set = 0, binding = 50, rgba8) uniform readonly image2D prev_temporal_direct_ris_visibility;
layout(set = 0, binding = 51, rgba32f) uniform writeonly image2D out_ris_reproject_auxiliary;
layout(set = 0, binding = 43, rgba32f) uniform readonly image2D direct_ris_reproject_rotated;
layout(set = 0, binding = 37, rgba32f) uniform readonly image2D prev_temporal_direct_ris_diffuse;
layout(set = 0, binding = 38, rgba32f) uniform readonly image2D prev_temporal_direct_ris_specular;
layout(set = 0, binding = 39, rgba32f) uniform readonly image2D prev_temporal_direct_ris_meta;
layout(set = 0, binding = 40, rgba32f) uniform writeonly image2D out_ris_reproject_diffuse;
layout(set = 0, binding = 41, rgba32f) uniform writeonly image2D out_ris_reproject_specular;
layout(set = 0, binding = 42, rgba32f) uniform writeonly image2D out_ris_reproject_meta;
#elif defined(RIS_CANDIDATES_PASS)
layout(set = 0, binding = 48, rgba32f) uniform readonly image2D ris_reproject_uv;
layout(set = 0, binding = 49, rgba32f) uniform writeonly image2D out_temporal_direct_ris_uv;
layout(set = 0, binding = 50, rgba32f) uniform readonly image2D ris_reproject_auxiliary;
layout(set = 0, binding = 51, rgba32f) uniform writeonly image2D out_ris_candidate_auxiliary;
layout(set = 0, binding = 37, rgba32f) uniform readonly image2D ris_reproject_diffuse;
layout(set = 0, binding = 38, rgba32f) uniform readonly image2D ris_reproject_specular;
layout(set = 0, binding = 39, rgba32f) uniform readonly image2D ris_reproject_meta;
layout(set = 0, binding = 40, rgba32f) uniform writeonly image2D out_temporal_direct_ris_diffuse;
layout(set = 0, binding = 41, rgba32f) uniform writeonly image2D out_temporal_direct_ris_specular;
layout(set = 0, binding = 42, rgba32f) uniform writeonly image2D out_temporal_direct_ris_meta;
#else
layout(set = 0, binding = 48, rgba32f) uniform readonly image2D temporal_direct_ris_uv;
layout(set = 0, binding = 49, rgba8) uniform writeonly image2D out_temporal_direct_ris_visibility;
layout(set = 0, binding = 50, rgba32f) uniform readonly image2D ris_candidate_auxiliary;
layout(set = 0, binding = 51, rgba8) uniform writeonly image2D out_ris_confidence;
layout(set = 0, binding = 20, rgba16f) uniform writeonly image2D out_ris_near_diffuse;
layout(set = 0, binding = 21, rgba16f) uniform writeonly image2D out_ris_near_specular;
layout(set = 0, binding = 37, rgba32f) uniform readonly image2D temporal_direct_ris_diffuse;
layout(set = 0, binding = 38, rgba32f) uniform readonly image2D temporal_direct_ris_specular;
layout(set = 0, binding = 44, rgba16f) uniform writeonly image2D out_ris_lobe_diffuse;
layout(set = 0, binding = 45, rgba16f) uniform writeonly image2D out_ris_lobe_specular;
layout(set = 0, binding = 46, rgba32f) uniform writeonly image2D out_ris_sample_diffuse;
layout(set = 0, binding = 47, rgba32f) uniform writeonly image2D out_ris_sample_specular;
#endif
layout(set = 0, binding = 30, std430) readonly buffer ModelHeaders { ModelHeader a[]; } model_headers;
layout(set = 0, binding = 31, std430) readonly buffer Kusochki { Kusok a[]; } kusochki;
layout(set = 0, binding = 32, std430) readonly buffer Indices { uint16_t a[]; } indices;
layout(set = 0, binding = 33, std430) readonly buffer Vertices { Vertex a[]; } vertices;

#include "utils.glsl"
#include "noise.glsl"
#include "color_spaces.glsl"
#include "primary_view.glsl"
#define RAY_QUERY
#define LIGHT_POINT 1
#define LIGHT_POLYGON 1
#define LIGHT_POINT_ANALYTIC 1
#define LIGHT_POLYGON_ANALYTIC 1
#if defined(RIS_SHADE)
#define LTC_RECONSTRUCTION_LOBES
#endif
#include "light.glsl"


// Reservoirs carry a light identity and a persistent vec2 surface sample.
// Visibility is tested only during final shading, never during candidate selection.
// IDs 1..256 are point/spot lights; IDs 257..512 are polygon lights.
const uint RIS_POLYGON = 257u;
const float RIS_VERSION = 8.0;

struct DirectReservoir {
    uint id;
    float sum;
    float target;
    float count;
    vec2 uv;
    float confidence;
    float previous_visibility;
};

float nearMask(vec3 delta, float area) {
    float radius = sqrt(max(area / ubo.ubo.direct_ris.x, 0.0));
    return radius > 0.0 ? 1.0 - smoothstep(0.75 * radius, radius, length(delta)) : 0.0;
}

float pointNear(PointLight light, vec3 P) {
    return nearMask(light.origin_r2.xyz - P, kPi * light.origin_r2.w);
}

float polygonNear(PolygonLight light, vec3 P) {
    return nearMask(light.center - P, light.area);
}

bool clusterAt(vec3 P, out uint cluster) {
    ivec3 cell = ivec3(floor(P / LIGHT_GRID_CELL_SIZE)) - lights.m.grid_min_cell;
    cluster = 0u;
    if (any(lessThan(cell, ivec3(0))) || any(greaterThanEqual(cell, lights.m.grid_size))) return false;
    cluster = uint(dot(cell, ivec3(1, lights.m.grid_size.x, lights.m.grid_size.x * lights.m.grid_size.y)));
    return cluster < MAX_LIGHT_CLUSTERS;
}

// A deliberately broad specular proxy. Include the emitter's angular footprint
// and retain positive support even when its center is below the shading horizon.
// Only the target uses this roughness; final LTC uses the original material.
vec2 residualTarget(uint id, vec3 P, vec3 N, vec3 V, MaterialProperties material) {
    vec3 delta, color;
    float area, geometry, residual;
    if (id >= RIS_POLYGON) {
        uint index = id - RIS_POLYGON;
        if (index >= lights.m.num_polygons) return vec2(0);
        PolygonLight light = lights.m.polygons[index];
        if (dot(light.plane, vec4(P, 1)) <= 0.01) return vec2(0);
        delta = light.center - P;
        area = light.area;
        color = light.emissive;
        geometry = max(0.0, -dot(light.plane.xyz, normalize(delta)));
        residual = 1.0 - polygonNear(light, P);
    } else {
        if (id == 0u || id > lights.m.num_point_lights) return vec2(0);
        PointLight light = lights.m.point_lights[id - 1u];
        if (light.environment != 0u || light.full_direct != 0u) return vec2(0);
        delta = light.origin_r2.xyz - P;
        if (dot(delta, delta) <= light.origin_r2.w) return vec2(0);
        area = kPi * light.origin_r2.w;
        color = light.color_stopdot.rgb;
        geometry = ltcSpotAttenuation(light, normalize(delta));
        residual = 1.0 - pointNear(light, P);
    }
    float distance2 = max(dot(delta, delta), 1e-8);
    float base = luminance(max(color, vec3(0))) * area * geometry * residual / distance2;
    if (!(base > 0.0)) return vec2(0);
    vec3 L = delta * inversesqrt(distance2);
    vec3 half_sum = L + V;
    float ndoth = dot(half_sum, half_sum) > 1e-10 ? max(dot(N, normalize(half_sum)), 0.0) : 0.0;
    float roughness = max(material.roughness, ubo.ubo.direct_ris.y);
    float alpha2 = min(1.0, pow(roughness, 4.0) + area / (kPi * distance2));
    float specular = max(ggxD(alpha2, ndoth), 1e-4) * max(dot(N, L), 0.05);
    // Diffuse intentionally ignores the receiving normal and material.
    return base * vec2(1.0, specular);
}

bool offer(inout DirectReservoir r, uint id, float target, float mass) {
    if (!(mass > 0.0) || isnan(mass) || isinf(mass)) return false;
    r.sum += mass;
    if (rand01() * r.sum < mass) {
        r.id = id;
        r.target = target;
        return true;
    }
    return false;
}

// Polygon UV parametrizes the triangle fan. Sphere UV encodes a source-local
// surface normal, obtained from the existing visible-cone proposal at creation.
// This conversion runs only when a fresh candidate wins a reservoir.
vec2 freshSurfaceUV(uint id, vec3 P, vec2 xi) {
    if (id >= RIS_POLYGON) return xi;
    PointLight light = lights.m.point_lights[id - 1u];
    vec3 delta = light.origin_r2.xyz - P;
    float d2 = dot(delta, delta), r2 = light.origin_r2.w;
    if (r2 <= 0.0 || d2 <= r2) return xi;
    float d = sqrt(d2), r = sqrt(r2);
    mat3 basis = orthonormalBasisZ(delta / d);
    vec3 local_ray = sampleConeZ(xi, sqrt(max(1.0 - r2 / d2, 0.0)));
    float discriminant = max(r2 - d2 * dot(local_ray.xy, local_ray.xy), 0.0);
    float t = d * local_ray.z - sqrt(discriminant);
    vec3 local_normal = vec3(local_ray.xy * t, local_ray.z * t - d) / r;
    return normalEncode(normalize(basis * local_normal));
}

vec4 encodeReservoir(DirectReservoir r) {
    if (r.id == 0u || !(r.target > 0.0) || !(r.count > 0.0))
        return vec4(0, 0, r.count, 0);
    vec3 center = r.id >= RIS_POLYGON ? lights.m.polygons[r.id - RIS_POLYGON].center
        : lights.m.point_lights[r.id - 1u].origin_r2.xyz;
    return vec4(float(r.id), r.sum / (r.target * r.count),
        r.count, float(xxhash32(floatBitsToUint(center)) & 16777215u));
}

bool validLightId(uint id) {
    return id >= RIS_POLYGON ? id - RIS_POLYGON < lights.m.num_polygons
        : id > 0u && id <= lights.m.num_point_lights;
}

float centerHash(uint id) {
    if (!validLightId(id)) return -1.0;
    vec3 center = id >= RIS_POLYGON ? lights.m.polygons[id - RIS_POLYGON].center
        : lights.m.point_lights[id - 1u].origin_r2.xyz;
    return float(xxhash32(floatBitsToUint(center)) & 16777215u);
}

uint repairLightId(uint id, float hash) {
    if (centerHash(id) == hash) return id;
    // Keep searches within the original light type. If the light moved (or
    // turned off), the original index can still be its best correspondence.
    uint first = id >= RIS_POLYGON ? RIS_POLYGON : 1u;
    uint end = id >= RIS_POLYGON ? RIS_POLYGON + lights.m.num_polygons : lights.m.num_point_lights + 1u;
    if (id > first && centerHash(id - 1u) == hash) return id - 1u;
    if (id + 1u < end && centerHash(id + 1u) == hash) return id + 1u;
    return id;
}

void replay(inout DirectReservoir r, vec4 old, vec2 old_uv, float old_target, bool specular,
    vec3 P, vec3 N, vec3 V, MaterialProperties material) {
    if (any(isnan(old)) || any(isinf(old)) || old.z <= 0.0) return;
    if (old.x == 0.0 && old.y == 0.0 && old_target == 0.0) {
        r.count = old.z;
        return;
    }
    if (old.x < 1.0 || old.x > 512.0 || old.y <= 0.0 || !(old_target > 0.0)) return;
    uint id = repairLightId(uint(old.x), old.w);
    if (!validLightId(id)) return;
    vec2 target = residualTarget(id, P, N, V, material);
    float t = specular ? target.y : target.x;
    if (!(t > 0.0) || isnan(t) || isinf(t) || isnan(old_target) || isinf(old_target)) return;
    // Provisional confidence: reset only on a large brightness-target change.
    // Keep the full M otherwise; do not continuously damp historical counts.
    if (abs(t - old_target) > ubo.ubo.direct_ris.z * old_target) return;
    float count = old.z;
    if (offer(r, id, t, t * old.y * count)) {
        r.uv = old_uv;
        r.confidence = 1.0;
    }
    r.count = count;
}

#if defined(RIS_REPROJECT)
void replayDonor(inout DirectReservoir r, ivec2 source, bool specular,
    vec3 P, vec3 N, vec3 V, MaterialProperties material) {
    if (any(lessThan(source, ivec2(0))) || any(greaterThanEqual(source, ubo.ubo.res))) return;
    vec4 meta = imageLoad(prev_temporal_direct_ris_meta, source);
    if (meta.z != RIS_VERSION || meta.w != float(((ubo.ubo.frame_counter - 1u) & 65535u) + 1u)) return;
    vec4 history = specular ? imageLoad(prev_temporal_direct_ris_specular, source)
        : imageLoad(prev_temporal_direct_ris_diffuse, source);
    vec4 uv = imageLoad(prev_temporal_direct_ris_uv, source);
    replay(r, history, specular ? uv.zw : uv.xy, specular ? meta.y : meta.x, specular, P, N, V, material);
    // Visibility follows the reservoir's own shuffled donor, not the radiance
    // reprojection footprint. Do not inherit the donor's previous confidence.
    vec4 visibility = imageLoad(prev_temporal_direct_ris_visibility, source);
    r.previous_visibility = specular ? visibility.y : visibility.x;
    r.confidence *= specular ? visibility.w : visibility.z;
}
#endif

vec4 encodeRaw(DirectReservoir r) {
    return vec4(float(r.id), r.sum, r.count, centerHash(r.id));
}

void shadeLtc(uint id, vec3 P, vec3 N, vec3 V, MaterialProperties material, out vec3 diffuse, out vec3 specular) {
    diffuse = specular = vec3(0);
#ifdef LTC_RECONSTRUCTION_LOBES
    ltc_visibility_sample = vec4(0);
    ltc_sample_visibility = 0.0;
#endif
    if (id >= RIS_POLYGON)
        accumulatePolygonLightLtc(lights.m.polygons[id - RIS_POLYGON], P, N, V, material, diffuse, specular);
    else if (id != 0u)
        accumulatePointLightLtc(lights.m.point_lights[id - 1u], P, N, V, material, diffuse, specular);
}

void shadeProjectedPoint(PointLight light, vec3 P, vec3 N, vec3 V, MaterialProperties material,
    out vec3 diffuse, out vec3 specular) {
    diffuse = specular = vec3(0);
    bool environment = light.environment != 0u;
    vec3 axis = light.dir_stopdot2.xyz;
    float distance = 0.0;
    float cos_radius = clamp(light.dir_stopdot2.w, 0.0, 1.0);
    float solid_angle = 2.0 * kPi * (1.0 - cos_radius);
    if (!environment) {
        vec3 delta = light.origin_r2.xyz - P;
        float distance2 = dot(delta, delta);
        if (light.origin_r2.w <= 0.0 || distance2 <= light.origin_r2.w) return;
        distance = sqrt(distance2);
        axis = delta / distance;
        // Match the CPU's emitting-half-space rejection even when the finite
        // visible disk straddles the spot's hemisphere boundary.
        if (light.dir_stopdot2.w >= 0.0 && dot(axis, light.dir_stopdot2.xyz) < 0.0) return;
        float sin_radius2 = light.origin_r2.w / distance2;
        cos_radius = sqrt(max(1.0 - sin_radius2, 0.0));
        solid_angle = 2.0 * kPi * sin_radius2 / (1.0 + cos_radius);
    }
    vec3 L = normalize(orthonormalBasisZ(axis) * sampleConeZ(vec2(rand01(), rand01()), cos_radius));
    float attenuation = environment ? 1.0 : ltcSpotAttenuation(light, L);
    if (attenuation <= 0.0 || dot(N, L) <= 0.0) return;
    if (environment ? shadowedSky(P, L) : shadowed(P, L, distance + shadow_offset_fudge)) return;
    evalSplitBRDF(N, L, V, material, diffuse, specular);
    diffuse *= light.color_stopdot.rgb * (solid_angle * attenuation);
    specular *= light.color_stopdot.rgb * (solid_angle * attenuation);
}

void shadeNear(uint id, vec3 P, vec3 N, vec3 V, MaterialProperties material,
    inout vec3 diffuse, inout vec3 specular) {
    float mask;
    if (id >= RIS_POLYGON) mask = polygonNear(lights.m.polygons[id - RIS_POLYGON], P);
    else {
        PointLight light = lights.m.point_lights[id - 1u];
        mask = light.environment != 0u || light.full_direct != 0u ? 1.0 : pointNear(light, P);
    }
    if (mask <= 0.0) return;
    vec3 d = vec3(0), s = vec3(0);
    if (ubo.ubo.direct_ris.w == 1.0) {
        if (id < RIS_POLYGON) shadeProjectedPoint(lights.m.point_lights[id - 1u], P, N, V, material, d, s);
        else {
            PolygonLight light = lights.m.polygons[id - RIS_POLYGON];
            float plane_distance = dot(light.plane, vec4(P, 1));
            if (plane_distance <= 0.01) return;
            vec4 sample_direction = getPolygonLightSampleProjected(buildProjectedSampleContext(P, N), light, vec2(rand01(), rand01()));
            float cosine = max(dot(N, sample_direction.xyz), 0.0);
            if (sample_direction.w <= 0.0 || cosine <= 0.0) return;
            float distance = -plane_distance / dot(sample_direction.xyz, light.plane.xyz);
            if (shadowed(P, sample_direction.xyz, distance)) return;
            evalSplitBRDF(N, sample_direction.xyz, V, material, d, s);
            // Projected solid-angle sampling has pdf = cos(theta) / integral.
            vec3 weight = light.emissive * (sample_direction.w / cosine);
            d *= weight;
            s *= weight;
        }
    } else shadeLtc(id, P, N, V, material, d, s);
    diffuse += mask * d;
    specular += mask * s;
}

void main() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, ubo.ubo.res))) return;
    DirectReservoir rd = DirectReservoir(0u, 0.0, 0.0, 0.0, vec2(0), 0.0, 0.0), rs = rd;
    vec4 metadata = vec4(0);
    vec3 diffuse = vec3(0), specular = vec3(0);
#if defined(RIS_SHADE)
    vec4 lobe_diffuse = vec4(0), lobe_specular = vec4(0);
    vec4 sample_diffuse = vec4(0), sample_specular = vec4(0);
    vec2 visibility = vec2(0);
#endif
    vec4 position = imageLoad(position_t, pixel);
    if (position.w > 0.0 && (ubo.ubo.debug_flags & DEBUG_FLAG_WHITE_FURNACE) == 0u) {
#if defined(RIS_REPROJECT)
        const uint stage_seed = 0x72657072u;
#elif defined(RIS_CANDIDATES_PASS)
        const uint stage_seed = 0x63616e64u;
#else
        const uint stage_seed = 0x73686164u;
#endif
        rand01_state = xxhash32(uvec4(uvec2(pixel), ubo.ubo.random_seed, stage_seed));
        vec3 V = primaryView(imageLoad(geometry_prev_position, pixel).w, normalize(ubo.ubo.inv_view[3].xyz - position.xyz));
        vec4 packed_normals = imageLoad(normals_gs, pixel);
        vec3 G = normalDecode(packed_normals.xy), N = normalDecode(packed_normals.zw);
        if (dot(G, V) < 0.0) { G = -G; N = -N; }
        vec3 P = position.xyz + G * 0.001;
        vec2 rm = imageLoad(material_rmxx, pixel).rg;
        MaterialProperties material = MaterialProperties(SRGBtoLINEAR(imageLoad(base_color_a, pixel).rgb), rm.g, rm.r);
#if defined(RIS_REPROJECT)
        // Independent random restart for each lobe, once per reservoir update.
        bool keep_diffuse = rand01() >= ubo.ubo.direct_ris_restart_probability;
        bool keep_specular = rand01() >= ubo.ubo.direct_ris_restart_probability;
        // Both channels now address full-resolution reservoir histories.
        ivec2 diffuse_source = ivec2(imageLoad(direct_ris_reproject_rotated, pixel).xy);
        if (keep_diffuse) replayDonor(rd, diffuse_source, false, P, N, V, material);
        ivec2 specular_source = ivec2(imageLoad(direct_ris_reproject_rotated, pixel).zw);
        if (keep_specular) replayDonor(rs, specular_source, true, P, N, V, material);
#elif defined(RIS_CANDIDATES_PASS)
        vec4 dr = imageLoad(ris_reproject_diffuse, pixel), sr = imageLoad(ris_reproject_specular, pixel);
        vec4 meta = imageLoad(ris_reproject_meta, pixel);
        vec4 uv = imageLoad(ris_reproject_uv, pixel);
        vec4 auxiliary = imageLoad(ris_reproject_auxiliary, pixel);
        rd = DirectReservoir(uint(dr.x), dr.y, meta.x, dr.z, uv.xy, auxiliary.x, auxiliary.z);
        rs = DirectReservoir(uint(sr.x), sr.y, meta.y, sr.z, uv.zw, auxiliary.y, auxiliary.w);
        uint cluster;
        uint points = 0u, polygons = 0u;
        if (clusterAt(P, cluster)) {
            points = uint(light_grid.clusters_[cluster].num_point_lights);
            polygons = uint(light_grid.clusters_[cluster].num_polygons);
        }
        uint total = points + polygons;
        for (uint k = 0u; k < ubo.ubo.direct_ris_candidates && total > 0u; ++k) {
            // Every proposal contributes to M, even when its target is zero.
            rd.count += 1.0;
            rs.count += 1.0;
            uint slot = min(uint(rand01() * float(total)), total - 1u);
            bool polygon = slot >= points;
            uint index = polygon ? uint(light_grid.clusters_[cluster].polygons[slot - points])
                : uint(light_grid.clusters_[cluster].point_lights[slot]);
            if (index >= (polygon ? lights.m.num_polygons : lights.m.num_point_lights)) continue;
            uint id = polygon ? RIS_POLYGON + index : index + 1u;
            vec2 target = residualTarget(id, P, N, V, material);
            // Uniform light proposal q=1/N. Standard streaming RIS mass=t/q.
            vec2 xi = vec2(rand01(), rand01());
            bool accept_diffuse = offer(rd, id, target.x, target.x * float(total));
            bool accept_specular = offer(rs, id, target.y, target.y * float(total));
            if (accept_diffuse || accept_specular) {
                vec2 uv = freshSurfaceUV(id, P, xi);
                if (accept_diffuse) { rd.uv = uv; rd.confidence = 0.0; }
                if (accept_specular) { rs.uv = uv; rs.confidence = 0.0; }
            }
        }
#else
        // All visibility rays, including mandatory lighting, belong to stage 3.
        uint cluster;
        if (clusterAt(P, cluster)) {
            uint near_points = uint(light_grid.clusters_[cluster].num_near_point_lights);
            uint near_polygons = uint(light_grid.clusters_[cluster].num_near_polygons);
            for (uint j = 0u; j < near_points; ++j) {
                uint index = uint(light_grid.clusters_[cluster].point_lights[j]);
                if (index < lights.m.num_point_lights) shadeNear(index + 1u, P, N, V, material, diffuse, specular);
            }
            for (uint j = 0u; j < near_polygons; ++j) {
                uint index = uint(light_grid.clusters_[cluster].polygons[j]);
                if (index < lights.m.num_polygons) shadeNear(RIS_POLYGON + index, P, N, V, material, diffuse, specular);
            }
        }
        lobe_diffuse.a = lobe_specular.a = 1.0;
        ltc_white_lobe = ubo.ubo.direct_ris_spatial != 0u;
        ltc_defer_visibility = ltc_white_lobe;
        vec4 dh = imageLoad(temporal_direct_ris_diffuse, pixel), sh = imageLoad(temporal_direct_ris_specular, pixel);
        uint did = uint(dh.x), sid = uint(sh.x);
        vec4 selected_uv = imageLoad(temporal_direct_ris_uv, pixel);
        bool same_sample = did == sid && all(equal(selected_uv.xy, selected_uv.zw));
        ltc_use_saved_sample = true;
        vec3 d, s;
        if (did != 0u) {
            ltc_saved_sample_uv = selected_uv.xy;
            shadeLtc(did, P, N, V, material, d, s);
            float residual = did >= RIS_POLYGON ? 1.0 - polygonNear(lights.m.polygons[did - RIS_POLYGON], P)
                : 1.0 - pointNear(lights.m.point_lights[did - 1u], P);
            lobe_diffuse.rgb = d * (residual * dh.y);
            sample_diffuse = ltc_visibility_sample;
            visibility.x = ltc_sample_visibility;
            if (same_sample) {
                lobe_specular.rgb = s * (residual * sh.y);
                sample_specular = ltc_visibility_sample;
                visibility.y = ltc_sample_visibility;
            }
        }
        if (sid != 0u && !same_sample) {
            ltc_saved_sample_uv = selected_uv.zw;
            shadeLtc(sid, P, N, V, material, d, s);
            float residual = sid >= RIS_POLYGON ? 1.0 - polygonNear(lights.m.polygons[sid - RIS_POLYGON], P)
                : 1.0 - pointNear(lights.m.point_lights[sid - 1u], P);
            lobe_specular.rgb = s * (residual * sh.y);
            sample_specular = ltc_visibility_sample;
            visibility.y = ltc_sample_visibility;
        }
#endif
        metadata = vec4(rd.target, rs.target, RIS_VERSION, float((ubo.ubo.frame_counter & 65535u) + 1u));
    }
#if defined(RIS_REPROJECT)
    imageStore(out_ris_reproject_diffuse, pixel, encodeRaw(rd));
    imageStore(out_ris_reproject_specular, pixel, encodeRaw(rs));
    imageStore(out_ris_reproject_meta, pixel, metadata);
    imageStore(out_ris_reproject_uv, pixel, vec4(rd.uv, rs.uv));
    imageStore(out_ris_reproject_auxiliary, pixel, vec4(rd.confidence, rs.confidence, rd.previous_visibility, rs.previous_visibility));
#elif defined(RIS_CANDIDATES_PASS)
    // W=sum/(M*target). History stores the unshadowed selected light and W.
    imageStore(out_temporal_direct_ris_diffuse, pixel, encodeReservoir(rd));
    imageStore(out_temporal_direct_ris_specular, pixel, encodeReservoir(rs));
    imageStore(out_temporal_direct_ris_meta, pixel, metadata);
    imageStore(out_temporal_direct_ris_uv, pixel, vec4(rd.uv, rs.uv));
    imageStore(out_ris_candidate_auxiliary, pixel, vec4(rd.confidence, rs.confidence, rd.previous_visibility, rs.previous_visibility));
#else
    // Preserve the original raw RIS composition before half-float storage.
    // The disabled reconstruction path must not introduce an extra rounding
    // of near and residual signals just to compare with the old estimator.
    if (ubo.ubo.direct_ris_spatial == 0u) {
        diffuse += lobe_diffuse.rgb;
        specular += lobe_specular.rgb;
        lobe_diffuse.rgb = lobe_specular.rgb = vec3(0);
    }
    imageStore(out_ris_near_diffuse, pixel, vec4(clamp(diffuse, vec3(0), vec3(65504)), 0));
    imageStore(out_ris_near_specular, pixel, vec4(clamp(specular, vec3(0), vec3(65504)), 0));
    imageStore(out_ris_lobe_diffuse, pixel, vec4(clamp(lobe_diffuse.rgb, vec3(0), vec3(65504)), lobe_diffuse.a));
    imageStore(out_ris_lobe_specular, pixel, vec4(clamp(lobe_specular.rgb, vec3(0), vec3(65504)), lobe_specular.a));
    vec2 valid_visibility = vec2(float(sample_diffuse.w > 0.0), float(sample_specular.w > 0.0));
    vec4 auxiliary = imageLoad(ris_candidate_auxiliary, pixel);
    vec2 confidence = auxiliary.xy * vec2(equal(visibility, auxiliary.zw)) * valid_visibility;
    imageStore(out_temporal_direct_ris_visibility, pixel, vec4(visibility, valid_visibility));
    imageStore(out_ris_confidence, pixel, vec4(confidence, 0, 0));
    imageStore(out_ris_sample_diffuse, pixel, sample_diffuse);
    imageStore(out_ris_sample_specular, pixel, sample_specular);
#endif
}

#ifndef LC_DIFFUSE_TRACE_GLSL
#define LC_DIFFUSE_TRACE_GLSL

#include "lc_trace.glsl"
#include "trace_simple_blending.glsl"
#include "dielectric_fresnel.glsl"

struct LcDiffuseRay {
    vec3 direction;
    float first_distance;
    float water_distance;
    vec4 blending;
    bool crossed_water;
    bool redirected;
    float water_density;
    vec3 water_position;
    vec3 water_normal;
    bool water_exit;
};

LcDiffuseRay lcTraceDiffuseRay(rayQueryEXT query, vec3 origin, vec3 direction, float interface_sample) {
    LcDiffuseRay ray = LcDiffuseRay(direction, 0.0, 0.0, vec4(0, 0, 0, 1), false, false, 0.0, vec3(0), vec3(0), false);

    for (int segment = 0; segment < 2; ++segment) {
        lcTraceRay(query, origin, ray.direction, segment == 0);
        bool hit = rayQueryGetIntersectionTypeEXT(query, true) == gl_RayQueryCommittedIntersectionTriangleEXT;
        float distance = hit ? rayQueryGetIntersectionTEXT(query, true) : LC_TRACE_DISTANCE;
        // Exiting: the first segment lies in water. Entering: the continued
        // segment lies in water. Do not attenuate distance travelled in air.
        if (segment == 1 && ray.crossed_water) {
            ray.water_distance = ray.water_exit ? ray.first_distance : distance;
        }
        vec4 blend = traceBounceBlending(origin, ray.direction, distance);

        ray.blending.rgb += ray.blending.a * blend.rgb;
        ray.blending.a *= blend.a;
        if (segment != 0 || !hit) {
            break;
        }

        ray.first_distance = distance;
        uint index = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, true) +
                          rayQueryGetIntersectionGeometryIndexEXT(query, true));
        Material material = getKusok(index).material;

        if ((material.surface_flags & SURFACE_FLAG_LIQUID) == 0u) {
            break;
        }

        Geometry surface = readHitGeometry(query, 0.0, rayQueryGetIntersectionBarycentricsEXT(query, true));
        vec3 N = surface.normal_geometry;
        float ior = material.refraction_ior > 0.0 ? material.refraction_ior : WATER_REFRACTION_IOR;
        // Keep this sample stable across frames. Wave focusing is applied at the receiver.
        ray.water_exit = rayQueryGetIntersectionFrontFaceEXT(query, true);
        vec3 toward_incident = dot(direction, N) < 0.0 ? N : -N;
        float eta = ray.water_exit ? ior : 1.0 / ior;
        float reflectance = dielectricFresnel(-dot(direction, toward_incident), eta);
        vec3 transmitted = refract(direction, toward_incident, eta);
        // Sampling with Fresnel probabilities leaves unit weight on either continuation.
        ray.crossed_water = interface_sample >= reflectance && dot(transmitted, transmitted) > 0.0;
        ray.redirected = true;
        ray.water_density = material.liquid_fog.a;
        ray.water_position = surface.pos;
        ray.water_normal = toward_incident;
        ray.direction = ray.crossed_water ? transmitted : reflect(direction, toward_incident);
        origin = surface.pos + toward_incident * (ray.crossed_water ? -0.01 : 0.01);
    }
    return ray;
}

#endif

#ifndef DIRECT_LIGHT_RADIUS_GLSL
#define DIRECT_LIGHT_RADIUS_GLSL

float directRadiusMask(vec3 delta, float area) {
    float radius = sqrt(max(area / ubo.ubo.direct_ris.x, 0.0));

    return radius > 0.0 ? 1.0 - smoothstep(0.75 * radius, radius, length(delta)) : 0.0;
}

float directPointRadius(PointLight light, vec3 P) {
    if (light.environment != 0u || light.full_direct != 0u) {
        return 1.0;
    }
    return directRadiusMask(light.origin_r2.xyz - P, kPi * light.origin_r2.w);
}

float directPolygonRadius(PolygonLight light, vec3 P) {
    return directRadiusMask(light.center - P, light.area);
}
#endif

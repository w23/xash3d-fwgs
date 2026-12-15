#ifndef PROJECTED_DIRECT_SURFACE_GLSL
#define PROJECTED_DIRECT_SURFACE_GLSL

struct ProjectedSurface {
    vec4 position;
    vec3 normal;
};

ProjectedSurface projectedSurface(ivec2 pixel) {
    return ProjectedSurface(imageLoad(position_t, pixel), normalDecode(imageLoad(normals_gs, pixel).xy));
}

#ifdef PROJECTED_SURFACE_BLOCK_GUIDE
ProjectedSurface projectedBlockGuide(ivec2 block) {
    return projectedSurface(ivec2(imageLoad(projected_donor, block).zw));
}

#endif

float projectedSurfaceWeight(ProjectedSurface center, ProjectedSurface tap) {
    if (center.position.w <= 0.0 || tap.position.w <= 0.0) {
        return 0.0;
    }
    const vec3 displacement = tap.position.xyz - center.position.xyz;
    const float plane_distance = max(abs(dot(displacement, center.normal)), abs(dot(displacement, tap.normal)));
    const float tolerance = max(0.05, center.position.w * ubo.ubo.ray_cone_width * 2.0);
    const float normal_weight = pow(max(dot(center.normal, tap.normal), 0.0), 16.0);

    return normal_weight * exp(-plane_distance / tolerance);
}

#endif

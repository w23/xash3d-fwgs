#ifndef PROJECTED_DIRECT_COMMON_GLSL
#define PROJECTED_DIRECT_COMMON_GLSL

const int PROJECTED_BLOCK_SIZE = 3;

bool projectedDirectEnabled() {
    return (ubo.ubo.renderer_flags & RENDERER_FLAG_PROJECTED_SAMPLING) != 0u;
}

ivec2 projectedBlockExtent() {
    return (ubo.ubo.res + PROJECTED_BLOCK_SIZE - 1) / PROJECTED_BLOCK_SIZE;
}

ivec2 projectedTileTexel(ivec2 block, ivec2 tile) {
    return block + tile * projectedBlockExtent();
}

bool projectedInside(ivec2 pixel, ivec2 extent) {
    return all(greaterThanEqual(pixel, ivec2(0))) && all(lessThan(pixel, extent));
}

float projectedLuminance(vec3 rgb) {
    return dot(rgb, vec3(0.2126, 0.7152, 0.0722));
}

vec3 projectedHalfRadiance(vec3 rgb) {
    return any(isnan(rgb)) ? vec3(0) : clamp(rgb, vec3(0), vec3(65504));
}

#endif

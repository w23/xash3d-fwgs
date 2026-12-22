#include "lightcache_geometry.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

void updatePixel(ivec2 pix);

void main() {
    // Keep the persistent cache untouched while frozen. Initialize on reload.
    if (lightcacheUpdateDisabled() && !lightcacheIsInitFrame()) {
        return;
    }

    ivec2 pix = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pix, ivec2(LIGHTCACHE_SIDE)))) {
        return;
    }
    updatePixel(pix);
}

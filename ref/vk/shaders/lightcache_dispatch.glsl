#include "lightcache_geometry.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

void updatePixel(ivec2 pix);

void main() {
    // Keep the persistent cache untouched while frozen. Initialize on reload.
    if (lightcacheUpdateDisabled() && !lightcacheIsInitFrame()) {
        return;
    }

    ivec2 stride = ivec2(gl_NumWorkGroups.xy * gl_WorkGroupSize.xy);

    for (int y = int(gl_GlobalInvocationID.y); y < LIGHTCACHE_SIDE; y += stride.y) {
        for (int x = int(gl_GlobalInvocationID.x); x < LIGHTCACHE_SIDE; x += stride.x) {
            updatePixel(ivec2(x, y));
        }
    }
}

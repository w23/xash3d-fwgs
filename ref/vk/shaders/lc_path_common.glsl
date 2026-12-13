#ifndef LC_PATH_COMMON_GLSL
#define LC_PATH_COMMON_GLSL

#include "lc_trace.glsl"

// Version the seed + reservoir estimator together on shader reload.
const float LC_PATH_HISTORY_VERSION = 7.0;

bool lcPathSeedMetadataValid(vec4 metadata)
{
    return !any(isnan(metadata)) && !any(isinf(metadata)) &&
        metadata.y == LC_PATH_HISTORY_VERSION &&
        metadata.w == float(((ubo.ubo.frame_counter - 1u) & 65535u) + 1u) &&
        metadata.x >= 0.0 && metadata.x <= 8388607.0;
}

#endif

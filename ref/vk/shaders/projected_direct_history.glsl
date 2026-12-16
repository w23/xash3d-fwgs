layout(set = 0, binding = 18, rgba32f) uniform readonly image2D prev_projected_raw_history;

const ivec2 PROJECTED_FRAME_TEXEL = ivec2(0, 0);
const ivec2 PROJECTED_SEED_TEXEL = ivec2(1, 0);

vec2 packProjectedHistoryUint(uint value) {
    return vec2(value & 0xffffu, value >> 16);
}

uint unpackProjectedHistoryUint(vec2 packed_value) {
    const uvec2 words = uvec2(packed_value);

    return words.x | (words.y << 16);
}

bool projectedHistoryValid() {
    if ((ubo.ubo.renderer_flags & RENDERER_FLAG_DISABLE_REPROJECTION) != 0u || any(lessThan(ubo.ubo.res, ivec2(2)))) {
        return false;
    }
    const vec2 stamp = imageLoad(prev_projected_raw_history, PROJECTED_FRAME_TEXEL).zw;

    return stamp.y >= 1.0 && unpackProjectedHistoryUint(stamp - vec2(0, 1)) == ubo.ubo.frame_counter - 1u;
}

uint projectedPreviousSeed() {
    return unpackProjectedHistoryUint(imageLoad(prev_projected_raw_history, PROJECTED_SEED_TEXEL).zw);
}

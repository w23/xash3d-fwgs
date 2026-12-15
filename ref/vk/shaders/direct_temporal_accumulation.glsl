#ifndef DIRECT_TEMPORAL_ACCUMULATION_GLSL
#define DIRECT_TEMPORAL_ACCUMULATION_GLSL

// The original projected direct-light history rule, shared with direct RIS.
vec4 accumulateProjectedDirect(vec3 current, vec4 history, float confidence) {
    const float history_age = min(history.a, PROJECTED_MAX_HISTORY - 1.0);
    const float weight = confidence * history_age / (1.0 + history_age);
    // An adaptive reset shortens the effective history stored for the next frame.
    return vec4(mix(current, history.rgb, weight), 1.0 / (1.0 - weight));
}

#endif

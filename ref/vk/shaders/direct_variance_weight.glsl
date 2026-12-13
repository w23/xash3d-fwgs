#ifndef DIRECT_VARIANCE_WEIGHT_GLSL
#define DIRECT_VARIANCE_WEIGHT_GLSL
// The projected direct-light a-trous luminance/variance weight, unchanged.
// Statistics: mean diffuse/specular luminance in XY, their variance in ZW.
vec2 directVarianceWeight(vec4 center_stats, vec4 tap_stats) {
    vec2 sigma = 3.0 * sqrt(center_stats.zw + tap_stats.zw)
        + 0.02 * max(center_stats.xy, tap_stats.xy) + 1e-4;
    return exp(-abs(center_stats.xy - tap_stats.xy) / sigma);
}
#endif

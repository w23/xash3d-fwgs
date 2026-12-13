#ifndef DIRECT_VARIANCE_WEIGHT_GLSL
#define DIRECT_VARIANCE_WEIGHT_GLSL
// RIS keeps projected's sigma, using the cheaper rational luminance weight.
// Each argument is (mean luminance, variance) for the current channel only.
float directVarianceWeight(vec2 center_stats, vec2 tap_stats) {
    float sigma = 3.0 * sqrt(center_stats.y + tap_stats.y)
        + 0.02 * max(center_stats.x, tap_stats.x) + 1e-4;
    float x = abs(center_stats.x - tap_stats.x) / sigma;
    return 1.0 / (1.0 + x);
}
#endif

// Perceptual anti-lag: make GI react immediately to strong local direct flashes.
// Both thresholds operate on linear, unexposed direct diffuse lighting.
const float GI_DIRECT_RELATIVE_RESET_MIN = 0.25;
const float GI_DIRECT_RELATIVE_RESET_MAX = 0.75;
const float GI_DIRECT_ABSOLUTE_RESET_MIN = 0.02;
const float GI_DIRECT_ABSOLUTE_RESET_MAX = 0.10;

float directHistoryConfidence(float current_luma, float previous_luma) {
    if (current_luma < 0.0) {
        return 0.0;
    }
    float delta = abs(current_luma - previous_luma);
    float relative_delta = delta / max(max(current_luma, previous_luma), GI_DIRECT_ABSOLUTE_RESET_MIN);

    float reset = smoothstep(GI_DIRECT_RELATIVE_RESET_MIN, GI_DIRECT_RELATIVE_RESET_MAX, relative_delta) *
                  smoothstep(GI_DIRECT_ABSOLUTE_RESET_MIN, GI_DIRECT_ABSOLUTE_RESET_MAX, delta);
    return 1.0 - reset;
}

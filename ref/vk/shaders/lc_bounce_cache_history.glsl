// Both the SH history and the previous ray set use the same atlas address.
bool lcCacheBounceHistoryValid(float previous_stamp) {
    float expected_stamp = float(((ubo.ubo.frame_counter - 1u) & 65535u) + 1u);

    return !lightcacheIsInitFrame() && previous_stamp == expected_stamp;
}

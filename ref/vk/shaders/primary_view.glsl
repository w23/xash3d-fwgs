#ifndef PRIMARY_VIEW_GLSL_INCLUDED
#define PRIMARY_VIEW_GLSL_INCLUDED

#include "utils.glsl"

// geometry_prev_position.w stores two 12-bit octahedral coordinates as an exact float.
// Zero keeps the usual view-vector calculation for straight rays.
float encodePrimaryView(vec3 direction) {
	uvec2 oct = uvec2(round(clamp(normalEncode(direction), 0.0, 1.0) * 4095.0));
	return float(1u + oct.x + (oct.y << 12));
}

vec3 primaryView(float encoded, vec3 fallback) {
	if (encoded <= 0.0) return fallback;
	uint bits = uint(encoded) - 1u;
	return normalDecode(vec2(bits & 4095u, bits >> 12) / 4095.0);
}

#endif

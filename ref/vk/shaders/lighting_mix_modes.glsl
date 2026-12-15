#ifndef LIGHTING_MIX_MODES_GLSL
#define LIGHTING_MIX_MODES_GLSL

bool lightingRawDebugView(uint mode) {
    switch (mode) {
    case DEBUG_DISPLAY_BASECOLOR:
    case DEBUG_DISPLAY_BASEALPHA:
    case DEBUG_DISPLAY_EMISSIVE:
    case DEBUG_DISPLAY_MATERIAL:
    case DEBUG_DISPLAY_NSHADE:
    case DEBUG_DISPLAY_NGEOM:
    case DEBUG_DISPLAY_SHADOW_DIFF:
    case DEBUG_DISPLAY_SHADOW_SPEC:
    case DEBUG_DISPLAY_SHADOW_SIGMA_DIFF:
    case DEBUG_DISPLAY_SHADOW_SIGMA_SPEC:
        return true;
    default:
        return false;
    }
}

bool lightingLobeDebugView(uint mode) {
    switch (mode) {
    case DEBUG_DISPLAY_DIRECT:
    case DEBUG_DISPLAY_DIRECT_DIFF:
    case DEBUG_DISPLAY_DIRECT_SPEC:
    case DEBUG_DISPLAY_INDIRECT:
    case DEBUG_DISPLAY_INDIRECT_DIFF:
    case DEBUG_DISPLAY_INDIRECT_SPEC:
    case DEBUG_DISPLAY_DIFFUSE:
    case DEBUG_DISPLAY_SPECULAR:
        return true;
    default:
        return false;
    }
}

bool lightingDirectDebugView(uint mode) {
    return mode == DEBUG_DISPLAY_DIRECT || mode == DEBUG_DISPLAY_DIRECT_DIFF || mode == DEBUG_DISPLAY_DIRECT_SPEC;
}

#endif

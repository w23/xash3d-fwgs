#ifndef PRIMARY_BLENDING_GLSL
#define PRIMARY_BLENDING_GLSL

bool primaryAdditiveMode(uint mode) {
    return mode == MATERIAL_MODE_BLEND_ADD || mode == MATERIAL_MODE_BLEND_GLOW;
}

bool primaryLegacyMode(uint mode) {
    return mode == MATERIAL_MODE_BLEND_ADD || mode == MATERIAL_MODE_BLEND_MIX || mode == MATERIAL_MODE_BLEND_GLOW;
}

// Only UV and vertex colour are needed for an unlit legacy layer. Do not fetch
// normals, previous positions, PBR textures, relief or decals for these hits.
vec4 primaryLegacyLayer(rayQueryEXT rq, ModelHeader model, bool committed) {
    uint index = uint((committed ? rayQueryGetIntersectionInstanceCustomIndexEXT(rq, true) : rayQueryGetIntersectionInstanceCustomIndexEXT(rq, false)) +
                      (committed ? rayQueryGetIntersectionGeometryIndexEXT(rq, true) : rayQueryGetIntersectionGeometryIndexEXT(rq, false)));
    Kusok kusok = getKusok(index);
    uint base = kusok.index_offset + uint((committed ? rayQueryGetIntersectionPrimitiveIndexEXT(rq, true) : rayQueryGetIntersectionPrimitiveIndexEXT(rq, false))) * 3u;
    uint a = uint(getIndex(base)) + kusok.vertex_offset;
    uint b = uint(getIndex(base + 1u)) + kusok.vertex_offset;
    uint c = uint(getIndex(base + 2u)) + kusok.vertex_offset;
    vec2 bary = (committed ? rayQueryGetIntersectionBarycentricsEXT(rq, true) : rayQueryGetIntersectionBarycentricsEXT(rq, false));
    vec2 uv = baryMix(GET_VERTEX(a).gl_tc, GET_VERTEX(b).gl_tc, GET_VERTEX(c).gl_tc, bary);
    vec4 vertex_color = baryMix(unpackUnorm4x8(GET_VERTEX(a).color),
        unpackUnorm4x8(GET_VERTEX(b).color), unpackUnorm4x8(GET_VERTEX(c).color), bary);
    vec4 texel = LINEARtoSRGB(textureLod(textures[nonuniformEXT(kusok.material.tex_base_color)], uv, 0.0));
    vec4 tint = model.color * kusok.material.base_color * vertex_color;
    float alpha = clamp(tint.a * texel.a, 0.0, 1.0);
    return vec4(tint.rgb * texel.rgb * alpha, model.mode == MATERIAL_MODE_BLEND_MIX ? 1.0 - alpha : 1.0);
}

vec4 primaryLegacyLayer(rayQueryEXT rq, ModelHeader model) {
    return primaryLegacyLayer(rq, model, true);
}

#endif

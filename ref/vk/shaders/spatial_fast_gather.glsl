#extension GL_GOOGLE_include_directive : require
#define GLSL
#include "ray_interop.h"
#undef GLSL
#include "utils.glsl"
#include "noise.glsl"
#include "color_spaces.glsl"
#include "brdf.glsl"
#include "spatial_lobe_common.glsl"
#include "spatial_fast_pack.glsl"
#include "reflection_temporal_config.glsl"
#include "direct_variance_weight.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform UBO { UniformBuffer ubo; } ubo;
layout(set=0,binding=1,rgba32ui) uniform readonly uimage2D FAST_PACK_IN;
layout(set=0,binding=2,rgba16f) uniform readonly image2D FAST_COLOR_IN;
layout(set=0,binding=3,rgba8) uniform readonly image2D material_rmxx;
layout(set=0,binding=4,rgba8) uniform readonly image2D base_color_a;
#if FAST_KIND != 2
layout(set=0,binding=5,rgba32f) uniform readonly image2D ris_luma_stats;
#endif
#if FAST_KIND == 2
layout(set=0,binding=6,rgba16f) uniform readonly image2D firefly_filtered_specular;
#endif
layout(set=0,binding=20,rgba16f) uniform writeonly image2D FAST_RESULT;
vec3 fastMaterial(vec3 N,vec3 R,vec3 L,vec3 f0,float metal) {
    vec3 V=reflect(-R,N); vec3 h=L+V;
    float vh=dot(h,h)>1e-10 ? clamp(dot(V,normalize(h)),0.0,1.0) : 0.0;
    float f=spatialPow5(1.0-vh);
#if FAST_KIND == 0
    return vec3((1.0-metal)*0.96*(1.0-f));
#else
    return mix(f0,vec3(1),f);
#endif
}
void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(any(greaterThanEqual(p,ubo.ubo.res)) || ubo.ubo.spatial_fast==0u) return;
#if FAST_KIND == 2
    if((ubo.ubo.renderer_flags&RENDERER_FLAG_REFLECTION_RECONSTRUCTION)==0u) {
        vec4 original=imageLoad(firefly_filtered_specular,p);
        uvec4 data=imageLoad(FAST_PACK_IN,p);
        imageStore(FAST_RESULT,p,vec4(original.rgb,encodeReflectionLength(uintBitsToFloat(data.w))));
        return;
    }
#endif
    uvec4 c=imageLoad(FAST_PACK_IN,p); float depth=fastDepth(c);
    vec3 N=fastUnoct(c.x>>16),R=fastUnoct(c.z); float alpha=fastRough(c)*fastRough(c);
    vec2 rm=imageLoad(material_rmxx,p).rg;
    vec3 f0=mix(vec3(0.04),SRGBtoLINEAR(imageLoad(base_color_a,p).rgb),rm.y);
#if FAST_KIND == 2
    if((ubo.ubo.renderer_flags&RENDERER_FLAG_SEPARATED_REFLECTION)!=0u) f0=vec3(1);
#endif
    vec3 sum=imageLoad(FAST_COLOR_IN,p).rgb*fastMaterial(N,R,fastUnoct(c.y),f0,rm.y);
    float total=1.0, confidence=fastConfidence(c);
    bool enabled=depth>0.0;
#if FAST_KIND == 2
    enabled=enabled && (ubo.ubo.renderer_flags&RENDERER_FLAG_REFLECTION_RECONSTRUCTION)!=0u;
#else
    enabled=enabled && ubo.ubo.direct_ris_spatial!=0u;
    vec4 center_stats=imageLoad(ris_luma_stats,p);
#endif
#if FAST_KIND == 0
    float radius=ubo.ubo.direct_ris_diffuse_radius;
#else
    float radius=ubo.ubo.spatial_fast_radius;
#endif
    enabled=enabled && radius>=1.0;
    float angle=2.0*kPi*uintToFloat01(xxhash32(uvec4(uvec2(p),ubo.ubo.random_seed,0x706f6973u)));
    mat2 rotation=mat2(cos(angle),sin(angle),-sin(angle),cos(angle));
    if(enabled) for(int i=0;i<8;++i) {
        ivec2 q=p+ivec2(round(rotation*poisson[i]*radius));
        if(any(lessThan(q,ivec2(0))) || any(greaterThanEqual(q,ubo.ubo.res))) continue;
        uvec4 s=imageLoad(FAST_PACK_IN,q); float sd=fastDepth(s);
        if(!(sd>0.0)) continue;
        vec3 sn=fastUnoct(s.x>>16);
        // Existing specular depth/normal/roughness gate, evaluated on packed data.
        float w=1.0-smoothstep(0.2,0.5,abs(sd/max(depth,1e-5)-1.0));
#if FAST_KIND == 0
        w*=float(dot(N,sn)>=0.9);
#else
        w*=1.0-smoothstep(0.0,mix(0.005,0.25,alpha),1.0-dot(N,sn));
        float sa=fastRough(s)*fastRough(s);
        w*=1.0-smoothstep(0.1,0.7,abs(sa-alpha)/max(alpha,0.02));
#endif
#if FAST_KIND != 2
        vec4 stats=imageLoad(ris_luma_stats,q);
#if FAST_KIND == 0
        w*=directVarianceWeight(center_stats.xz,stats.xz);
#else
        w*=directVarianceWeight(center_stats.yw,stats.yw);
#endif
#endif
        if(w<=0.0) continue;
        if(!fastValid(s)) { total+=w; confidence+=w*fastConfidence(s); continue; }
        vec3 L=fastUnoct(s.y); float receiver;
#if FAST_KIND == 0
        receiver=max(dot(N,L),0.0);
#else
        float cone=float((s.z>>16)&63u)*(0.5*kPi/63.0);
        receiver=spotPhongAligned(max(dot(R,L),0.0),alpha,cone);
#endif
        float source=fastUnresponse(s.y>>23);
        float gain=2.0*receiver/max(receiver+source,1e-6); w*=gain;
        sum+=imageLoad(FAST_COLOR_IN,q).rgb*fastMaterial(N,R,L,f0,rm.y)*w;
        confidence+=w*fastConfidence(s); total+=w;
    }
#if FAST_KIND == 2
    float a=encodeReflectionLength(uintBitsToFloat(c.w));
#else
    float a=confidence/max(total,1e-6);
#endif
    imageStore(FAST_RESULT,p,vec4(clamp(sum/max(total,1e-6),vec3(0),vec3(65504)),a));
}

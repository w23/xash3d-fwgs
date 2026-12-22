# Lighting passes

`rt_disable_blending_for_bounces 1` skips the additional legacy blend ray query
for secondary diffuse transport, including light-cache bounces, and reflections
with source roughness greater than 0.05. Only the `lc_reflection` pass retains
additive/glow and mix coverage for sharp reflections (roughness <= 0.05).
Diffuse bounces and cached secondary reflections in the primary transparency path
skip blending at every roughness; the latter also skip their decal query.
Set 0 to restore secondary blending for
all roughness values. Primary visibility and water-interface transport are
unchanged. Toggling the setting invalidates accumulated lighting history.

## Area Light LOD

`rt_area_lod 1` (default) selects the ordinary direct LTC graph, overriding
`rt_restir` and `rt_projected_sampling` without changing their saved values.
Every light in the existing visibility/cluster lists is still evaluated; there
are no light reservoirs. Environment and `full_direct` lights (flashlight) always
retain the original shading and shadow sampling and bypass the brightness cutoff.
Secondary lighting also retains the original evaluator.

The radius is `sqrt(area / rt_area_lod_threshold)`. The default threshold is
`0.05`; lowering it extends full LTC. The CPU conservatively places lights whose
radius intersects the cluster first, preserving coherent heavy work where possible.
Between `0.75R` and `R`, smoothstep-weighted blue-noise dithering chooses either
the complete original LTC/shadow path or the distant path. Only one is evaluated;
there is no probability compensation because this is a mixture of two shading
models. The selector uses a separate texture location from the shadow variates
and a per-light shift. Beyond `R`, no polygon vertices are read.

Distant diffuse uses the projected emitter area, the receiving cosine and inverse
square distance. Distant specular maps the apparent solid angle through the local
LTC Jacobian and approximates the transformed footprint by a spherical cap. This
keeps finite-size highlights without an edge integral. Polygon `area` is twice
the geometric area: the approximation accounts for this and preserves the
existing polygon diffuse scale and point-light specular octagon scale.
The equal-area cap loses elongated emitter shapes, especially for sharp highlights.

`rt_area_lod_shadow_disk 0` (default) traces distant shadows to the source center.
Set it to `1` for uniform equal-area disk sampling in the polygon's plane, or
the existing visible-cone sampling for spherical lights. Neither distant option
walks the polygon's triangles. Full LTC keeps its original surface shadow samples;
the same dither therefore transitions both shading and visibility sampling.

`rt_area_lod_shadow_threshold 0.001` skips a local light when the largest RGB channel
of its unshadowed diffuse plus specular contribution is at or below the threshold.
This check happens before shadow-point generation and tracing, for both full and
distant choices. It is an intentional contribution cutoff, not an unshadowed-light
fallback; `0` disables positive-contribution rejection. Changing any of these
controls invalidates accumulated lighting history.

Set `rt_area_lod 0` to restore the previous pipeline selection and LTC behavior.
The new runtime branch is uniform when disabled; radius calculations and the
extra dither texture fetch are skipped.

## ReSTIR naming

`restir` names the stochastic direct-lighting pipeline, its passes, reservoir
histories and spatial reconstruction resources. The graph variant is `restir`
and its compiled file is `rt_restir.meat`.

Console controls formerly prefixed `rt_direct_ris` now use `rt_restir`;
the near-light cutoff is `rt_restir_light_threshold`. Shared reconstruction
controls are `rt_restir_spatial_fast`, `rt_restir_spatial_fast_radius`,
`rt_restir_spatial_fast_bilateral`, `rt_restir_spatial_fast_firefly_sigma`
and `rt_restir_poisson_temporal`. These shared controls retain their existing
effects on reflection reconstruction. `rt_restir_permutation` remains the
direct-light reservoir permutation control. Defaults and behavior are unchanged.
Old console names are not aliases; update saved configs to the new names.

General renderer controls retain their names: `rt_disable_reprojection` bypasses
radiance accumulation, while `rt_projected_sampling` also chooses the mandatory
near-light sampler. `rt_spatial_reconstruction` controls reflection reuse.
Indirect diffuse and reflection paths keep their distinct GI/reflection names.
RIS still denotes the resampled importance sampling operation in algorithm comments.

`rt.json` builds three direct-lighting variants. Changing `rt_restir` or `rt_projected_sampling`
loads the selected variant and invalidates temporal history. The bypassed passes
and their branch-local images, including history, are absent from that graph.

- Direct: LTC lookup + frame-shifted joint-UV blue noise, followed by shadow preparation,
  Heitz noise, noise smoothing, horizontal and vertical shadow filters. Preparation
  encodes the correlated estimates once per pixel, outside the filter tap loops.
  The noise estimator reads separate diffuse/specular lighting signals with
  analytic illumination, revealage, the compositor's
  previous-frame exposure and sRGB output curve applied. Values are clamped to
  the visible [0,1] range for noise estimation only. Thus shadow noise revealed
  by increased exposure increases the filter footprint. Other lighting/emissive
  contributions are omitted from this visibility approximation; shading changes
  can also increase the estimated noise, but analytic shading is never blurred.
  Material color is excluded so texture edges do not alter the shadow footprint.
  Along each valid line segment, the noise estimator subtracts the gradient
  variation explained by a single transition. A 3x3 box average smooths the
  remaining noise estimate, and the Gaussian sigma scales linearly with it.
  The vertical filter reprojects and accumulates the normalized shadowed and
  unshadowed estimates in linear space for each lobe, with up to four frames of
  effective history. A surface-validated bilinear footprint and a current-frame
  shadow range reduce stale history. The resulting ratio modulates current
  analytic lighting at the center pixel. Specular visibility samples use each
  light's analytic LTC contribution as their weight, keeping colored lights
  consistent with the final sum. This approximates specular-weighted penumbrae
  with area-averaged visibility.
- Projected direct: `rt_projected_sampling 1` uses projected solid angle for
  polygon lights and stochastic visible-disc sampling for point lights. It
  re-evaluates one history donor per `3×3` block with the donor's original random
  vector. Filtered temporal gradients control separate diffuse and specular
  histories with bilinear surface reprojection. The default of `0` selects LTC
  and Heitz. See [the implementation plan](PROJECTED_DIRECT_ASVGF_PLAN.md).
- Each variant binds its own diffuse and specular results directly to the
  compositor and the diffuse GI anti-lag gate.
- Cache: CPU uploads surface ranges on initialization and brush transforms each
  frame. GPU clear/raster passes prepare the lightmap geometry, then point and
  polygon passes refresh its direct diffuse SH. A blue-noise ray pass records
  lightmap hits, four SH transfers reuse those hits, and a final pass combines
  current direct SH with indirect SH accumulated at the same lightmap texel.
  The combined SH is shared by diffuse GI, reflection and primary transparency. Four rays
  sample a 2x2 joint UV blue-noise block per texel, with one shared random shift
  per frame. Indirect history is set in `lc_bounce_cache_config.glsl`. The cache retains its
  512x512 cache for lightmap page zero and its studio-model lightmap lookup.
  Spotlights use the uploaded surface-to-light direction, matching direct lighting.
  Environment lights (sun) use sky visibility; on a miss, alpha-tested occluders
  are checked across the full ray interval.
- Diffuse GI: full-resolution `lc_bounce` → firefly rejection → Poisson
  reconstruction and SH formation → temporal reprojection of SH coefficients →
  two switchable bilateral SH blur passes → SH projection onto the shading normal
  from the normal map. The compositor reads that resolved irradiance directly.
  There is no temporal accumulation of resolved diffuse RGB.
  Each screen-space GI sample traces one segment and shades its hit with the
  combined lightmap. Both cache and screen-space GI sample the skybox on
  a sky brush. Ray misses and other hits without a cache texel contribute zero.
  SH history uses a bilinear previous-frame footprint validated against geometric
  normals and previous surface positions, with explicit age and frame stamps.
  Normal maps do not gate or modify the coefficient history. The 8-frame
  accumulation is stored before spatial blur, so blur never feeds back into it.
  A separate unaccumulated direct-diffuse luminance history follows the same
  validated SH footprint. Strong absolute and relative changes shorten SH
  history, reaching an immediate reset for large flashes/on-off transitions.
  This perceptual anti-lag gate is symmetric for brightening and darkening;
  small changes near black are suppressed by an absolute threshold. Thresholds
  are defined in `diffuse_gi_sh_temporal.comp` in linear, unexposed lighting units.
- Reflections: full-resolution `lc_reflection` → firefly rejection → spatial
  reuse → reflection radiance history with parallax validation. This separate
  lobe retains the source-branch ASVGF accumulation/variance code. Its defaults
  live in `indirect_temporal_config.glsl`, keeping the CPU UBO small.
  Sky brushes and misses return skybox radiance with the same exposure as the
  primary sky. They retain zero hit distance/identity for environment history.
- Transparency: `primary_ray` follows one transmitted path and writes the first
  opaque hit to the full-resolution G-buffer. Its final segment supplies the
  view vector for direct lighting and reflection tracing. Each translucent
  interface uses emission and one reflected ray shaded from the cache or skybox.
  Positive `refraction_ior` splits the transport into dielectric reflection and
  transmission by Fresnel. Legacy alpha and decal coverage add cached diffuse
  lighting and reuse the reflected ray's radiance when their surface has no
  cache entry. Opaque decal coverage stops transmission and covers underlying
  emission. Vanilla face culling and two-sided liquid and physical interfaces
  follow the material rules in `../ray_materials.md`.
  The pass accumulates premultiplied linear radiance and opacity, including fog
  along the ray, in a full-resolution RGBA16F image. The compositor blends it
  over the normally lit G-buffer or the sky before exposure. Existing reprojection,
  denoising and reservoir reuse for the opaque hit use their original algorithms.
- `mix_direct` initializes the linear HDR opaque color after direct lighting.
  `mix_diffuse_gi` and `mix_reflection` add their resolved lobes immediately
  after each branch. The mixes apply material weighting and select the lobes
  used by debug views.
- `postprocess.comp` composites translucency and emission, meters exposure
  and generates the bloom source from the accumulated opaque color.
  `bloom_composite.comp` applies bloom and the output curve.

`rt_bounces 0` disables screen-space diffuse GI and positive values enable it.
`rt_denoise_gi_by_sh` and
`rt_spatial_reconstruction` default to 1; existing saved values are respected.
Set both to 1 when testing the complete spatial denoising chain with an old
configuration.

- `vk_gi_sh_blur 0` bypasses both rotated SH blur
  dispatches; irradiance resolve reads the pre-blur SH signal instead.
- `rt_gi_poisson 0` independently disables spatial Poisson reconstruction.
- `rt_gi_sh_temporal` defaults to 1 and controls coefficient history before blur.
  Existing saved values are respected; 0 copies current SH through this stage.
- `rt_disable_reprojection 1` bypasses SH reprojection, reflection radiance
  accumulation, and both direct histories. Analytic direct uses a static noise
  mask in this mode. Path reservoir reuse remains separate.

Temporal histories reset when the resolution or signal settings change.
The analytic shadow noise estimator and final compositor share previous-frame
auto exposure. Projected direct history uses linear radiance before exposure.

## Experimental near light + temporal ReSTIR

`rt_restir 1` (default) selects a separate graph (`rt_restir.meat`). Its residual
direct light uses LTC lobe spatial reconstruction and confidence-driven temporal
radiance accumulation. There is no Heitz or SH direct-light denoising.
Reservoir reprojection reuses the existing GI/reflection
donor maps, including their swaps and duplicate-donor removal. `rt_restir 0` restores the
original graph. Indirect lighting and volumetrics keep their existing paths.

Each cluster has separate mandatory prefixes for point/spot and polygon lights.
The CPU conservatively intersects the cell AABB with a sphere, additionally
rejecting cells wholly behind a polygon's emitting plane or a spot's forward
hemisphere (for cones no wider than a hemisphere). It partitions only the GPU
upload, preserving the CPU's static/dynamic list boundaries and the full tail.

The split radius is `sqrt(area / rt_restir_light_threshold)`. Polygon area is
the uploaded area; spherical/spot lights use their projected disk area
`pi * emitter_radius^2`. This is a geometric threshold relative to the emitter's
brightness, independent of intensity, material and exposure. The mandatory
mask is one through 75% of the radius, then smoothly falls to zero at the radius.
The residual uses exactly its complement in both selection and final shading.
Sun/environment lights and flashlights are evaluated fully outside reservoirs.

The mandatory sampler is projected solid angle / visible disk when
`rt_projected_sampling 1`; `0` or `2` uses LTC. Residual shading always uses LTC.
These are different lighting approximations, so projected/LTC transitions can
show their approximation differences even with complementary masks. Mode `2`
is an explicit LTC choice for this experiment; outside it the existing boolean
interpretation of `rt_projected_sampling` is unchanged.

Each pixel draws 16 random light candidates with replacement from the union of
both cluster lists and updates separate diffuse/specular reservoirs. The proposal
PDF is `1 / cluster_light_count`, so each streaming mass is `target / PDF`.
Zero-weight proposals still count toward the 16 fresh proposals. There is no full
cluster traversal to evaluate candidate targets. Diffuse targets omit the
receiver normal. Specular targets use the shading normal, broaden GGX by the
emitter's angular footprint, and clamp selection roughness from below. A small
positive specular floor retains support when a light's center misses a narrow
highlight. Final lighting retains the material's original roughness.

The graph executes six separate compute passes, in order:

1. `restir_reproject`: read diffuse/specular donors from the shared
   `lc_path_reproject_shuffled` map, then repair the saved light ID
   using its center hash and adjacent IDs, and re-evaluate the selected target.
   Provisional confidence resets a reservoir when its brightness target changes
   by more than `rt_restir_confidence_ratio * previous_target` in either
   direction (default 0.3, allowing 0.7..1.3 times the previous brightness).
   Otherwise its full proposal count is retained. There is no continuous M
   damping or additional direct-specific depth/normal/cluster-membership test. Each lobe
   independently restarts with probability `1 / rt_restir_history` per update
   (default `1/2000`). Changing this cvar changes the probability without forcing
   a history reset.
2. `restir_candidates`: stream `rt_restir_candidates` stochastic light proposals (default 16) into each
   reprojected reservoir, using mass `target / proposal_pdf`. Every proposal,
   including a zero-weight one, increments M. Normalize with `W=sum/(M*target)`.
3. `restir_shade`: evaluate mandatory lighting and shade the two selected
   residual lights with LTC and shadow rays. Matching selections share shading.
   Mandatory lighting is stored separately. Residual outputs contain the weighted
   unoccluded LTC lobe, the actual visibility-ray direction/distance and separate
   binary visibility, including blocked rays.
4. Prepare and firefly-filter both lobes, then use `restir_statistics` to compute
   current 3x3 luminance means and variances
   for diffuse/specular residual light, excluding mandatory lighting.
5. `restir_spatial`: reconstruct diffuse/specular lobes and confidence with
   the same weights and normalization using the eight-tap rotated Poisson pattern.
6. `restir_temporal`: bilinearly reproject radiance history using the projected
   direct-light 2x2 geometry-validated footprint and renormalize valid taps.
   Use projected's adaptive history rule with a ReSTIR limit of 256 frames, independently per
   channel. Add current mandatory lighting only after temporal accumulation.

Historical mass is `target_current * W_previous * M_previous`. There is **no
hard cap** on M or reservoir age. The 2000-update history is a statistical
lifetime from the `1/2000` restart probability, not a clamp. A reservoir can
survive longer. History stores IDs, normalization, proposal counts, center
hashes, targets and the persistent vec2 source sample. A separate history image
stores each lobe's binary visibility and ray validity. Accumulated output color
is kept only in the separate radiance history. An invisible selected light
remains in the reservoir.

The shared `lc_path_reproject` and `lc_path_shuffle` passes execute before
ReSTIR reprojection. Specular reads the full-resolution reflection donors in ZW.
Diffuse reads full-resolution GI donors in XY at the same pixel, with no
coordinate scaling or 2x2 donor replication. GI path tracing, both path histories,
firefly rejection and SH reconstruction inputs are full-resolution as well.
Invalid donors produce fresh-only reservoirs;
there is no fallback to the unshuffled map.

The existing map generator's geometry validation, reflection roughness checks,
swaps, and local duplicate removal are reused unchanged. Direct ReSTIR adds no
new donor validation rules. Both channels are generated when the ReSTIR graph
is active, including with indirect GI/reflections disabled. With ReSTIR off,
the existing enable conditions for the two channels are retained.

Bounds and version/frame stamps guard history accesses. Invalid or removed
light IDs cannot be dereferenced. If neither adjacent ID matches the saved hash,
the original ID is retained. No cluster-wide restart is performed when dynamic
lights change the list. No visibility rays are present in the first two compiled
ReSTIR stages.

### Experimental direct LTC lobe reconstruction

With `rt_restir_spatial 1`, residual specular uses LTC for a white metal:
F0=1, original material roughness, unchanged LTC transform/integral. Thus no
source-material tint or angular Fresnel is baked into RGB. Diffuse stores
its existing geometric LTC integral without ltcDiffuseAmplitude. Both signals
include the complementary near mask and reservoir W. Binary diffuse/specular
visibility is stored separately in `temporal_restir_visibility`, including occluded rays.

Shade stores Schlick k = 1 - (1 - V.H)^5 in alpha for each selected ray.
Ray distance indicates validity even at k=0. Both gathers use donor k with
receiver mix(1, F0, k) for specular and 0.96 * (1 - metallic) * k for diffuse.
The full gather transfers the endpoint for directional compatibility only. Specular
uses reflection's roughness/distance screen radius, angular Phong spot footprint,
bounded symmetric response gain and response-weight normalization. These functions
and constants are shared with reflection. The material factors are applied to
each contribution separately from gain normalization so they are not canceled.
Diffuse uses a cosine lobe with the same bounded symmetric gain/normalization,
a fixed 12-pixel radius, and the receiving material's diffuse transmission factor.
Diffuse base color remains applied once in the existing compositor.

In the full gather, lobes whose current light ID matches the center use a shared
visibility estimate. Accumulate unweighted visibility sums and ray counts inside
1.0, 0.75 and 0.5 of the reconstruction radius, including the center and blocked
rays. Choose the smallest radius with at least three accepted rays; if none
qualifies, blend these lobes into the common sum with their individual visibility. Same-light lobes still blend over the full
radius. Other emitters retain their own per-sample visibility. The eight-tap
Poisson pattern, donor geometry tests and lobe normalization are unchanged.

Diffuse surface acceptance uses the existing GI geometry-normal/tangent-plane
test. Specular uses reflection's depth, shading-normal, roughness and mutual-horizon
weights. Reflection hit-bounds/dedup heuristics are not used: direct lobes can
come from different emitters. Accepted zero-valued shadow samples and empty
proposals remain in normalization. No extra visibility rays, SH conversion,
or firefly rejection are added by this experiment.

ReSTIR shading confidence uses paired unshadowed LTC relighting. The shade pass
stores physical diffuse/specular luminance for the selected emitters in
`temporal_restir_shading`, without reservoir W or visibility. Reprojection
re-evaluates those same emitters using the previous material and normals,
displaced previous position and current view, as in `PROJECTED_RELIGHT`.
Probes use `lc_path_reproject_direct` before deduplication and permutation;
random restarts and fresh winning candidates do not modify their confidence.
The relative gradient formula is shared with projected confidence:
`confidence = 1-clamp(abs(Lnew-Lold)/max(Lnew,Lold,1e-5),0,1)`.
Both probe evaluations use material-shaded LTC, even when spatial reconstruction
uses white lobes. Relighting adds analytic evaluations but no shadow rays.

Historical visibility only masks probe relevance: a previously occluded emitter
leaves shading confidence at 1. Visibility changes do not feed confidence, and
current probe visibility is not tested. Missing/empty historical probes also
leave confidence at 1; geometric radiance-history rejection still applies.
Only the selected historical emitters are probed, so changes to other emitters
can remain undetected. Light-ID repair retains the existing center-hash heuristic.

Spatial uses exactly the projected a-trous luminance/variance weight expression:
`sigma = 3*sqrt(var_center + var_neighbor) + 0.02*max(mean_center, mean_neighbor) + 1e-4`,
`w_luma = exp(-abs(mean_center - mean_neighbor)/sigma)`.
This multiplies the existing spatial surface/lobe weights equally for radiance
and confidence. Unlike projected's block gradient chain, ReSTIR measures full-resolution
geometry-weighted 3x3 firefly-filtered residual statistics and uses this factor in its existing
Poisson gather. No relighting pass, separate variance reset rule, temporal moments,
history color clamp or new temporal brightness threshold is added.

Spatial gathers relighting confidence according to the probe contribution:
`sum(wi*Ai*Ci)/sum(wi*Ai)`, including the center with `wcenter=1`.
`Ai=Vold*Wold*max(Lold,Lnew)`; the old reservoir W is held fixed and only scales
spatial importance, never the relative luminance gradient. Importance is stored
in the confidence image ZW channels, saturated to FP16 range. Always-hidden,
black and missing probes have zero importance; an all-zero footprint returns 1.
The old ID is relit even if the reservoir has restarted or selected a new ID.
Its old visibility is assumed unchanged; no second shadow ray is traced.
Temporal reads the spatial result independently per channel without a threshold
remap. Unlike projected, no separate gradient a-trous/dilation is used. The confidence image
uses FP16 rather than UNORM8 to retain small luminance changes.
`rt_restir_temporal_reset_threshold` is bypassed. The exact projected accumulation formula is shared in
`direct_temporal_accumulation.glsl`: `age=min(previous_age,255)`,
`weight=confidence*age/(1+age)`, `new_age=1/(1-weight)`.
Confidence 0 therefore discards history immediately; partial spatial confidence
shortens effective history. This 256-frame ReSTIR radiance limit does not affect reservoir M
or its statistical 2000-update lifetime. Histories have frame/version stamps;
invalid taps are rejected and remaining bilinear weights renormalized.
`rt_restir_temporal 0` or `rt_disable_reprojection 1` bypasses radiance history
while preserving reservoir reuse. Disabling spatial also bypasses radiance history.

`rt_restir_spatial 0` restores the original material-shaded LTC ReSTIR path;
near and residual are combined before half-float storage, as before. This bypass
allows comparison without changing reservoir selection/history. Non-ReSTIR graph
variants keep their original shading and denoising.

Controls (defaults):

- `rt_restir 1`: enabled by default; 0 restores the non-ReSTIR graph.
- `rt_restir_candidates 16`: fresh proposals per update (integer 0..65535);
  0 retains history reuse without new light proposals.
- `rt_restir_temporal 1`: temporal residual radiance accumulation; 0 uses spatial only.
- `rt_restir_temporal_reset_threshold 0.5`: currently bypassed by paired LTC confidence.
- `rt_restir_spatial 1`: enable the experimental lobe gather; 0 bypasses it.
- `rt_restir_diffuse_radius 12`: diffuse Poisson radius in pixels; 0 uses center.
- `rt_restir_specular_radius_scale 1`: multiplier on reflection's computed
  specular radius; 0 uses center.
- `rt_restir_light_threshold 0.25`: smaller values enlarge the mandatory radius.
- `rt_restir_roughness 0.35`: minimum selection roughness, not final roughness.
- `rt_restir_confidence_ratio 0.3`: allowed relative brightness deviation
  from the previous target; 0.3 means +/-30%, including the boundary.
- `rt_restir_history 2000`: mean lifetime in reservoir updates. Fractional
  values are accepted; values below 1 use 1 (restart every update). No hard cap
  on age or M is applied.

Build with `python waf build`; deploy the renderer and all three `.meat` files
together because the shared cluster layout changed.

Build from the repository root with `python waf build`.

## Storage images

Sebastian reflects each active shader and records the first and last pass that
binds each image. Two temporary images can use the same physical image when
their intervals are disjoint and their formats and extents match. Each
`prev_*` image and its current-frame partner normally keep their own
allocations. `$images.single_history` lists history outputs that can be
overwritten on the same image. List only outputs that write every readable
texel or invalidate omitted texels through a frame stamp. Reads before the
first write use the persistent image directly. Later reads use a copy taken
just before that write. Snapshot images share the regular temporary pool.
Use `$images.persistent` for other cross-frame state such as the lightmap G-buffer.

`$images.extents` defines fixed sizes or per-axis frame divisors. Divisions
round up, and `tiles` can multiply the resulting dimensions for packed images.
Passes can select a named extent with `dispatch`. For a count before and after
pooling, run Sebastian with `--image-stats` and the desired `--variant`.

## HDR bloom

`rt_bloom` defaults to 1; 0 preserves the original display conversion and bypasses
bloom contribution. `rt_debug_display_only BLOOM_SOURCE` shows the thresholded
source, and `BLOOM` shows the halo alone. Existing debug views bypass bloom.

All tuning lives in `bloom_config.glsl`: threshold, soft knee, intensity, tent
radius, active level count (1..5), normalized level weights, and separate emission,
lighting and sky weights. Defaults are 1.0 for emission and 0.5 for lighting/sky.
The soft bright pass operates separately on exposed emission and material-shaded
lighting, after revealage. Sky is identified by nonpositive primary hit distance.
Legacy additive sprites remain composited in sRGB and do not feed bloom.

The compositor initially writes the full-resolution RGBA16F source to
`bloom_a`. The other ping-pong image, `bloom_b`, is half-width.
Five 13-tap downsample passes pack floor-sized levels (1/2 through 1/32) vertically
into the two ping-pong images. Four tent upsample passes reconstruct level zero.
Each pass copies earlier levels needed by later passes to the opposite image;
there is no in-dispatch read/write aliasing. Sampling clamps to each rectangle,
including at odd resolutions. Tiny render targets automatically reduce the level
count. Inactive levels are skipped, with earlier rectangles copied through so
the final result always resides in `bloom_b`. Pyramid passes dispatch over the
half-width atlas, and invocations outside useful rectangles exit.

The final pass adds bloom to exposed linear HDR, converts to sRGB, then performs
legacy additive blending. Auto-exposure continues metering the unexposed scene,
without bloom feedback. There is no new tone mapper or temporal bloom history.

## Procedural wave controls

Material `wave_scale` (0.01..100) multiplies wavelength and height together,
preserving normal slope. `wave_strength` (0..10) multiplies slope; zero disables
procedural waves while retaining any material normal map. These are authored in
`.mat` patches and passed directly to the shader, with no global cvar multipliers.
The primary transparency signal is composited without temporal history.

## Experimental packed fast spatial reconstruction

`rt_restir_spatial_fast 1` selects separate eight-tap gathers
for ReSTIR diffuse, ReSTIR specular and reflection. Diffuse uses
`rt_restir_diffuse_radius` (default 12); specular and reflection use
`rt_restir_spatial_fast_radius` (default 7). This caps both adaptive projected
footprints after applying the direct specular radius scale where applicable. Set the fast switch to 0 to use the previous gathers.
Each channel has its own prepare pass and packed RGBA32UI image (16 bytes per
pixel) plus RGBA16F radiance. Prepare shares block samples within each workgroup.
Inter-pass resource synchronization is handled by the graph as usual.

The first three packed words carry FP16 view depth, dithered oct8 shading normal,
oct8 sample direction, five-bit roughness (0..1 for reflections, saturated at 0.5 for ReSTIR), binary confidence,
validity, eight-bit log source response, oct8 reflection vector and six-bit angular
cone width. Log response is log2(1+x)/16 quantized to 255 levels, covering 0..65535.
The fourth word retains full ray length for reflection temporal compatibility.
Radiance stays separate. ReSTIR prepare applies visibility before storing radiance;
there are no light IDs or separate shadow visibility reconstruction in fast mode.

Reflection tracing and reservoir selection use a white conductor (F=1). The
stored RGB already includes the white BRDF*cos/pdf estimator and reservoir W;
neither receiving-surface color nor its Fresnel is baked into this RGB. No
Phong response is multiplied into RGB during prepare or reconstruction.
Schlick base-color influence `k = 1 - (1 - V.H)^5` is computed for the selected
ray and stored in lobe alpha. `reflection_reuse_radiance` and its split images
instead encode alpha as `1+k`, reserving zero for invalid samples. Both firefly
stages suppress RGB outliers only and preserve this metadata.

Both gathers reuse the donor direction without endpoint correction. Each
sample is shaded as `white_rgb * (k * F0_center + 1 - k)` before summing, where
`F0_center = mix(0.04, linear_base_color_center, metalness_center)`. Phong
overlap supplies a scalar compatibility weight to both numerator and denominator;
Fresnel, PDF and W never enter that weight. A center-only bypass uses the same
filtered lobe and the same material expression, including mirrors and sky.
The existing final luminance limit runs after reconstruction/material shading.
The mix pass adds the result without a second material tint, also when the
legacy separated-reflection flag is enabled. ReSTIR keeps white LTC lobes.
Depth/normal/roughness gates use packed values; ReSTIR retains the rational variance
weight and filters confidence with the same weights as radiance. Material values
are read only at the receiver. Changing fast mode resets temporal histories.

Fast firefly rejection uses an upper-only mean + sigma*standard-deviation clamp.
`rt_restir_spatial_fast_firefly_sigma 1` is the default; smaller values are stricter,
and 0 clamps to the outer-ring mean. Prepare also writes a half-resolution auxiliary
signal: mean luminance of each 2x2 block and packed geometry from its first surface.
The firefly pass reads 12 blocks in a 4x4-block ring (8x8 pixels), excluding the
central 2x2 blocks (4x4 pixels). Pixel parity shifts the footprint to keep the
excluded region near the receiver and always exclude its own block. The existing
packed depth/normal/roughness gates use the block representative. Sigma is computed
from block means, deliberately reducing the influence of intra-block outliers.
Only this auxiliary signal is averaged; the original receiver RGB is uniformly
scaled. All three channels preserve k. Both direct gathers consume filtered RGB,
including mirror fallback. Full mode filters unoccluded RGB before its separate
visibility estimate. Raw material-shaded ReSTIR bypasses rejection.
The fast rejection follows prepare and the initial reflection firefly pass;
reconstruction and its bypass both consume its output, so switching the gather
does not switch the rejection stages. Other fast channels reject after prepare.
Spatial output feeds temporal directly; no post-spatial firefly or a-trous passes are added.
The existing bilateral stays after temporal, with its surface-color gate.

Indirect diffuse uses `lc_bounce` -> `bounce_firefly_prepare` -> `bounce_firefly`
before Poisson spatial reconstruction and SH conversion in `indiff_sh_init`.
The half-resolution prepare pass averages auxiliary
luminance over 2x2 blocks, including only in-bounds pixels at odd image edges.
Rejection uses the same parity-shifted 12-block ring and central 4x4 exclusion as
the fast path, with an upper-only mean + one standard deviation threshold. The
original indirect diffuse RGB is scaled uniformly; alpha is preserved. The global
firefly rejection flag still bypasses clamping. This replaces the previous
16-pixel ring with a mean + two standard deviations threshold; the non-fast
reflection rejection keeps its existing sampling and threshold.

## ReSTIR permutation sampling

After `lc_path_shuffle` resolves duplicate donors, `restir_rotate_donors`
creates a separate direct-ReSTIR donor map.
`RTXDI_ApplyPermutationSampling`, it adds a frame-uniform 2D offset in 0..3,
XORs both previous-frame pixel coordinates with 3, then subtracts the offset.
Invalid input donors remain invalid; pairs crossing viewport edges stay fixed.
Diffuse is permuted without a normal test. Specular only permutes pairs whose
previous-frame shading normals satisfy the symmetric dot threshold in
`restir_permutation_config.glsl` (default 0.98). No position, depth, roughness,
light-target or reservoir-confidence gate is added here. The reservoir update
continues to re-evaluate confidence as before. GI and reflection path reuse keep
the original shuffled donor map. Saved UV and previous visibility are loaded
from the newly selected direct-ReSTIR donor, together with its reservoir.
## Fast post-spatial bilateral

`rt_restir_spatial_fast_bilateral 1` enables one 5x5 filter (kernel radius 2) after each
fast spatial gather: ReSTIR diffuse, ReSTIR specular and reflection. Set 0 to pass through.
All 25 footprint samples have equal spatial weight; there are no Gaussian weights,
exp/pow gates or dilated a-trous steps. Surface gates read the existing packed
uint data: depth, oct8 shading normal and, for specular, five-bit roughness.
Parameters are in `spatial_fast_bilateral_config.glsl`: normal dot cutoff 0.98,
relative view-depth cutoff 1%, roughness fade 0.02..0.10. Specular/reflection also
use a linear albedo RGB Euclidean-distance gate with cutoff 0.2, reading the
already compact RGBA8 base_color_a image. Diffuse has no roughness/albedo gate.
ReSTIR confidence is normalized with the same weights as RGB; reflection alpha keeps
the center hit length. The result feeds existing temporal passes. Reference and
projected spatial paths are unchanged. Firefly suppression stays before spatial.

Fast denoising order is prepare -> firefly -> reconstruction -> temporal ->
bilateral -> composition. Temporal consumes reconstruction confidence directly.
Radiance histories retain temporal output before bilateral to avoid recursively
feeding spatial blur into temporal accumulation. ReSTIR bilateral filters residual
radiance, then adds current mandatory light. Reflection bilateral feeds composition;
its temporal metadata alpha is preserved. Reference/non-fast paths are unchanged.

## Stable spatial sampling controls

`rt_restir_permutation 0` (default) bypasses XOR-3 in the donor-map rotation
shader for both ReSTIR channels, copying the shuffled/deduplicated map.
Set 1 to restore permutation. GI/reflection path donor maps are unchanged.

`rt_restir_poisson_temporal 1` (default) uses the frame random seed for rotation.
Set 0 to use only pixel coordinates and the fixed Poisson stream tag: angles
differ between pixels but remain stable across frames. This applies to
fast gathers and reference ReSTIR/reflection spatial gathers. It does not change
reservoir candidate RNG, normal-encoding dither, or the deduplication pass.

Fast ReSTIR spatial confidence uses radiance-weighted normalization. Prepare stores
unoccluded luminance after the source material response in color alpha; RGB stays
visibility-multiplied. Firefly suppression scales alpha together with visible RGB,
but blocked samples retain unoccluded importance. The gather sums confidence times
importance times its transfer weight, and divides by summed importance times the
same weight. Invalid/zero-energy samples contribute no confidence mass; empty mass
produces confidence 0. Replacement and visibility-change confidence flags are
weighted this way together. Source-material luminance is a prepared approximation
of receiver contribution; the existing lobe transfer gain is included during gather.
Reference spatial reconstruction and reflection confidence behavior are unchanged.

## Mandatory direct lighting in the ReSTIR graph

Mandatory light now uses the original direct-light passes and their full existing
Heitz or projected denoising chain. The primary direct samplers apply the shared
`direct_light_radius.glsl` near mask to each light's intensity only in ReSTIR mode.
Heitz analytic, shadowed and unshadowed signals therefore share the same mask;
projected initial shading and relighting use the same mask automatically.
With ReSTIR, rt_projected_sampling=1 selects projected; other values select Heitz.
Non-ReSTIR graph selection retains its existing semantics. The ReSTIR graph includes
both original chains; the existing renderer flag skips the inactive chain.
`restir_near_resolve` selects the denoised mandatory signal for composition.
The duplicate mandatory shading implementation has been removed from ReSTIR.
Candidate target and final residual LTC shading both retain 1-nearMask, using the
same shared radius formula. Sun and full_direct lights remain entirely mandatory.
Earlier descriptions of an unfiltered mandatory signal or a near sampler inside
the reservoir shading stage are superseded by this path.

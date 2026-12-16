# Projected direct lighting with A-SVGF confidence

## Rendering modes

Add `rt_projected_sampling` with a default of `0`. Mode `0` uses the existing
analytic LTC and Heitz direct-lighting path. Mode `1` enables projected solid
angle sampling for polygon lights and stochastic visible-disc sampling for
finite point lights. Evaluate the BRDF, including Fresnel, at the sampled light
direction. This mode is a stochastic reference for direct lighting, with
temporal filtering to reduce noise near emitters and on low-roughness surfaces.

Keep the passes in the render graph and use a renderer flag for early shader
exits in the inactive path. Give each branch its own intermediate outputs and
publish `direct_diffuse` and `direct_specular` through one producer. Apply the
new confidence and accumulation only to direct lighting.

## Why reusing `xi` works

`xi` is the vector of uniform random values supplied to the light sampler. The
seed is the integer used to generate that vector. Use the existing
`directLightXi(pixel, frame_seed)` helper to generate one `vec2` per texel and
pass it explicitly through `computeLighting()` to both light samplers. Each
light maps the same vector through its own geometry. The sample for a light
therefore remains independent of how many random numbers other lights would
have consumed or which earlier lights were skipped.

With the same surface point, normal, light geometry and `xi`, the sampler can
reproduce the same light direction and shadow ray. The polygon sampling basis
comes from the surface normal, and the point-light cone comes from the shading
point and emitter. Camera movement therefore leaves the light sample stable
for a fixed surface and emitter while the BRDF evaluates the new view vector.
A moving occluder can change visibility along that same ray. A moving emitter
can change the sampled direction, solid-angle weight and visibility. Keep the
original view-dependent polygon basis in the source as a reference.

Reusing `xi` correlates the two lighting estimates. The variance of their
difference is the sum of their variances minus twice their covariance. With
independent draws, a pair of very different values can come from an unchanged
scene. With the same draw and unchanged shading inputs, the two evaluations
should agree up to numerical and storage precision. The new full-resolution
frame still uses fresh samples. Only the sparse comparison reuses the old
draw. [Schied et al., §3.2](https://momentsingraphics.de/Media/HPG2018/Schied2018-AdaptiveTemporalFiltering.pdf#page=6)

## History G-buffer and sparse relighting

Keep the previous frame's raw projected direct, surface data and actual frame
seed. Use the current `geometry_prev_position` to locate the previous-frame
`2×2` footprint. Validate candidate taps against the previous hit plane using
world-space positions and the previous geometric normal, following
`diffuse_gi_sh_temporal.comp`. This rejects out-of-bounds taps, missing hits,
and occluder hits on a different plane from the predicted point.

For each current `3×3` block, randomly select one current texel with a valid
previous donor. Choose one integer donor tap for relighting and fetch its
position, packed normals, roughness, metalness, base color and raw lighting
without interpolation. The shader may store just the donor coordinate and
motion needed to recover those fields from the previous G-buffer. Blocks with
no valid pair contribute no gradient sample.

Estimate the donor's current position by adding the matched current hit's
world-space displacement to the donor's stored position. The displacement
is `P_current - P_previous_of_current`. This transfer is exact for static
geometry and translation, with an approximation on rotating or deforming
surfaces. Reuse the donor's material and normal data as stored and derive the
new `V` from the current camera and the relighting position. Material animation
is outside the comparison. This previous-frame gather is our adaptation of
the paper's sparse forward-projection scheme. [Schied et al., §3.1–3.3](https://momentsingraphics.de/Media/HPG2018/Schied2018-AdaptiveTemporalFiltering.pdf#page=5)

Re-evaluate direct at that point using the current lights and shadow queries,
with `xi` rebuilt from the **previous frame seed and donor texel coordinates**.
Share the shading routine, view-vector convention and shadow-ray origin offset
with the full-resolution pass.
The saved raw lighting tells us how that draw shaded last frame. Relighting
tells us how it shades now, so the difference measures a change in shading at
a matched point. Comparing against the current full-resolution texel would
also include its fresh draw and possibly different quantized surface data.
Compare both sides at matching storage precision, especially if raw direct is
stored in `RGBA16F`.

## Gradient reconstruction and temporal accumulation

Combine point and polygon contributions within each lobe, then compute the
signed luminance difference `delta = L_relit - L_previous` and the brightness
scale `scale = max(L_relit, L_previous)`. Build separate pairs for diffuse and
specular so a bright stable diffuse term cannot hide an obsolete highlight.
Use linear lighting values before exposure or tone mapping.

Reconstruct `delta` and `scale` on the one-texel-per-block grid using five
joint-bilateral à-trous iterations with a `3×3` kernel and increasing tap
spacing. Use the same weights for the pair, guided by depth, normal and local
luminance. Empty blocks contribute zero to both channels. After filtering,
compute relative change and confidence, with an epsilon to handle dark blocks.

```text
change     = clamp(abs(filtered_delta) / max(filtered_scale, epsilon), 0, 1)
confidence = 1 - change
```

Expand high change with a `3×3` neighborhood maximum on the block grid, then
upsample with surface-aware weights. Confidence near one retains the normal
temporal history weight. Confidence near zero shifts the result toward the
current frame. This lets a localized specular change reject the old highlight
while nearby stable shading continues to accumulate. [Schied et al., §3.4–3.5](https://momentsingraphics.de/Media/HPG2018/Schied2018-AdaptiveTemporalFiltering.pdf#page=8)

Use ordinary surface reprojection for accumulated direct. Blend all valid
history taps in the `2×2` footprint after renormalizing their bilinear weights.
For each lobe, multiply the usual history weight by confidence. If the
footprint has no valid history, use the current sample. Keep raw lighting for
the next relighting comparison and accumulated lighting for the next temporal
blend. Invalidate reuse on mode switches, resolution changes and frame
discontinuities.

## Pass order and verification

| Stage | Resolution | Output |
| --- | --- | --- |
| 1–2. Current polygon and point lighting | Full | Raw diffuse and specular for each light type, using fresh `xi` |
| 3. History donor selection | One record per `3×3` block | Valid donor and motion for both relighting passes |
| 4–5. Polygon and point relighting | One record per `3×3` block | Current-scene lighting of the donor with its original `xi` |
| 6. Gradient construction | Block grid | Signed gradient and brightness scale for each lobe |
| 7. Gradient reconstruction | Block grid | Filtered gradient and scale after five à-trous iterations |
| 8. Confidence and dilation | Block grid | Geometry-aware neighborhood maximum of relative change, converted to confidence |
| 9. Direct temporal accumulation | Full | Surface-reprojected diffuse and specular using the reconstructed confidence |
| Shared direct resolve | Full | Diffuse and specular from the active mode |

This gives 13 dispatches for the projected branch with five separate à-trous
iterations, a block-grid confidence pass, and upsampling in the temporal pass.
Block passes use the standard full-resolution dispatch and return outside the
block grid. Relit lobes and gradient statistics occupy separate tiles within
their storage images. The raw-light history stores the frame stamp and seed in
two texels alongside the diffuse and specular luminance channels.
Run the shared resolve after both branches. It copies the active mode's
result into `direct_diffuse` and `direct_specular`.

1. Verify that mode `0` renders the existing analytic path and that switching
   modes invalidates stale projected history.
2. Freeze the camera and scene while changing the current frame seed. Check
   that relighting matches the donor's light directions and shadow results,
   and that the raw gradient stays near zero for both light types.
3. Move an occluder through a penumbra, then uncover a background surface.
   Check for a gradient when visibility changes and for geometric rejection
   when the previous donor was occluded.
4. Move the camera across a low-roughness surface under stationary lights.
   Check that specular confidence falls around the moving highlight, the
   trail shortens, and stable diffuse lighting continues to accumulate.
5. Inspect noise after history rejection. If the new frame remains visibly
   noisy, evaluate a direct-only spatial fallback driven by variance and
   available history. Gradient reconstruction filters the confidence input.
   The lighting after a reset still has the variance of a fresh sample.
   [Schied et al., §4](https://momentsingraphics.de/Media/HPG2018/Schied2018-AdaptiveTemporalFiltering.pdf#page=9)

## Brush cliff smoothing and triplanar relief

These material settings are opt-in and inherited like the other material fields.
The default path retains its existing brush smoothing, UVs and POM.

| Key | Meaning | Default |
| --- | --- | --- |
| `smooth_group` | Nonzero integer: join brush faces in this group across texture names; 0 uses legacy smoothing | `0` |
| `smooth_unlimited` | `1`: ignore the angular threshold between two participating faces that both enable it | `0` |
| `smooth_area_power` | `0`..`1`: area exponent for angle-weighted normals within the opted-in group | `0` |
| `triplanar` | `1`: derive all surface-map projections in the shader, independently of brush UVs | `0` |
| `triplanar_size` | Units per texture repeat, `0.001`..`65504` | `128` |
| `triplanar_blend` | Projection weight exponent, `1`..`16`; larger means narrower transitions | `4` |

For example, a PBR pack can enable the mode in its own cliff material:

```
"smooth_group" "1"
"smooth_unlimited" "1"
"smooth_area_power" "0.5"
"triplanar" "1"
"triplanar_size" "512"
"triplanar_blend" "4"
```

CPU smoothing joins geometric edges, including duplicate BSP indices and partial
edge overlaps, with a 0.001-unit positional tolerance. Point-only contact does
not join disconnected fans. There is no fixed limit on incident faces. The
normal weight is `corner_angle * coplanar_region_area ^ smooth_area_power`.
Connected coplanar pieces contribute their combined area so BSP cuts do not
reduce their influence. This reconstructs coplanar regions, not original editor
brush identities. T-junction normals retain their unnormalized interpolation
length until the hit shader, matching the coarse edge without changing geometry.
Staggered cuts on opposite sides use the common endpoints of their entire
overlapping collinear span, avoiding cyclic pairwise T-junction constraints.
Zero normal sums use a deterministic finite fallback. Existing explicit smoothing
exclusions still apply. Different brush models are processed separately.

The original vertex layout and UVs are unchanged. Shader projections use model
position: world brushes share map coordinates; moving brushes keep the texture
attached to the model. Weights come from the interpolated CPU normal before
normal mapping. Per-projection cone gradients select mip levels. Signed bases
and shortest-arc normal-map reorientation preserve the smooth normal for neutral
detail maps. Apply this mode to opaque brush surfaces; alpha-test traversal still
uses original UVs. The raster renderer retains its original UV texturing.

POM always marches through the weighted sum of the participating height maps.
The weights are calculated once at the original committed hit and remain fixed
through all 12 linear steps and 4 binary refinements. Every height evaluation
samples the active projections at the same trial depth, producing one shared
intersection depth; all material maps use the resulting projected UVs. This is
not a blend of three independently found POM hits and does not use dithering.
The virtual layer uses the smooth normal, avoiding triangle-plane discontinuities.
Negligible projection weights are continuously removed and renormalized.

As with existing relief mapping, POM runs on camera paths (including hits behind
transparency), not reflection or light-cache rays. These paths still use the same
triplanar coordinates and weights. Triplanar decals retain their geometric
projection because the blended height search has no single planar UV displacement.
Real geometry, collision, silhouettes, shadow intersections and G-buffer depth
stay unchanged. Smoothing cannot remove geometric gaps or silhouette corners.
Reload using `rt_debug_reload_patches` to rebuild normals and reload materials.

## Material AO and relief mapping

| Key | Meaning | Default |
| --- | --- | --- |
| `ao_map` | Linear texture, R channel: 0 occluded, 1 open | No map (AO 1) |
| `ao_strength` | AO strength, 0..1 | 1 |
| `ao_direct_strength` | Apply AO to direct diffuse/specular light and caustics, 0..1 | 0 |
| `height_map` | Linear texture, R channel: 0 lowest, 1 highest | No map |
| `height_scale` | Full virtual height range in world units, 0..65504; 0 disables relief mapping | 0 (disabled) |
| `height_center` | Height value at the geometric surface, 0..1 | 0.5 |

For example, extend an existing material using paths relative to its `.mat` file:

```
{
    "for" "BRICK1"
    "inherit" "$current"
    "ao_map" "brick_ao.png"
    "ao_strength" "1"
    "ao_direct_strength" "1"
    "height_map" "brick_height.png"
    "height_scale" "2"
    "height_center" "0.5"
}
```

Both maps and scalar settings participate in material inheritance and reload.
AO is `mix(1, texture.r, ao_strength)` and is stored in `material_rmxx.b`;
R/G remain roughness/metalness. W stores direct visibility as
`mix(1, AO, ao_direct_strength)`. The material debug view shows R/G/B.
AO attenuates opaque diffuse GI and indirect reflections after filtering.
Reflection occlusion uses the same scalar AO, without bent normals or a
directional specular-occlusion model.

`ao_direct_strength 0` preserves direct lighting. At `1`, AO also fully attenuates
direct diffuse light, dielectric/metallic highlights and water caustics: a black
AO texel with `ao_strength 1` receives no surface lighting or reflections.
Intermediate values blend the direct effect. A missing AO map stays fully open.
Emission is unchanged. Decals blend both visibility channels with coverage;
a decal without an AO map contributes visibility 1.

Translucent reflections and their uncached diffuse fallback use indirect AO.
Their combined direct/indirect diffuse light cache, including surfaces seen in
cached reflections, uses direct AO when opted in. AO does not alter diffuse
transfers inside the light cache. White-furnace validation bypasses both AO terms.

Relief mapping runs after a committed camera-path hit, before material texture
sampling, with up to 12 linear steps followed by 4 binary boundary refinements.
It also runs on camera-path hits behind transparency, but not on reflection or
light-cache rays. All surface maps, including AO and normal maps, use the resulting
UV and the original ray-cone texture gradients. Decals keep their own projection.
Virtual height is `(height - height_center) * height_scale`; positive height
extends toward the incident side of the geometric plane. Triangle derivatives
preserve UV scale and mirrored/skewed mapping. Degenerate UVs skip relief;
grazing-angle excursions are bounded to one UV tile across the layer.
The sampled height is not stored in the G-buffer. Hit position, previous position,
depth, silhouette, shadow rays and alpha-test intersection decisions remain
geometric; there is no ray recheck or height-map self-shadowing.
Set `height_scale 0` to disable relief while retaining the maps and material AO.

## Transparency and procedural waves

Materials preserve the game's alpha blending by default. `refraction_ior`
selects physical transparency.

| Key | Values | Default |
| --- | --- | --- |
| `refraction_ior` | `0` keeps vanilla alpha and straight transmission, `1`–`11` selects physical transparency | `0` |
| `wave_scale` | `0.01`–`100`, wavelength and height scale | `1` |
| `wave_strength` | `0`–`10`, procedural normal slope strength | `0` |

**Glass and toxins:** no optical override is required. With `refraction_ior 0`,
the ray continues straight and the complete shaded surface is blended with the
background using texture alpha × material alpha × entity alpha. World liquids
also retain the engine's `movevars.wateralpha`. A fully opaque surface stays
opaque; zero alpha reveals the background. Vanilla translucent faces follow the
raster winding/culling convention for both primary and continued rays; the
back face of a closed brush is not an additional alpha layer. Distinct panes
still blend independently. Liquids remain two-sided for vanilla views from below and physical entry/exit.
Coincident reversed BSP water copies marked `SURF_UNDERWATER` are skipped before tessellation.
Surface color, diffuse/specular lighting, and emission all participate in the surface result. Existing `.rad`
and per-surface `_light` emission sources are preserved.

**Water:** explicitly set the following in a `.mat` block:

```
{
    "for" "!WATERBLUE"
    "inherit" "$current"
    "refraction_ior" "1.333"
    "roughness" "0"
    "wave_scale" "1"
    "wave_strength" "1"
}
```

A positive `refraction_ior` replaces texture/material/entity alpha with exact
Fresnel reflectance at the ray hit. The uncovered dielectric interface reflects
with weight `F` and transmits with weight `1-F`. A single mirror ray samples the
reflection hit's light cache, material color and emission, or the skybox with a
roughness-dependent mip level. The reflected surface supplies the color of the
dielectric reflection. Legacy alpha materials and decals use cached diffuse
lighting, with the mirror ray as a fallback when their surface has no cache entry.

The geometric triangle normal is oriented toward the incoming ray. When a
perturbed normal would send either ray to the wrong side, both directions and
Fresnel are recalculated using the geometric normal. Secondary rays use a small
offset on their side of the plane to clear coplanar copies.

Decals are applied after IOR-to-alpha conversion, on primary and subsequent
hits. A decal of coverage `D` produces `alpha = D + (1-D)*surface_alpha`.
Opaque stickers stop transmission, their material maps blend normally, and they
cover underlying emission. The first opaque hit along the transmitted path is
shaded by the main lighting passes. The translucent layers are composited over
that result or the skybox using their accumulated color and opacity.

The exterior is assumed to have IOR 1; entry uses `1 / refraction_ior`, exit uses
`refraction_ior`. `refraction_ior 1` gives zero interface opacity and no bending,
whereas `0` preserves the original alpha. Total internal reflection gives alpha 1.
Values between 0 and 1, negative values, and values above 11 are rejected.

Waves are independent of transparency. They can be enabled on a vanilla material
or disabled on physical water with `wave_strength 0`. Wave scale multiplies both
wavelength and height, preserving slope. There are no global wave cvars.
The shipped water list enables waves initially. The final override file can tune
or disable them; it takes precedence over resource-pack and map materials.

RT fog uses `vk_fog` and the raster renderer's LINEAR, EXP and EXP2 equations.
The primary ray accumulates fog before exposure. Sky fog keeps the raster skybox
setting and engine density reduction. Debug buffer views remain available without
camera fog.

Transmission through a liquid applies EXP fog over each underwater ray segment,
including when looking down through the surface from air. Colour and density come
from the original brush texture's `fogParams`, using the same conversion as camera
water fog (RGB / 255, density * 0.000025), even if a PBR material replaces its maps.
Fog stops at an exit face and continues through transparent objects within the
liquid. This works with both vanilla alpha and physical refraction. Opaque water
still hides its background. A single current liquid medium is tracked; overlapping
or nested liquid volumes are not resolved with a medium stack.

## Volumetric water and local fog

`rt_water_volumetric 1` replaces the constant liquid fog colour with lit single
scattering. The original brush texture's `fogParams` still supplies the colour
and exponential extinction density. Its linear RGB colour, multiplied by 0.9,
is the single-scattering albedo; the rest of the extinction is absorption.
Sunlight reaches a liquid sample only when a ray reaches the water boundary and
the outgoing sun ray reaches the sky. The contribution fades with underwater distance.
Extinction is evaluated analytically at full resolution over actual ray lengths,
including segments viewed through a refracting surface. Volumetric water is
enabled by default (`rt_water_volumetric 1`); setting it to 0 restores legacy
liquid fog. `vk_fog 0` disables both volumetric media.

Air fog is confined to world-aligned boxes defined in
`luchiki/maps/<mapname>.patch` (or the BSP entity lump):

```
{
    "classname" "xvk_fog_volume"
    "origin" "0 0 0"
    "mins" "-192 -192 0"
    "maxs" "192 192 128"
    "density" "0.0002"
    "albedo" "0.35 0.8 0.4"
    "anisotropy" "0.2"
    "fade" "48"
}
```

`mins` and `maxs` are offsets from `origin` in Half-Life world units.
Alternatively, `"radius" "196.8504"` creates a cube with that half extent on each
axis, so its side length is twice the radius. Radius is 0.01..1000000 world units.
Provide either both bounds or radius; complete `mins`/`maxs` take precedence if
radius is also present. Partial bounds are rejected. `color` is an alias for
`albedo`, with the same linear RGB 0..1 range; the last of these keys wins.
`origin` defaults to zero. `density` is extinction per world unit, default
0.0002, allowed 0..1. `albedo` is **linear RGB**, each component in 0..1,
default 0.95 in every channel. It controls scattering colour, not emission.
`anisotropy` is the Henyey-Greenstein phase parameter, -0.95..0.95, default 0.2.
`fade` is the inward edge fade width in world units (0..1000000, default 0).
Density rises smoothly from zero at the nearest box face to its specified value
at this distance inside. If it exceeds half the smallest side, full density is
not reached. Edge falloff affects scattering and extinction, and extinction
through soft edges is approximated by 16 midpoint samples.
Positive values favour forward scattering; values closer to zero make shafts
easier to see from the side. Invalid/nonfinite values and empty boxes are rejected.
There are at most 16 map boxes, plus one runtime test box. Overlapping air boxes
add their extinction and scattering coefficients. Air boxes do not add fog inside
liquids. They do not change gameplay contents or require BSP recompilation.

To place a stationary 10 x 10 x 10 metre test box around the current camera:

```
rt_fog_volume_test 1
```

The 0-to-1 transition captures the position; the box does not follow the player.
`rt_fog_volume_test 0` or `rt_fog_volume_remove` removes it.
`rt_fog_volume_add` places/repositions it even when the cvar is already 1.
The test cube supports the same medium parameters as map boxes:

| Cvar | Default | Meaning |
| --- | --- | --- |
| `rt_fog_volume_radius` | 196.8504 | Cube half extent in world units, 0.01..1000000 |
| `rt_fog_volume_density` | 0.0002 | Extinction per world unit, 0..1 |
| `rt_fog_volume_color` | `0.95 0.95 0.95` | Linear RGB scattering albedo, each component 0..1 |
| `rt_fog_volume_anisotropy` | 0.2 | Phase asymmetry, -0.95..0.95 |
| `rt_fog_volume_fade` | 0 | Inward edge fade width in world units; 0 gives hard edges |

Changes apply live without repositioning the test cube and reset filter history.
The add command also accepts optional positional parameters:

```
rt_fog_volume_add [radius [density [r g b [anisotropy [fade]]]]]
rt_fog_volume_add 200 0.00035 0.65 0.7 0.8 0.2 48
```

Omitted parameters retain their cvar values. Invalid command arguments are
rejected before changing the volume or any settings. These test settings
are not archived, and the test box is removed on a new map. Map boxes are retained
by the remove command. Ten metres uses GoldSrc's conventional one-inch world unit:
393.7008 units per side.

All renderer light types are eligible: directional/environment, spherical point,
spot, and emissive polygons, including moving sources and lightstyles. Local
sources use the existing spatial/PVS light lists. Directional environment lights
affect both air and liquid fog. Polygon radiance uses the uploaded centre, area,
emitting-plane cosine and inverse squared distance, capped at a hemisphere's solid
angle close to an emitter. Point/spot radiance uses the existing source solid angle
and spot attenuation. This is direct lighting only, without volumetric GI.

At each march sample, every eligible directional/environment light is evaluated
directly. Weighted reservoirs select local point, spot, and polygon lights using
unoccluded phase-weighted radiance, with compensation for selection probability.
By default, one local light visibility sample is traced in addition to the
directional lights. `rt_volumetric_light_samples 0` instead traces every eligible
source, which is a useful reference but can be much more expensive.

Below water, sunlight is sampled through a cone around its mean refracted direction.
A sample must reach a liquid boundary without hitting an occluder, then see the sky
in the sun direction. Its energy decays over the underwater path. The cone sequence
is anchored in world space and varies over time for accumulation. Local underwater lights
also include shadow visibility and underwater extinction. The model assumes a
horizontal mean water interface and a single liquid interval on a light path;
arbitrary nested media and exact wave caustics are outside this pass.

| Cvar | Default | Meaning |
| --- | --- | --- |
| `rt_volumetric_divisor` | 3 | Width and height divisor, 2 or 3 (1/4 or 1/9 as many rays) |
| `rt_volumetric_steps` | 16 | Stratified lighting samples per intersected medium interval, 4..64 |
| `rt_volumetric_light_samples` | 1 | Local light visibility samples per march sample, 1..4; 0 evaluates all lights; directional lights are always evaluated |
| `rt_volumetric_distance` | 2048 | Maximum camera path length for scattering, 16..10000 units |
| `rt_volumetric_history` | 0.85 | Maximum temporal history weight, 0..0.95; 0 disables accumulation |
| `rt_water_volume_cone` | 6 | Underwater sunlight cone half angle, 0..30 degrees |

The volume-lighting ray budget is approximately active reduced pixels x
intersected intervals x steps x light samples. A selected underwater solar sample
may require a boundary query and an air visibility query. Lower resolution does
not make exhaustive shadowing of many lights free. Start at divisor 3 / 16 steps /
1 light sample and profile `primary_rays_fast`, `volumetric_temporal`, and
`volumetric_spatial`. Volume integration now runs inside `primary_rays_fast`; there is
no separate `volumetric_trace` dispatch. Increase steps or light samples for noise; use divisor 2 when shafts
or medium boundaries need more spatial detail. Scattering stops at the configured
view distance, while analytic camera-path extinction still covers the full path.

Primary workgroups are interleaved by the volume divisor: an 8x8 group visits
every second or third screen pixel, and all phase groups together fill the full
G-buffer. One phase integrates volume lighting into the reduced buffers, using
the same intersections, refraction, Fresnel weights and decals as the primary
ray. Interior workgroups either all integrate volumes or all skip integration.
Partial edge cells still have exactly one valid volume sample. Divisor 2 now
uses full-resolution pixel centres, and reconstruction accounts for this offset.
Temporal reprojection uses a world-space
medium anchor, validates depth and optical-path signatures, and clamps history to
the current neighbourhood. A short spatial filter and depth/medium-aware upsample
run before HDR exposure and bloom. `rt_disable_reprojection 1` disables volumetric
history too. Switching settings resets history. `rt_debug_display_only VOLUMETRIC`
shows only filtered scattering. Empty/disabled media take an early exit.

Storage reserves half-resolution images so the 2/3 divisor can switch live without
recreating pipelines. Divisor 3 traces only the active one-third-resolution region.
Very thin/disoccluded features can temporarily lose scattering if no reduced
sample has the same optical path; the upsample rejects those taps instead of
leaking fog through foreground geometry. Reflection branches retain their existing
cached shading; this pass integrates the camera's continuing transmission path.

Primary follows closest hits for opaque, alpha-tested, MIX and refractive
geometry. ADD/GLOW candidates never commit a closest hit. If traversal encounters
additive geometry, a separate query sums every ADD/GLOW contribution in the
interval up to the nearest surface. It never confirms an intersection, so both
coincident flare/glow sprites contribute without sorting or instance tie breaking.
Opaque-only intervals need no additive query. MIX and physical transmission still
bound the intervals so foreground opacity attenuates additive effects behind it.
The same accumulation is used by the primary path's cached-reflection rays.
Legacy hits fetch only UV, vertex colour and base colour; they do not evaluate the
PBR hit shader. Up to 64 MIX layers and 32 physical transparent surfaces per
primary path are processed; additive hits do not consume either layer budget.
Alpha clipping is deterministic: surviving samples are opaque and use the
G-buffer. Soft alpha surfaces use explicit
transmission and lightcache shading; legacy MIX/ADD/GLOW layers use continuous
unlit blending. No transparency mode samples opacity as a random hit/miss.

Media are integrated between consecutive hits, before applying surface opacity,
without re-integrating intervals already consumed by particles. Layers on the
initial camera segment retain sRGB legacy composition;
those behind glass/water contribute to the linear transmitted path. Each ADD/GLOW
hit is attenuated by fog and volume transmittance up to its own depth, including
on the initial camera segment. This includes medium attenuation accumulated
before earlier MIX layers, without applying their revealage twice. The additive
query evaluates extinction only; volume scattering is still integrated once by
the regular media pass. The old
16-unit behind-surface soft-particle overshoot is disabled. Check particle
intersections when comparing images.
The original `ray_primary.comp`, `primary_path.glsl` and `volumetric_trace.comp`
keep their original names. Their `primary_ray` and `volumetric_trace` dispatches
are commented out in `rt.json`. The active pass is `primary_rays_fast`, using
`primary_rays_fast.comp` and `primary_path_fast.glsl`.

This follows UE5's separation of medium density/albedo/phase from light injection,
visibility, and temporal filtering, but integrates along reduced camera rays rather
than introducing a full froxel grid. See Epic's
[Volumetric Fog](https://dev.epicgames.com/documentation/en-us/unreal-engine/volumetric-fog-in-unreal-engine?application_version=5.5)
and [Local Fog Volumes](https://dev.epicgames.com/documentation/en-us/unreal-engine/local-fog-volumes-in-unreal-engine?application_version=5.5).

## Override files and precedence

The loader reads, in order:

1. `pbr/materials.mat`.
2. WAD-specific material files.
3. Map-specific `pbr/maps/<mapname>.bsp/<mapname>.mat`.
4. Optional renderer/user `water_physical_refraction.mat` (source: `data/valve/water_physical_refraction.mat`,
   alongside the `bluenoise2d` directory, independent of the PBR resource pack).
   This final layer takes precedence over all of the above.

Use `for` then `inherit "$current"` to preserve the previously loaded texture maps,
colors, roughness, and metalness, then set the fields to override. For a
render-mode-specific material, put `for_rendermode` before `inherit`.
Later mappings replace earlier ones. Missing map textures are skipped.
`new` and named `inherit`/`use` remain supported by the existing loader.

The shipped override explicitly lists 31 water textures from `halflife.wad` and
`liquids.wad`, including the `!C2A5*` color variants and `WATER4B` used by water entities.
It does not override glass, toxins, or Xen fluids.
Loading follows the explicit order above, not alphabetical filenames.
`inherit "$current"` retains unspecified fields, including normal maps. For example,
`roughness 0` overrides the inherited roughness while `normal_scale 0` explicitly
disables an inherited normal map's perturbation without disabling procedural waves. Shader behavior never depends on a texture's name.

## Material architecture notes

- orig:
- HL: (how does this map?)
	- Render: Normal (по умолчанию), Color, Texture, Glow, Solid, Additive
	- Render FX: разные пульсации, строб, плавные переходы, Constant Glow, Distort, Hologram (Distort + fade)
- brush:
	- opaque:
		- "diffuse": pbr (diffuse, metallic, roughness, ...)
		- reflective: specular, ...
		- emissive
	- semi-opaque: alpha mask + same as opaque
	- transparent:
		- glass:
			- reflective
			- translucent + refractions
		- additive:
			- ???
- studio:
	- normal: ~same as opaque
	- float: ???
	- chrome:
		- reflective
	- glow shell
		- transparent-additive
	- x rendermode ???
- sprite
	- transparent additive:
		- fake bloom (rtx: just disable)
		- misc: smoke, explosions (rtx: custom shader?)
	- can generally be in all "HL Render/FX" modes
- beams:
	- can have custom color?
	- transparent additive
		- rtx: needs custom shader
	- can generally be in all "HL Render/FX" modes
- decals: ???
- rtx proposal:
- kusok
	- bool alpha_mask -- whether need to check alpha mask for boolean anyhit transparency
	- render modes:
		- opaque
			- emissive
			- diffuse
			- specular/reflection
		- transparent additive -- render_mode
			- force emissive
			- no diffuse, specular, ...
		- translucent -- render_mode
			- ? diffuse
			- (? specular)/reflection
			- refraction
		- sky?
			- emissive cubemap

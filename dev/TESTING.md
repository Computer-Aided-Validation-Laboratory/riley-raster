# Riley Testing Architecture & Test Suites

> [!IMPORTANT]
> **AI AGENTS — REQUIRED TEST CONFIGURATION: `f64` WITH SIMD ON.**
> Run tests only with `-Dprecision=f64 -Dsimd=on` unless the user explicitly
> instructs you to run another combination. Do not run `f32`, scalar
> (`-Dsimd=off`), or precision/SIMD matrix sweeps on your own initiative,
> including for cross-cutting refactors or extra confidence. A general request
> to implement, test, verify, or complete a plan does not authorize extra
> precision/SIMD combinations. The alternative examples below document supported
> configurations; they are not instructions for agents to run them.
> Keep verif/basic in Debug and full in ReleaseSafe. This rule avoids unnecessary
> compilation, runtime, and token costs.

For AI-agent verification, use these commands for the suites relevant to the task:

```bash
zig build test-verif -Dprecision=f64 -Dsimd=on
zig build test-basic -Dprecision=f64 -Dsimd=on
zig build test-full -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
```

---

## Shared dependency tests

Riley's suites exercise the shared primitives through Riley's public API and
rendering pipeline. Run Luca's `zig build test` and Lagomath's
`zig build test-unit` from their respective checkouts for their standalone
unit tests. Use pinned builds for CI and explicit forks for cross-repository
development. See [editable dependencies](./README.md#editable-dependencies).

## Render reference data commit policy

For render test gold, commit only the smallest floating-point comparison data needed by the
Verification and Basic suites under `gold/verif/` and `gold/basic/`. Select
representative cases and frames; review numerical values and the corresponding
test before adding or changing a reference. Do not commit digitised gold images
(`.bmp` or other integer image formats), even when they are generated for
visual inspection. Do not commit any Full suite gold. Full suite references,
including shader-pipe references, are generated and kept locally for testing.
Generated previews and failure diagnostics are local artifacts as well.
The benchmark statistics in `gold/perf_stats_ref/` follow their separate
performance reference policy.

Never regenerate existing gold as a side effect of testing. A gold change
requires a targeted generator run and review of its numerical diff.

## 1. Quickstart Guide

For routine Zig development, run focused checks and the repository-packaged
Verification and Basic suites in Debug, f64, with SIMD on:

```bash
zig build test-verif -Dprecision=f64 -Dsimd=on
zig build test-basic -Dprecision=f64 -Dsimd=on
```

See [Full suite reference setup](#6-full-test-suite-test_full) for explicitly
requested full verification. For approved C ABI/Python integration, run the
relevant tests with `.venv/bin/pytest src/riley/pytests/`.

The basic and full gold suites continue after image-comparison failures:
each failed camera/frame/field writes actual, reference, and (when dimensions
match) difference images under `fails/`. All remaining cases and sub-suites
still run. The command exits unsuccessfully only after printing the total
comparison and other suite-failure counts. Gold files are never updated by a
test run. Rendering, setup, or artifact-write errors still abort the current
sub-suite, but the next sub-suite runs.
The focused verification suite likewise continues through its remaining
verification cases and reports failure at the end.

Shader-pipe coverage is registered in `src/tests/test_basic_shaderpipe.zig` and
`src/tests/test_full_shaderpipe.zig`; the public Cython boundary has focused
coverage in `src/riley/pytests/test_shaderpipe.py`. The basic suite renders
retained channels,
grey-to-emissivity mapping, IR band radiance, RGB/multichannel camera selection,
and a four-namespace resolver expression. The full suite renders Scene 0 with
texture plus Lambertian modulation across five element types and compares
tile-local, full global, and stripe buffers. Its references live only under
`gold/basic/shaderpipe_*` and `gold/full_shaderpipe/`. Only the selected Basic
FIMG comparison frames are committed; Full references and BMP previews remain
local. To regenerate Basic references during development, run
`zig build gen-gold-basic`; ordinary tests never write gold.
The standard `gen-gold-full` command generates the Full shader-pipe
references locally, without touching the committed Basic references.
Inspect both BMP previews and floating-point FIMG values before accepting
new references. Existing gold directories must not be regenerated for a
shader-pipe change.
The generated one-element bulge/tangent fixtures include deformation frames
whose in-plane Jacobian becomes zero or changes sign. Normal basic and full
comparisons cover only valid frames. Run `zig build diag-badjac` to render
the excluded frames as warning-only diagnostics (rehomed under `dev_support/diag_badjac.zig`).
It writes actual, reference, and difference BMP/CSV files under `fails/*_full_badjac/`;
changes in these out-of-domain renders do not fail the test command.
After reviewing and approving distortion failures, run
`zig build gen-gold-failed-distortion -Doptimize=ReleaseSafe` to regenerate
only the distinct distortion/PSF and SSAA/pixel-map gold cases represented
in `fails/`. The generator writes both `.fimg` and `.bmp` references; it does
not select or modify unrelated full-suite cases.

> [!NOTE]
> Running `gen-gold-full` and `test-full` with `-Doptimize=ReleaseSafe` is strongly recommended for high throughput, generating and verifying thousands of cases in seconds while maintaining safety checks.

---

## 2. Core Repository Packaged Test Suites

Riley provides three core repository-packaged test suites intended for routine development, CI pipelines, and release verification:

| Suite Name | Execution Command | Source / Test Driver | Primary Role | Reference Data |
| :--- | :--- | :--- | :--- | :--- |
| **Verification Suite** | `zig build test-verif` | [`src/test_verif.zig`](../src/test_verif.zig) | Mathematical validation against analytical Python oracles | `gold/verif/` |
| **Basic Test Suite** | `zig build test-basic` | [`src/test_basic.zig`](../src/test_basic.zig) | Fast, comprehensive coverage of core rasteriser features | `gold/basic/` |
| **Combined CI Suite** | `zig build test-verif-basic` | [`src/test_verif_basic.zig`](../src/test_verif_basic.zig) | CI fast-path running verif and basic in one build | `gold/verif/`, `gold/basic/` |
| **Full Test Suite** | `zig build test-full -Doptimize=ReleaseSafe` | [`src/test_full.zig`](../src/test_full.zig) | Factorial coverage of shaders, camera I/O, maths SIMD, PSFs, tiling, threads | `gold/full_*/` |
| **Python Pytest Suite** | `.venv/bin/pytest src/riley/pytests/` | [`src/riley/pytests/`](../src/riley/pytests) | Python/Cython API, mesh pipeline, Exodus conversion, demo parity | Integrated / `gold/` |

### Gold-independent Zig checks

`zig build test-unit` runs native units and in-memory integration tests. The Basic
suite includes the same root. For focused speckle work, use
`zig build test-procedural-speckles` for numerical and render checks,
`zig build test-speckle-benchmark` for native benchmark tooling, or
`zig build test-demo-cli` for argument handling. Add
`-Denable-all-evaluators=true` to exercise experimental samplers. CI additionally
runs `test-configs` across precision, SIMD, evaluator policy, and mask resolution.

### Diagnostic Tools

| Diagnostic Name | Execution Command | Source Location | Primary Role | Output Artifacts |
| :--- | :--- | :--- | :--- | :--- |
| **Bad-Jacobian Diagnostics** | `zig build diag-badjac` | [`src/dev_support/diag_badjac.zig`](../src/dev_support/diag_badjac.zig) | Warning-only diagnostic renders for intentionally invalid/folded frames | `fails/*_full_badjac/` |

### Regenerating Reference Gold for Core Suites

```bash
# Regenerate reference data for the Basic test suite
zig build gen-gold-basic

# Regenerate reference data for the Analytic Verification suite (requires .venv)
zig build gen-gold-verif -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
```

See [verification gold setup](#regenerating-verification-comparison-data) for
Python dependencies or to run the two generators separately.

---

## 3. Test Scenes Overview

The test suites leverage standardized benchmark scenes designed to exercise specific rasteriser subsystems:

### Scene 0: Multi-Body FE Interaction & Deformation
- **Geometry**: Two interacting FE surface meshes:
  - **Sphere**: $12\text{mm}$ diameter, positioned on the left in front ($Z = 0.0\text{ mm}$).
  - **Cylinder**: $10\text{mm}$ diameter, positioned on the right behind ($Z = -10.0\text{ mm}$).
  - **Arrangement**: $20\%$ horizontal overlap of the sphere diameter ($2.4\text{mm}$) along the $X$-axis.
- **Mesh Elements**: Full support across all 5 finite element formulations (`tri3`, `tri6`, `quad4`, `quad8`, `quad9`).
- **Dynamics**: 2-frame sequence with simultaneous nonlinear spatial displacement and scalar temperature fields.
- **Camera View**: $160 \times 100\text{ px}$, $\text{SSAA} = 2$, oblique $+10^\circ$ yaw / $-10^\circ$ pitch orientation.
- **Primary Use**: [`test_full_shader.zig`](../src/tests/test_full_shader.zig) and [`test_full_texture.zig`](../src/tests/test_full_texture.zig).

### Scene 1: Single Cube Surface & Optical Models
- **Geometry**: Single undeformed cube surface mesh (`tri3`).
- **Shader**: Procedural sharp checkerboard shader (`.builtin = .checker`, $24 \times 24$ density) with uniform $50\%$ dynamic range grey background ($127.5$).
- **Camera View**: $128 \times 128\text{ px}$, $95\%$ sensor frame fill factor ($5\%$ border margin), viewed obliquely from above at $+5^\circ$ yaw / $-5^\circ$ pitch orientation to inspect front, top, and side faces simultaneously.
- **Primary Use**: [`test_full_dist_psf.zig`](../src/tests/test_full_dist_psf.zig) and [`test_full_ssaa_pxmap.zig`](../src/tests/test_full_ssaa_pxmap.zig).

### Scene 2: Multi-Sphere Cropping, Occlusion & Image Formats
- **Geometry**: Two interacting FE sphere surface meshes (`tri3`):
  - **Sphere 1 (Front Left)**: Positioned in the foreground at $X = -4.0\text{ mm}, Z = 0.0\text{ mm}$, cropped tightly by the left, top, and bottom edges of the camera sensor frame.
  - **Sphere 2 (Back Right)**: Positioned behind the foreground sphere ($X = +5.0\text{ mm}, Z = -1.02\text{ m}$ at nominal double camera distance), fully contained within the sensor frame with its top, right, and bottom edges visible while its inner edge is occluded by Sphere 1 ($25\%$ horizontal diameter overlap).
- **Background**: Uniform $50\%$ dynamic range grey ($127.5$).
- **Shaders & Modalities**:
  - **Monochrome Mode**: Sphere 1 with 5-transition checkerboard shader (`coord_scale = .{ 10.0, 10.0 }`); Sphere 2 with direct Catmull-Rom cubic texture map (`u8`/`u16`).
  - **RGB Mode**: Sphere 1 with blue/green checkerboard function shader; Sphere 2 with RGB texture map (`u8`/`u16`).
- **Primary Use**: [`test_full_tiling.zig`](../src/tests/test_full_tiling.zig) and [`test_full_image_output.zig`](../src/tests/test_full_image_output.zig).

### Scene 3: Multi-Shape FE Grid & Order Pairs
- **Geometry**: 16 finite element surface meshes arranged in 2 rows $\times$ 4 shape pairs:
  - **Shapes per Row**: 2x Cubes, 2x Spheres, 2x Cylinders, 2x Plate with hole (thickness $2.0\text{ mm}$).
  - **Pair Overlap**: Each pair overlaps $25\%$ row-wise (Y) and $75\%$ column-wise (X), with the front mesh positioned lower in front ($Z = 0.0\text{ mm}$) and the back mesh higher behind ($Z = -10.0\text{ mm}$). A thin $0.1\text{ mm}$ clearance separates adjacent pairs.
  - **Element Order Pairs**:
    - **Top Row**: Front mesh is low-order, back mesh is equivalent high-order (`tri3`/`tri6`, `quad4`/`quad8`).
    - **Bottom Row**: Front mesh is high-order, back mesh is equivalent low-order (`tri6`/`tri3`, `quad8`/`quad4`).
- **Dynamics**: 4 temporal frames (1 static baseline frame + 3 nonlinear deformation steps for all meshes).
- **Shaders**: 8 distinct 16-bit auto-scaled shaders cycled across the meshes:
  1. Nodal field interpolation (within-frame auto-scaling, u16)
  2. Procedural Checker function (u16)
  3. Direct Cubic Catmull-Rom texture sampling from u8 source (u16)
  4. Procedural Eggbox function (u16)
  5. Nodal field interpolation (over-frames auto-scaling, u16)
  6. Direct Linear texture sampling from u16 source (u16)
  7. Procedural Smooth Checker function on UV coordinates (u16)
  8. LUT-interpolated Catmull-Rom texture sampling from f64 source (u16)
- **Primary Use**: [`test_full_scene_camera_threads.zig`](../src/tests/test_full_scene_camera_threads.zig).

---

## 4. Verification Oracle Suite (`test_verif`)

- **Driver**: [`src/test_verif.zig`](../src/test_verif.zig)
- **Generators**: [`src/gengold/gengold_verif.py`](../src/gengold/gengold_verif.py) & [`src/gen_gold_verif.zig`](../src/gen_gold_verif.zig)
- **Data Location**: `gold/verif/`

The **Verification Suite** checks independent analytic and numerical contracts rather than broad image-output stability:

1. **Newton-Raphson Shape Function Inversion**: Validates inverse element-solver recovery from known parent coordinates across linear and quadratic elements (`tri3`, `tri6`, `quad4`, `quad8`, `quad9`) and verifies analytical Jacobian derivatives.
2. **Undistorted Silhouette Area and Centroid**: Compares projected silhouette area and centroid against Python-generated analytic references.
3. **Overlapping-Rabbit Depth Ordering**: Validates depth buffer ordering across four rear-surface separations:
   - One largest mesh-coordinate span,
   - $1/100$ span,
   - $1/1000$ span, and
   - Twice the active depth-buffer tolerance (constructed in inverse camera-depth space because Riley's depth-buffer comparison tolerance has inverse-depth units).
   Each case renders individual masks and both mesh submission orders, then verifies analytic front-over-rear composition pixel by pixel.
4. **Camera Distortion Oracles**: Validates camera-distortion round trips plus independent OpenCV/NumPy forward, inverse, stacked-model, SIMD, and Jacobian oracles.

### Execution and Precision Configuration

The suite is intentionally fixed to the production `f64` configuration with SIMD enabled (run in Debug mode without optimization flags):

```bash
zig build test-verif -Dprecision=f64 -Dsimd=on
```

The test command is Zig-only. It reads compact comparison data from `./gold/verif/`; it does not invoke Python or regenerate expected results during test runs.

### Regenerating Verification Comparison Data

Run from the repository root. The combined target uses `.venv/bin/python`;
install the Python `dev` extra in that environment for the OpenCV oracle.

```bash
zig build gen-gold-verif -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
```

This runs the Zig input generator followed by `src/gengold/gengold_verif.py`.
The Python stage independently integrates the projected linear and quadratic
element boundaries, generates OpenCV/NumPy distortion oracles, and writes
compact analytic results beneath `gold/verif/`.

If your development environment uses a different Python path, run the two
steps explicitly with that environment active:

```bash
zig build gen-gold-verif-zig -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
python src/gengold/gengold_verif.py
```

> [!WARNING]
> Changes to verification comparison data should be reviewed together with the generator and numerical diff. Do not regenerate comparison data as part of `test-verif`.

---

## 5. Basic Test Suite (`test_basic`)

- **Driver**: [`src/test_basic.zig`](../src/test_basic.zig)
- **Generator**: [`src/gen_gold_basic.zig`](../src/gen_gold_basic.zig)
- **Data Location**: `gold/basic/`

The **Basic Suite** is the primary regression suite packaged with the repository, structured into three sub-suites:

### A. Single Element Deformation & Edge Curvature (`test_oneelem`)
- **Driver**: [`src/tests/test_basic_oneelem.zig`](../src/tests/test_basic_oneelem.zig)
- **Coverage**: 10-frame continuous deformations (rotation, shear, stretch) and midside node bulging across `tri3`, `tri6`, `quad4`, `quad8`, and `quad9`, plus extreme inverted curvature edge cases.

### B. Multi-Mesh Occlusion & Shader Matrix (`test_twoshapes`)
- **Driver**: [`src/tests/test_basic_twoshapes.zig`](../src/tests/test_basic_twoshapes.zig)
- **Coverage**: Multi-body occlusion between a sphere and a cube across 5 element types $\times$ 13 curated mono and RGB shaders.

### C. Complete Feature Zoo (`test_featurezoo`)
- **Driver**: [`src/tests/test_basic_featurezoo.zig`](../src/tests/test_basic_featurezoo.zig)
- **Coverage**: 2 rows $\times$ 3 columns of FE simulation meshes rendered under 6 distinct camera/distortion/PSF configurations across 8 parallel thread and buffer architectures (`tile_local`, `global_subpx_full`, `global_subpx_stripe`, multi-group `in_order` and `offline`).

---

## 6. Full Test Suite (`test_full`)

- **Driver**: [`src/test_full.zig`](../src/test_full.zig)
- **Generator**: [`src/gen_gold_full.zig`](../src/gen_gold_full.zig)
- **Data Location**: `gold/full_*/` (generated locally; never committed)

The **Full Test Suite** is an exhaustive factorial regression suite. If the
local Full references are missing, generate them with the canonical f64/SIMD
configuration:

```bash
zig build gen-gold-full -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
```

Use the same reference data for both Full runs. Do not regenerate it when
switching SIMD off:

```bash
zig build test-full -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseSafe
zig build test-full -Dprecision=f64 -Dsimd=off -Doptimize=ReleaseSafe
```

### Sub-Suite 1: Full Shader Suite (`test_full_shader`)
- **Driver**: [`src/tests/test_full_shader.zig`](../src/tests/test_full_shader.zig)
- **Scene**: Scene 0 (Sphere + Cylinder, 5 element types: `tri3`, `tri6`, `quad4`, `quad8`, `quad9`)
- **Coverage** (1,260 cases + 252 `tri3opt` parity checks):
  - **Nodal Shaders**: Mono & RGB scalar/vector fields and scaling strategies (`none`, `auto` within frames, `auto` over frames). Normal mode is configured on the mesh.
  - **Texture Shaders**: Mono & RGB texture sampling across `u8`, `u16`, and `f64` precisions. Normal mode is configured on the mesh.
  - **Procedural Function Shaders**: 9 built-in functions (`constant`, `linear`, `quadratic`, `sinusoidal`, `sinusoidal_approx`, `checker`, `checker_smooth`, `lambertian_normal_z`, `eggbox`) evaluated across 4 coordinate spaces (`parametric`, `uv`, `world_reference`, `world_deformed`). Lambertian lighting uses the mesh normal mode.
  - **`tri3opt` Parity**: Verifies that the fixed-point subpixel snapped fast triangle pipeline matches standard `tri3` floating-point reference renders within tight tolerances.

### Sub-Suite 2: Full Texture Sampling Suite (`test_full_texture`)
- **Driver**: [`src/tests/test_full_texture.zig`](../src/tests/test_full_texture.zig)
- **Scene**: Scene 0 (Sphere + Cylinder, 5 element types)
- **Coverage** (600 cases):
  - **Data Types & Channels**: `u8`, `u16`, `f64` in single-channel mono and 3-channel RGB.
  - **Filter Kernels**: Direct Bilinear, Direct Catmull-Rom Cubic, and LUT-Interpolated Catmull-Rom Cubic.
  - **Edge Addressing Modes**: `clamp`, `mirror`, `repeat`, and `border`.

### Sub-Suite 3: Full Distortion & PSF Suite (`test_full_dist_psf`)
- **Driver**: [`src/tests/test_full_dist_psf.zig`](../src/tests/test_full_dist_psf.zig)
- **Scene**: Scene 1 (Cube `tri3`, high-density checkerboard, grey background)
- **Coverage** (240 test cases):
  - **SSAA Levels**: $1$ (direct pixel centers) and $4$ ($16$ subpixel samples/pixel).
  - **Distortion Models (10)**: Baseline `none`, light barrel/pincushion ($k_1 = \pm 1000.0$), extreme barrel/pincushion ($k_1 = \pm 2500.0, k_2 = 1.0\times 10^7$) with Brown-Conrady and Brown-Conrady-Ext, and quadratic polynomial distortion combinations.

The focused verification suite keeps two distortion checks separate:
`distortion_roundtrip` checks Riley's internal forward/inverse consistency,
while `distortion_oracle` compares scalar and SIMD evaluation, inversion, and
analytic Jacobians with compact OpenCV/NumPy gold data in `gold/verif/`. Oracle
tolerances are centralized in `src/dev_support/testconfig.zig`; they do not
change the production Newton solver tolerances.
  - **Point Spread Functions (4)**: Baseline pixel box (`off`), separable Gaussian ($\sigma = 1.5\text{ px}$), non-separable Gaussian ($\sigma = 1.5\text{ px}$), and anisotropic Gaussian ($\sigma_x = 1.5\text{ px}, \sigma_y = 0.1\text{ px}$).
  - **Buffer Architectures (3)**: Verified for identical bit-accurate output across `tile_local`, `global_subpx_full`, and `global_subpx_stripe`.

### Sub-Suite 4: Full SSAA & Pixel Center Mapping Suite (`test_full_ssaa_pxmap`)
- **Driver**: [`src/tests/test_full_ssaa_pxmap.zig`](../src/tests/test_full_ssaa_pxmap.zig)
- **Scene**: Scene 1 (Cube `tri3`)
- **Coverage** (72 cases):
  - **SSAA Levels**: $1, 2, 3, 4$ ($1, 4, 9, 16$ subpixels per pixel).
  - **Subpixel Center Mapping Engines**: `full_in_mem` (precomputed global grid) and `per_tile` (on-the-fly tile evaluation).
  - **Distortion Models**: Brown-Conrady, Brown-Conrady-Ext, and Brown-Conrady-Polynomial.
  - **PSFs & Halos**: Pixel box and Gaussian halo filtering ($\sigma = 1.5\text{ px}$, $5\text{ px}$ halo margin).

### Sub-Suite 5: Full Hull Geometry Suite (`test_full_hull`)
- **Driver**: [`src/tests/test_full_hull.zig`](../src/tests/test_full_hull.zig)
- **Scenes**: Single element scenes and continuous deformation sequences across all 5 element types (`tri3`, `tri6`, `quad4`, `quad8`, `quad9`).
- **Coverage**:
  - $128 \times 128\text{ px}$, $\text{SSAA} = 2$, procedural checkerboard shader.
  - Exact bounding hull rasterisation compared against gold references and deformation delta non-zero assertions.

### Sub-Suite 6: Full Tiling, Buffers & Threading Suite (`test_full_tiling`)
- **Driver**: [`src/tests/test_full_tiling.zig`](../src/tests/test_full_tiling.zig)
- **Scene**: Scene 2 (Two overlapping/occluded spheres)
- **Coverage**:
  - **Resolutions (4)**: Non-power-of-two and prime dimensions ($31 \times 19$, $65 \times 47$, $161 \times 103$, $401 \times 251$).
  - **SSAA Levels**: $1$ and $4$.
  - **Tile Dimensions**: $16 \times 16$, $32 \times 32$, $64 \times 64$.
  - **Buffer Strategies**: `tile_local`, `global_subpx_full`, `global_subpx_stripe`.
  - **Thread Configurations**: $1$, $2$, and $4$ worker threads.
  - **Invariance Invariant**: Asserts bit-identical rendered images regardless of tile size, buffer mode, or worker count.

### Sub-Suite 7: Full Scene, Cameras & Threads Suite (`test_full_scene_camera_threads`)
- **Driver**: [`src/tests/test_full_scene_camera_threads.zig`](../src/tests/test_full_scene_camera_threads.zig)
- **Scene**: Scene 3 (16 FE meshes in 2 rows $\times$ 4 shape pairs, 4 deformation frames, 8 16-bit shaders)
- **Coverage**:
  - **Cameras (8)**:
    - `cam0`: Centered face-on ($256 \times 256$, $\text{SSAA} = 1$).
    - `cam1`: Centered face-on ($256 \times 256$, $\text{SSAA} = 2$).
    - `cam2`: Cropped ($128 \times 128$, $\text{SSAA} = 2$, Anisotropic Gaussian PSF $\sigma_x = 1.2, \sigma_y = 0.2$).
    - `cam3`: Cropped ($128 \times 128$, $\text{SSAA} = 2$, Brown-Conrady Extreme distortion).
    - `cam4`: Cropped ($128 \times 128$, $\text{SSAA} = 2$, Brown-Conrady Ext + Separable Gaussian PSF $\sigma = 1.5$).
    - `cam5`: Stereo Left $+30^\circ$ yaw ($256 \times 256$, $\text{SSAA} = 2$).
    - `cam6`: Stereo Right $-30^\circ$ yaw ($256 \times 256$, $\text{SSAA} = 2$).
    - `cam7`: Oblique $+20^\circ$ yaw / $+20^\circ$ pitch ($256 \times 256$, $\text{SSAA} = 2$).
  - **Execution Configurations**: Evaluated across tile sizes ($16 \times 16, 32 \times 32, 64 \times 64$), buffer modes (`tile_local`, `global_subpx_full`, `global_subpx_stripe`), and thread counts ($1, 2, 4$ threads).
  - **Invariance Invariant**: Asserts identical bit-accurate output matching single-threaded reference gold images across all configurations.

### Sub-Suite 8: Full Image Output & Factorial Export Suite (`test_full_image_output`)
- **Driver**: [`src/tests/test_full_image_output.zig`](../src/tests/test_full_image_output.zig)
- **Scene**: Scene 2 (Mono/RGB, u8/u16, blue/green RGB checker shader on front sphere and colored texture map on back sphere, 1 undeformed frame).
- **Camera**: $160 \times 100\text{ px}$, face-on, $\text{SSAA} = 2$, auto-zoomed with $1\%$ border margin (`fill_fov = 0.99`).
- **Factorial Parameter Coverage**:
  - **Save Strategies (4)**: `.memory`, `.disk`, `.both`, `.none`.
  - **Output Modes (3)**: `.grey` (1 channel luminance/monochrome), `.rgb` (3 channel RGB), `.multifield` (raw pass-through).
  - **File Formats (4)**: `.fimg` (raw floating point), `.csv` (comma-delimited numerical matrices), `.bmp` (8-bit and 16-bit bitmaps), `.tiff` (8-bit and 16-bit tagged images).
  - **Dynamic Range Scaling**: `.none`, `.auto`, explicit fixed ranges (`.fixed = .{ 0.0, 255.0 }`), and fractional percentile boundaries (`.frac = .{ 0.05, 0.95 }`).
  - **Reporting Controls**: `report_perf = .off` or `.bench` (timing and counter capture), independently of `report_console = false` or `true` (routine console output). The suite checks capture validation when timing is off.
  - **Output Verification**: Asserts bit-level equivalence between memory buffer captures, reference gold data, and reloaded on-disk export images.

### Automated Failure Diagnostics
When any case in the Full Test Suite encounters a regression or discrepancy exceeding tolerance:
- Failure artifacts are saved to `./fails/TEST_SUITE/TEST_CASE/`.
- Saved artifacts include:
  1. `*_actual.bmp` & `*_actual.csv`: The current render output.
  2. `*_gold.bmp` & `*_gold.csv`: The reference gold image.
  3. `*_diff.bmp`: A high-contrast visual difference map highlighting failing pixel locations.

---

## 7. Python & Cython Test Suite (`pytest`)

- **Driver**: `.venv/bin/pytest src/riley/pytests/`
- **Location**: [`src/riley/pytests/`](../src/riley/pytests)

The **Python Test Suite** provides 640+ automated test cases covering:
1. **Mesh Pipeline & Conversions**: Element connectivity verification, quadratic-to-linear order reduction, surface extraction, and polygon triangulation.
2. **File I/O & Exodus Pipeline**: Multi-block Exodus II `.e` and CSV file reading/writing.
3. **Texture & UV Tools**: Image loading/saving (BMP, TIFF) and centered planar UV projection.
4. **End-to-End Demo Parity**: Verification that Python demos produce identical pixel output to the corresponding Zig demo binaries.

### Running Pytests

Run the full packaged Python test suite with:

```bash
python -m pytest --pyargs riley.pytests -s
```

or via the CLI wrapper:

```bash
python -m riley test
```

### Procedural speckle checks

```bash
python -m pytest --pyargs riley.pytests.test_speckles -s
```

These in-memory tests exercise direct and shader-pipe rendering for disk,
Gaussian, and Perlin patterns, output transforms, and error reporting through
Cython. The demo parity suite below separately compares saved BMPs for the
procedural plane, sphere, and rabbit against their Zig counterparts.

### Python-to-Zig Demo Parity Checks

To compare Python bindings against Zig demo outputs specifically:

```bash
python -m pytest --pyargs riley.pytests.test_riley -s
```

To force a fresh Zig render instead of reusing cached demo BMPs:

```bash
RILEY_FORCE_ZIG_RENDER=1 python -m pytest --pyargs riley.pytests.test_riley -s
```

Individual packaged Python demos can also be run directly:

```bash
python -m riley demo00_quickstart
python -m riley demo00b_procedural_quickstart
python -m riley demo01_sphere
python -m riley demo01b_procedural_sphere
python -m riley demo02a_rabbits_mono
python -m riley demo02b_rabbits_rgb
python -m riley demo02c_rabbits_fields
python -m riley demo02d_rabbit_procedural
python -m riley demo03_dicuq
python -m riley demo03_dicuq_from_exodus
python -m riley demo04_stereocal
python -m riley demo05_cameramodels
python -m riley demo06_featurezoo
python -m riley demo07_shaderpipe_quickstart
python -m riley demo08_shaderpipe_gallery
python -m riley demo09_diciruq
python -m riley demo10_sphere_lit
```

Python demo output is written to `Path.cwd() / "out_riley_py" / "<demo-name>"`.

Both Zig and Python demos use two-digit numbering (`demo00`, `demo00b`,
`demo01`, …, `demo10`) in source filenames, CLI/build commands, and output
directories. `zig build run-all-demos` includes the three
[procedural speckle demos](./PROCEDURAL.md#runnable-procedural-tutorials).

The Zig demos use the same numbered names and ordering:
- The rabbit scene demos (`demo02a`, `demo02b`, `demo02c`) share mesh loading, shader setup, and layout in `src/demo_rabbits_common.zig`; the Python variants share `demo_rabbits_common.py`.
- Rabbit parity checks require greater than 10% foreground coverage in every render, ensuring blank or unrendered frames cannot pass verification.
- Demos that clear previous output share `src/demo_common.zig` (`demo_common.resetOutputDir`). This removes the named demo output directory and recreates it cleanly.
- `demo05_cameramodels` renders all 6 distortion families with pixel-box, Gaussian (separable/non-separable), aligned anisotropic Gaussian, and rotated anisotropic Gaussian PSFs across all 3 buffer modes (90 comparison images per run under `<distortion>/<psf>/<buffer-mode>/`). Parity checks require the entire matrix to match.

`demo08_shaderpipe_gallery` has six compositions: modulation, RGB identity,
mono expression blending, emissivity visualisation, RGB expressions, and a
four-field expression. Each expression output ends with its own `store` operation.
The RGB expression writes one colour image; the four-field expression writes
separate TIFFs for the horizontal/vertical gradients, their product, and their
squared difference. Both Zig and Python demos use the same programs, and demo
parity checks require all four field images and the RGB image.

## Public API and C ABI checks

Run `zig build test-public-api` and `zig build test-c-abi` in Debug after changing
the public facade or language boundary. `python scripts/gen_c_abi.py --check`
checks generated declarations; `test-c-abi` compares every descriptor size,
alignment, and field offset with a C compiler reference. See the [render data
flow](README.md#api-and-render-data-flow) for the native input and lifetime model.

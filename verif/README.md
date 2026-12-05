# Riley paper verification

The suite calls this checkout's Zig renderer and numerical kernels through
standalone executables. It needs Zig 0.17.1 and a Python 3.11+ environment with
NumPy and SciPy. Python evaluates the references independently and uses
the native executables for Riley results. The mesh and legacy one-element inputs are bundled,
with provenance in [assets/README.md](assets/README.md).

```sh
uv pip install -r verif/requirements.txt
python verif/verif_compile.py
python -m unittest discover -s verif -p test_reference.py
python verif/run_verif_all.py --smoke
python verif/run_verif_all.py
```

Activate the project virtual environment first, or use its Python explicitly.
The suite runs offline after dependency installation. The compiler wrapper selects
f64, SIMD on and the configured build mode, normally ReleaseFast. The Zig
verification targets install directly into the checkout's `bin/` directory.
Use the matching Zig target and Python script to run one case.

```sh
zig build verif_c2_distorted_material_recovery -Dprecision=f64 -Dsimd=on -Doptimize=ReleaseFast
python verif/verif_c2_distorted_material_recovery.py
```

The aggregate Zig target is `verif`. The nine installed verification commands
share one native executable to avoid compiling the same production raster
pipeline nine times. Each Python entry point preflights its own executable and
the appropriate assets. The all-runner preflights its entire selection before
starting and accepts repeated `--case` flags. Both runners accept `--output`.

## Studies

| ID | Study and reference |
| --- | --- |
| A1 | Prescribed parent coordinates, independent pinhole forward projection, production element inversion |
| A2 | Prescribed normalised coordinates, independent lens forward model, production lens inversion |
| B1 | Pixel masks from projected, independently refined element boundaries |
| B2 | Signed principal-point shifts checked against a locally isolated forward-edge crossing |
| C1 | Dense material coordinates from the 13 closed-form pinhole inverses |
| C2 | Prescribed interior material points aligned to pixel centres with shifted distorted cameras |
| D | Pinhole root selection against an independently refined, multi-start numerical oracle |
| E | Box-sampling convergence against the finest numerical rabbit render |
| F | Signed visibility gaps compared to individual rabbit masks, with order reversal and winding and seam controls |

The baseline B/C cameras use the settings in `verif_params.py`. Pixel centres
are at half-integer raster coordinates, x right and y down. World coordinates
are supplied in Riley's OpenGL convention, x right, y up, and negative z in
front of the camera. Positive depth is used in the independent calculations.
Manufactured B/C/D meshes transpose canonical parent axes in native
connectivity to preserve front-facing winding. The shader emits native
coordinates, converted back to unit coordinates for analysis.

B1 doubles each edge's reference sample density until two successive pixel
masks agree. Its boundary-equivalence audit compares QUAD8 and QUAD9 and
checks that the QUAD9 centre perturbation preserves the matching silhouette.
B2 uses the two configured signed offsets for each applicable
axis, and estimates the expected sign from the local forward curve at the
actual interrogation pixel. C1 compares independent coverage as well as
material and reprojection error. C2 preserves geometry across each camera
batch. The distortion condition field is the minimum sampled eigenvalue of
the symmetric part of the lens Jacobian over an expanded relevant field of
view. The recorded value is a numerical qualification for the sampled lens
domain.

E uses all five rabbit element types and treats SS32 as a numerical reference.
F computes a face-on working distance from the legacy framing and overlap
settings and holds the meshes' transverse world positions fixed during the
signed depth sweep. Individual masks are recomputed at each depth state.

## Multiple roots

```sh
python verif/gengold_d_multiroot.py --smoke
python verif/gengold_d_multiroot.py
python verif/verif_d_multiroot.py
```

D generates missing or stale references on demand and resumes complete
geometry checkpoints. Independent geometry and oracle batches use up to 11
processes with single-threaded BLAS. The default random quota is 1,000
accepted geometries each for TRI6, QUAD8 and QUAD9. TRI3 and QUAD4 provide
deterministic controls. The manifest records rejected candidate counts.
Rejecting candidates changes the accepted Latin hypercube distributions.
Random geometries must have a conservative global injectivity certificate
for their physical planar projection. The accepted geometries also undergo
nested checks for positive depth and nondegenerate surface Jacobians.

D covers deterministic edge, corner, oblique and coupled cusp folds. The
QUAD8/QUAD9 interior fold cases use a physical graph with a closed, negative
facing component verified on three meshes of the parent domain. The off-centre
variant has a front-facing centroid. The oracle stores sorted roots from
independent dense seed grids, along with stability history, conditioning flags
and closed-form checks where available. Seed-grid stability is empirical.
Root sets with overlapping numerical uncertainty estimates or counts beyond
the polynomial intersection bound are unresolved. Stable boundary, tangent
and depth-tie probes are counted separately.

The automatic fast and robust render comparisons use the production pipeline,
including its facing classifier, hulls and culling. Each manufactured camera
places the chosen pinhole ray at the centre pixel of a small sensor crop,
keeping the focal scale and ray unchanged. A four-channel nodal shader emits
native parent coordinates, coverage and camera-space depth. The isolated
forced-single and multi-seed diagnostics call Riley's production Newton
kernel. The diagnostic multi-seed search selects the nearest converged root,
with and without facing filtering. Its seed schedule differs from the renderer's
child-hull search. Forced-single outcomes on independent multi-root rays are
recorded as negative controls. The native diagnostics expose selected roots,
so their comparisons measure selected-root accuracy.

D reference CSVs have schema version 1 and put `xi`, `eta` and nodes in native
convention. Their camera JSON uses `size` in pixels, `principal` in raster
pixels, `pitch` and `focal` in metres, `position` in world metres when supplied,
`ss` as samples per axis, and `lens` as dimensionless coefficients. The D
camera pose is identity at the origin. A hit's depth is positive camera-space
Z. Comparison CSVs report recovered parent points in unit canonical
coordinates. References and checkpoint hashes are recorded under
`gold/verif_new/d_multiroot/`.

## Results and resource limits

The default result directories are `verif/results/<id>_<tag>/` and
`verif/results/smoke/<id>_<tag>/`. Every case writes configurations, rows,
summary, metadata and a failure directory. Any failed or unresolved intended
test makes the runner return a nonzero status. Passing raw image stacks are
discarded. Failure artifacts contain lossless arrays and use a 32-artifact
per-case budget to retain disk headroom. CSV rows retain failure coordinates,
values and replay inputs after the budget is reached. Native process failures
also preserve the exact JSON request. Re-run that request with the
corresponding native executable and redirect its FP64 output when debugging.

A dense 1024 × 1024 channel occupies 8 MiB. The batch controller budgets the
camera output and reserves scratch headroom before selecting a render batch.
D renders independent geometry batches with one native worker per subprocess.
The full result can take minutes or longer depending on the machine. Settings,
outputs and generated gold are separate from Riley's runtime dependencies.

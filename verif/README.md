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
python verif/generate_verif_d_cases.py
python verif/generate_verif_d_cases.py --validate
python verif/verif_d_multiroot.py
python verif/verif_d_multiroot.py --case-id tri6-A-primary-o01-front_to_front-moderate-r0-256-nominal
```

The full Case D run uses [verif_d_cases.json](verif_d_cases.json). Its
case IDs join to the verification CSVs. Pass a CSV ray ID to
`verif_d_multiroot.py --ray-id` to replay an individual probe. Oracle arrays
live in the checkpoint paths listed in the manifest. Generation uses the
existing legacy full oracle population for the five controls and 3,000 random
geometries. The current directional midside limits are applied to that
population without drawing replacements. Legacy reference files remain
available for comparison.

The new A–C generator uses a ruled quadratic strip with an independent depth
coordinate. Its projected Jacobian has critical lines at the in-domain roots
of an analytic quadratic. One crossing pair forms the ordinary fold. A fold
parallel to any parent edge within 1° is A. Of the remaining folds, B crosses
adjacent parent edges within half an edge length of their common corner.
Other two-crossing folds are C. The overlap is the intersection of the
individually projected branches divided by their union. Projected boundary
sampling is doubled until successive ratios differ by at most 0.0001. The
root oracle also compares its numerical roots against the ray–strip quadratic.
On the overlap, front-to-front has the nearer branch facing away from the
camera and the farther branch facing toward it. Back-to-back reverses those
orientations. Requested slots without a valid fit are recorded. Supplemental
in-plane views of accepted cases fill family quotas separately from those
requested slots.

D verifies the actual cusp through a triple root of the analytic ray cubic.
E and F require one closed parent-domain critical contour, containing the
parent centre for E and excluding it for F. Their projected areas use
polygonized critical and boundary curves with independent region root counts.
The oracle stores roots from independent dense seed grids and flags numerical
uncertainty. Unresolved probes are tracked separately. Geometry quality
checks, tolerances, camera settings and reference coordinates are included
in the manifest.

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

## A0 single-start solver limits

A0 measures production fast SIMD Newton directly, using the A1 camera and a
centroid seed for every probe. It writes per-element sweep, limits, nodes,
failures and transitions CSVs plus `run_metadata.json`. The smoke profile is
the default. A0 runs separately from the aggregate paper verification runner.

```sh
zig build verif -Dprecision=f64 -Dsimd=on -Dnewton-solver=fast -Doptimize=ReleaseFast
python verif/verif_a1_element_reprojection.py
python -m unittest discover -s verif -p test_a0.py
python verif/verif_a0.py
python verif/verif_a0.py --profile full --estimate
python verif/verif_a0.py --profile full
python verif/verif_a0.py --profile focused --case A0.6 --ratio 32 --element quad9
python verif/verif_a0.py --profile focused --case A0.6 --ratio 32 --element quad9 --edge 0 --direction 4 --axes 101
```

Use `--output` to keep profiles in separate directories. The default paths
are `out/smoke/verif_a0` and `out/verif_a0`. `--axes`, `--sphere` and
`--workers` control the probe lattice, number of Fibonacci directions in
addition to the exact directions, and independent trajectory workers.
`--pixel-tol` defaults to `1e-6` pixels and `--parent-tol` defaults to
`1e-8` in canonical unit coordinates. A1's `1e-4`-pixel acceptance rule is
also reported. If using a Debug build, pass `--build-mode Debug` to record it
in the metadata. `--all-failures` saves every failing probe.

Replay an evaluation and probe using IDs in the corresponding failure table.

```sh
python verif/verif_a0.py --replay SWEEP_CSV EVALUATION_ID PROBE_ID
```

Descriptor edge numbers use the independent reference order. The sweep lists
edges and signed perturbation components in native order as well. The nodes
table uses native connectivity, in metres, and records the full evaluated
geometry. The reported iteration count is the number of residual evaluations
through the fast SIMD kernel. The solver accepts continuous targets without
sensor clipping. Boundary probes exercise Newton's parent-domain acceptance.

The geometry evidence column distinguishes exact positivity of a preconditioned
perspective Jacobian's symmetric part, exact separated-coordinate checks, and
exact witnesses of opposite projected orientation or vertex singularity.
These exact checks operate on the binary64 coordinates passed to the driver.
The derivative diagnostics use the fixed probe grid and are sampled. Bounds
can be inconclusive even for an injective projection. Such observations stay
in the sweep CSV as exploratory, and parent recovery contributes to a failure
limit only on a confirmed admissible element. Probe outcomes use the precedence
of the `outcomes` metadata field, with all failure classes taking precedence
over a pass. Solver and geometry brackets have separate entries in the
transitions CSV.

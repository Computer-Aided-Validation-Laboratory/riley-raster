"""Centralised figure and table captions for the Riley paper verification bundle.

Naming convention: <CASE>_<FIG|TAB>_<TAG>
"""

import verif_params as p

# ---------------------------------------------------------------------------
# Overview
# ---------------------------------------------------------------------------
OVERVIEW_TAB_DISTORTION = (
    "Common Brown--Conrady distortion cases for A2, B1, B2, and C2."
)

# ---------------------------------------------------------------------------
# Case A1 — Element Newton inverse solver
# ---------------------------------------------------------------------------
A1_FIG_SHEAR = (
    r"Newton inverse solver reprojection error maps for the shear test in Case A1 "
    r"using the standard $1024\times1024$ sensor. Axes are in element parent "
    r"coordinates. Each panel has its own error scale."
)
A1_FIG_BULGE = (
    r"Newton inverse solver reprojection error maps for the bulge tests in Case A1 "
    r"using the standard $1024\times1024$ sensor. Axes are in element parent "
    r"coordinates. Each panel has its own error scale."
)
A1_TAB_RESULTS = (
    r"Newton inverse solver reprojection accuracy for the original stable geometries "
    r"evaluated on the current A1 parent grid using the standard $1024\times1024$ sensor."
)

# ---------------------------------------------------------------------------
# Case A2 — Lens distortion inversion
# ---------------------------------------------------------------------------
A2_FIG_REPROJECTION = (
    r"Case A2 lens-inversion reprojection error on a $1024\times1024$ sensor. "
    r"Each panel shows a $101\times101$ probe grid with its own linear error "
    r"scale marked with its maximum error. Raster coordinates run right and down. "
    r"The zero-coefficient Brown--Conrady control has zero error."
)
A2_TAB_RESULTS = (
    r"Case A2 lens-inversion reprojection errors and Newton updates on a "
    r"$101\times101$ grid for the $1024\times1024$ sensor. A zero count indicates "
    r"that the initial estimate already satisfies the residual tolerance."
)

# ---------------------------------------------------------------------------
# Cases B1 and B2 — Silhouette and edge coverage
# ---------------------------------------------------------------------------
B_TAB_CONFIGURATIONS = (
    r"Manufactured geometries for verification cases B1 and B2. "
    r"$L$ is the distance between adjacent corner nodes of the undeformed element."
)
B1_FIG_OVERVIEW = (
    "B1 silhouettes at the baseline settings with the Control preset. All panels use the same raster crop. "
    "Dashes mark unavailable combinations."
)
B1_FIG_BARREL = (
    r"B1 silhouettes of sensor-aligned ($0^\circ$), $1000\,\mathrm{px}$ regular elements across the full "
    r"$1024\times1024$ sensor under the Strong barrel preset."
)

# ---------------------------------------------------------------------------
# Cases C1 and C2 — Material-point recovery
# ---------------------------------------------------------------------------
C1_TAB_GEOMETRIES = (
    r"Manufactured element geometries for C1 in Riley's parent coordinates "
    r"\((\xi,\eta)\). The undeformed map is \((x,y,d)=(\xi,\eta,1)\), where \(d=-z\) "
    r"is depth along the camera's viewing direction. The table lists the "
    r"components changed by deformation \(\delta\). The last column lists "
    r"the discrete deformation values tested at the baseline width, rotation, "
    r"aspect ratio and anchor. The rescaled geometries also use paired "
    r"intermediate values at other settings. Values are shown to "
    r"two significant figures. See Table~\ref{tab:verification_case_c1_sweep} "
    r"for the other inputs."
)
C1_TAB_SWEEP = (
    "C1 input sweep for each geometry. The deterministic sweep varies one "
    f"parameter at a time about the baseline. Each family also samples {p.C_LHS} "
    r"Latin hypercube settings. The rescaled geometries pair positive and negative "
    r"deformations at each sampled placement. Width is sampled logarithmically, and "
    r"the anchor coordinates vary independently between the centre and corner."
)
C1_TAB_RESULTS = (
    "Undistorted material-point recovery accuracy (C1). The material-coordinate "
    "difference is expressed in pixel-equivalent units using the nominal element scale "
    "and aspect ratio. RMS and maximum errors pool finite samples covered by both Riley "
    "and the reference, excluding boundary ties. {passed:,} of {total:,} configurations "
    "passed and {nonfinite:,} material errors were nonfinite."
)
C2_TAB_RESULTS = (
    "Distorted material-point recovery accuracy (C2). RMS and maximum material-coordinate "
    "errors pool finite on-sensor probe errors across the Brown--Conrady presets and "
    "placements for each geometry. Errors are reported in pixel-equivalent units using "
    "the nominal element scale and aspect ratio. {passed:,} of {on_sensor:,} on-sensor "
    "probes passed, and {off_sensor:,} off-sensor probes were skipped."
)

# ---------------------------------------------------------------------------
# Case E — Pixel integration / anti-aliasing
# ---------------------------------------------------------------------------
E_FIG_SUBSAMPLING = (
    r"Anti-aliasing convergence for the \texttt{tri6} rabbit mesh with a "
    r"constant analytic function shader at low resolution from the original "
    r"refinement study (Case E setup). $SS$ denotes pixel sub-sampling. The "
    r"reference render is shown at the top, followed by the difference maps "
    r"in descending $SS$ order, and the lowest-SS render at the bottom. "
    r"The difference images are plotted in 8-bit grey levels denoted by GL."
)
E_FIG_RMSE = (
    r"Convergence of the root mean square error (RMSE) for the low-resolution "
    r"(a) and high-resolution (b) difference images from the original refinement "
    r"study (Case E setup). $SS$ is the number of samples per pixel axis and GL "
    r"denotes 8-bit grey levels."
)

# ---------------------------------------------------------------------------
# Case F — Visibility / depth buffer
# ---------------------------------------------------------------------------
F_FIG_VISIBILITY = (
    r"Rabbit visibility illustration from the original depth-buffer study, "
    r"using the \texttt{tri6} example that preceded Case F. Panels show (a) "
    r"both meshes, (b) the front mesh only, and (c) the difference image."
)

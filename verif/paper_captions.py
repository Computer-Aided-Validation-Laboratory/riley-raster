"""Centralised figure and table captions for the Riley paper verification bundle.

Naming convention: <CASE>_<FIG|TAB>_<TAG>
"""

import verif_params as p

# ---------------------------------------------------------------------------
# Overview
# ---------------------------------------------------------------------------
OVERVIEW_TAB_CASES = (
    "Summary of Riley verification cases A1--E, their targets, quantified "
    "metrics, tested element types, and camera models."
)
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
    "and aspect ratio. RMSE and maximum errors pool finite samples covered by both Riley "
    "and the reference, excluding boundary ties. {passed:,} of {total:,} configurations "
    "passed and {nonfinite:,} material errors were nonfinite."
)
C2_TAB_RESULTS = (
    "Distorted material-point recovery accuracy (C2). RMSE and maximum material-coordinate "
    "errors pool finite on-sensor probe errors across the Brown--Conrady presets and "
    "placements for each geometry. Errors are reported in pixel-equivalent units using "
    "the nominal element scale and aspect ratio. {passed:,} of {on_sensor:,} on-sensor "
    "probes passed, and {off_sensor:,} off-sensor probes were skipped."
)

# ---------------------------------------------------------------------------
# Case D — Pixel integration / anti-aliasing
# ---------------------------------------------------------------------------
D_FIG_SUBSAMPLING = (
    r"Anti-aliasing convergence for the \texttt{tri6} rabbit mesh with a "
    r"checker analytic function shader at low resolution ($160\times100\,\mathrm{px}$) "
    r"for Case D. $r_{\mathrm{px}}$ denotes pixel sub-sampling. The $r_{\mathrm{px}}=128$ reference render "
    r"is shown at the top, followed by representative difference maps at $r_{\mathrm{px}}=16$, $4$, and $1$, "
    r"and the $r_{\mathrm{px}}=1$ render at the bottom. Difference images are plotted in 8-bit grey levels (GL)."
)
D_FIG_RMSE = (
    r"Convergence of the root mean square error (RMSE) relative to the $r_{\mathrm{px}}=128$ "
    r"reference for the high-resolution ($640\times400\,\mathrm{px}$) images in Case D "
    r"across all five supported element types. $r_{\mathrm{px}}$ is the number of samples per pixel "
    r"axis and GL denotes 8-bit grey levels."
)

# ---------------------------------------------------------------------------
# Case E — Visibility / depth buffer
# ---------------------------------------------------------------------------
E_FIG_VISIBILITY = (
    r"Case E depth-buffer visibility example (\texttt{tri3}/\texttt{tri6}, "
    r"$\Delta z / z = 10^{-8}$). Panels show (a) the front Riley mesh rendered "
    r"alone (intensity $1.0$), (b) the rear Feebs mesh rendered alone (intensity "
    r"$0.5$), and (c) their analytic combination, which matches the two-mesh "
    r"\texttt{Riley} render pixel-for-pixel."
)

# ---------------------------------------------------------------------------
# Case F — Multi-root / folded-surface intersection recovery
# ---------------------------------------------------------------------------
F_TAB_INPUTS = (
    "Manufactured fold topologies, random LHS population, production sphere "
    "meshes, and planar control used in Case F under a pinhole camera. "
    "Each geometry is compared against an independent multi-root oracle."
)
F_TAB_CLASSIFIER = (
    "Case F Bernstein classifier confusion matrix across higher-order "
    "single-root and multi-root geometries (\\texttt{{tri6}}, \\texttt{{quad8}}, "
    "\\texttt{{quad9}}). No single-root or multi-root geometry was misclassified "
    "as back-facing. All {multi_total:,} multi-root geometries (100.0\\%) were "
    "routed to the multi-root solver, while {overrouted:,} of {single_total:,} "
    "single-root geometries ({overroute_pct:.2f}\\%) were conservatively routed "
    "to the multi-root path."
)
F_TAB_SAMPLE_SUCCESS = (
    "Case F sample success rates (\\%) by fold topology, element type, and solver "
    "mode: single-root (\\texttt{{singleroot}}), fast multi-root (\\texttt{{multiroot\\_fast}}), "
    "and robust multi-root (\\texttt{{multiroot\\_robust}}). Overall sample success across "
    "{total_samples:,} samples is {single_pct:.2f}\\% (single-root), {fast_pct:.2f}\\% (fast), "
    "and {robust_pct:.2f}\\% (robust)."
)
F_TAB_CASE_SUCCESS = (
    "Case F geometry-level case success rates (\\%) by fold topology, element type, "
    "and solver mode. A case succeeds when every tested sample on that geometry passes. "
    "Overall case success across {total_cases:,} cases is {single_pct:.1f}\\% (single-root), "
    "{fast_pct:.1f}\\% (fast), and {robust_pct:.1f}\\% (robust)."
)
F_TAB_SPHERE = (
    "Case F sample success rates (\\%) on the production sphere meshes (\\texttt{{sphere200}} "
    "and \\texttt{{sphere2000}}, {samples_per_mesh:,} tested samples per mesh and element type) "
    "by solver mode."
)

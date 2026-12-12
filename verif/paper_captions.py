# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Centralised figure and table captions for the Riley paper verification bundle.

Naming convention: <CASE>_<FIG|TAB>_<TAG>
"""

import verif_params as p

# ---------------------------------------------------------------------------
# Overview
# ---------------------------------------------------------------------------
OVERVIEW_TAB_CASES = (
    "Summary of Riley verification cases A--E including their targets, quantified "
    "metrics, tested element types, and camera models."
)
OVERVIEW_TAB_DISTORTION = (
    "Common Brown--Conrady distortion cases for A2, B1, B2, and C2."
)

# ---------------------------------------------------------------------------
# Case A1 — Element Newton inverse solver
# ---------------------------------------------------------------------------
A1_FIG_SHEAR = (
    r"Newton inverse solver reprojection error maps for the shear test in Case A1."
)
A1_FIG_BULGE = (
    r"Newton inverse solver reprojection error maps for the bulge tests in Case A1."
)
A1_TAB_RESULTS = (
    r"Newton inverse solver reprojection accuracy for stable geometries."
)

# ---------------------------------------------------------------------------
# Case A2 — Lens distortion inversion
# ---------------------------------------------------------------------------
A2_FIG_REPROJECTION = (
    r"Case A2 lens-inversion reprojection error on a $1024\times1024$ sensor. "
    r"Each panel shows a $101\times101$ probe grid."
)
A2_TAB_RESULTS = (
    r"Case A2 lens-inversion reprojection errors and Newton updates on a "
    r"$101\times101$ grid for the $1024\times1024$ sensor."
)

# ---------------------------------------------------------------------------
# Cases B1 and B2 — Silhouette and edge coverage
# ---------------------------------------------------------------------------
B_TAB_CONFIGURATIONS = (
    r"Element geometries for verification cases B1 and B2. "
    r"$L$ is the distance between adjacent corner nodes of the undeformed "
    r"equilateral element."
)
B1_FIG_OVERVIEW = (
    "Case B1 silhouettes at the baseline settings with the pinhole camera mode. "
    "Dashes mark unavailable combinations."
)
B1_FIG_BARREL = (
    r"Case B1 silhouettes of sensor-aligned ($0^\circ$), $1000\,\mathrm{px}$ regular elements across the full "
    r"$1024\times1024$ sensor under the strong-barrel camera distortion case."
)

# ---------------------------------------------------------------------------
# Cases C1 and C2 — Material-point recovery
# ---------------------------------------------------------------------------
C1_TAB_GEOMETRIES = (
    r"Element geometries for case C1 in Riley's parent coordinates "
    r"\((\xi,\eta)\). The undeformed map is \((x,y,d)=(\xi,\eta,1)\), where \(d=-z\) "
    r"is depth along the camera's viewing direction. The table lists the "
    r"components changed by deformation \(\delta\)."
)
C1_TAB_SWEEP = (
    "Case C1 parameter sweep for each geometry. The sweep varies each "
    f"parameter independently from the baseline. Each family also samples {p.C_LHS} "
    r"Latin hypercube settings. "
)
C1_TAB_RESULTS = (
    "Undistorted material-point recovery accuracy  for case C1. The material-coordinate "
    "difference is expressed in pixel units using the nominal element scale "
    "and aspect ratio."
)
C2_TAB_RESULTS = (
    "Distorted material-point recovery accuracy for C2. RMSE and maximum "
    "material-coordinate errors pool across the Brown--Conrady presets and "
    "parameters for each geometry. Errors are reported in pixel  units using "
    "the nominal element scale and aspect ratio."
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
    r"$\Delta z / z = 10^{-8}$). Panels show (a) the front rabbit mesh rendered "
    r"alone, (b) the rear rabbit mesh rendered alone, and (c) their analytic "
    r"combination, which matches the \texttt{Riley} render exactly."
)

# ---------------------------------------------------------------------------
# Case F — Multi-root / folded-surface intersection recovery
# ---------------------------------------------------------------------------
F_TAB_INPUTS = (
    "Element fold topologies, random LHS population, production sphere "
    "meshes, and planar control used in Case F under a pinhole camera."
)
F_TAB_CLASSIFIER = (
    "Case F Bernstein classifier confusion matrix across higher-order "
    "single-root and multi-root geometries (\\texttt{{tri6}}, \\texttt{{quad8}}, "
    "\\texttt{{quad9}})."
)
F_TAB_SAMPLE_SUCCESS = (
    "Case F sample success rates (\\%) by fold topology, element type, and solver "
    "mode: single-root (\\texttt{{singleroot}}), fast multi-root (\\texttt{{multiroot\\_fast}}), "
    "and robust multi-root (\\texttt{{multiroot\\_robust}})."
)
F_TAB_CASE_SUCCESS = (
    "Case F success rates (\\%) by fold topology, element type, "
    "and solver mode. A case succeeds when every tested sample on that geometry passes."
)
F_TAB_SPHERE = (
    "Case F sample success rates (\\%) on the production sphere meshes (\\texttt{{sphere200}} "
    "and \\texttt{{sphere2000}})."
)

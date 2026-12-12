#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the common verification overview and lens tables."""

import paper_captions as cap
from paper_figs_common import finalize_bundle, parse_args
import verif_params as p


def cases_table():
    rows = (
        ("A1", "Element Newton inverse solver",
         "RMSE and max reprojection error [px]",
         r"\texttt{quad4}, \texttt{tri6}, \texttt{quad8}, \texttt{quad9}", "Pinhole"),
        ("A2", "Lens distortion inversion",
         "RMSE and max reprojection error [px]",
         "Sensor grid", "6 Brown--Conrady"),
        ("B1", "Element silhouette and boundary coverage",
         "Pixel-exact binary mask match (pass/fail)",
         "All", "6 Brown--Conrady"),
        ("B2", "Sub-pixel edge detection",
         r"Inside/outside classification across $\pm 10^{-5}\,\mathrm{px}$ normal offsets (pass/fail)",
         "All", "6 Brown--Conrady"),
        ("C1", "Undistorted material-point recovery",
         "RMSE and max pixel-equivalent material error [px]",
         "All", "Pinhole"),
        ("C2", "Distorted material-point recovery",
         "RMSE and max pixel-equivalent material error [px]",
         "All", "6 Brown--Conrady"),
        ("D", r"Pixel integration and anti-aliasing ($r_{\mathrm{px}}$)",
         r"Image RMSE vs.\ $r_{\mathrm{px}}=128$ reference [GL]",
         "All", "Pinhole"),
        ("E", "Depth-buffer visibility and occlusion",
         "Exact pixel match vs.\\ composed single-mesh reference (0 mismatches)",
         "All", "Pinhole"),
    )
    body = "\n".join(" & ".join(row) + r" \\" for row in rows)
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\setlength{{\tabcolsep}}{{4pt}}
\caption{{{cap.OVERVIEW_TAB_CASES}}}
\label{{tab:verif_overview_cases}}
\begin{{tabulary}}{{\textwidth}}{{lLLll}}
\hline
Case & Target & Verification metric & Elements & Camera \\
\hline
{body}
\hline
\end{{tabulary}}
\end{{table}}
"""


def distortion_table():
    rows = []
    for name, label in p.DISTORTION_CASES.items():
        model = p.LENSES[name]["brown"]
        coefficients = [f"{model[key]:g}" for key in ("k1", "k2", "k3", "p1", "p2")]
        rows.append(" & ".join((label, *coefficients)) + r" \\")
    body = "\n".join(rows)
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\caption{{{cap.OVERVIEW_TAB_DISTORTION}}}
\label{{tab:verif_overview_distortion}}
\begin{{tabular}}{{lrrrrr}}
\hline
Distortion case & $k_1$ & $k_2$ & $k_3$ & $p_1$ & $p_2$ \\
\hline
{body}
\hline
\end{{tabular}}
\end{{table}}
"""


def main():
    args = parse_args(__doc__)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_0_tab_camera.tex").unlink(missing_ok=True)
    (output / "verif_0_tab_cases.tex").write_text(cases_table(), encoding="utf-8")
    (output / "verif_0_tab_distortion.tex").write_text(distortion_table(), encoding="utf-8")
    finalize_bundle(args)


if __name__ == "__main__":
    main()

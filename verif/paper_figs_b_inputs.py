#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the shared B1 and B2 methods and configuration table."""

from collections import Counter

from boundary import configurations
import paper_captions as cap
from paper_figs_common import finalize_bundle, parse_args
import verif_params as p


CASE_NAMES = {
    "A": "Regular",
    "B": "Affine",
    "C": "Bulge Out",
    "D": "Bulge In",
    "E": "Oblique",
}


def section_tex():
    shear, extra_shear = p.B_SHEARS
    small_bulge, bulge = (rf"${value:.2f}L$" for value in p.B_BULGES)
    tri_inward = rf"${p.B_TRI_INWARD_BULGE_MAX:.2f}L$"
    angles = ", ".join(rf"${angle}^\circ$" for angle in p.B_ROTATIONS if angle != p.B_DEFAULT_ANGLE)
    families = (
        ("A", "All", "Face-on", rf"Rotate to {angles}, or move to the corner."),
        ("B", "All", rf"Shear ${shear:.2f}L$", rf"Shear ${extra_shear:.2f}L$"),
        ("C", "Higher-order", bulge, f"{small_bulge} bulge, or move to the corner."),
        ("D", "Higher-order", rf"{bulge}, except {tri_inward} for \texttt{{tri6}}",
         f"{small_bulge} bulge"),
        ("E", "All", rf"${p.B_INCLINATION}^\circ$ tilt, with {bulge} outward bulge for higher-order elements",
         r"\textemdash"),
    )
    case_counts = Counter(
        family
        for element in p.ELEMENTS
        for _, family, _ in configurations(element, smoke=False)
    )
    rows = "\n".join(
        " & ".join((CASE_NAMES[key], *cells, str(case_counts[key]))) + r" \\"
        for key, *cells in families
    )
    elements = ", ".join(rf"\texttt{{{name}}}" for name in p.ELEMENTS)
    widths = ", ".join(map(str, p.B_WIDTHS))
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\caption{{{cap.B_TAB_CONFIGURATIONS}}}
\label{{tab:verification_case_b_families}}
\begin{{tabulary}}{{\linewidth}}{{@{{}}llLLr@{{}}}}
\hline
Geometry & Elements & Baseline cases at \mbox{{\(L={widths}\) px}} & Additional cases at \mbox{{\(L={p.B_DEFAULT_WIDTH}\) px}} & Total cases \\
\hline
{rows}
\hline
\end{{tabulary}}
\end{{table}}
"""


def main():
    args = parse_args(__doc__)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_b1_tab_configurations.tex").write_text(section_tex(), encoding="utf-8")
    finalize_bundle(args)


if __name__ == "__main__":
    main()

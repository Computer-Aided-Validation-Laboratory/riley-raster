#!/usr/bin/env python3
"""Generate the shared B1 and B2 methods and configuration table."""

from collections import Counter

from boundary import configurations
from paper_figs_common import ASSEMBLY, parse_args, scientific
import verif_params as p


TABLE_CAPTION = (
    r"Manufactured geometries for verification cases B1 and B2. "
    r"$L$ is the distance between adjacent corner nodes of the undeformed element."
)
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
    higher = ", ".join(rf"\texttt{{{name}}}" for name in p.HIGH_ORDER)
    widths = ", ".join(map(str, p.B_WIDTHS))
    bracket = scientific(p.B2_TOL).strip("$")
    return rf"""B1 compares rendered silhouettes against independent reference masks.
B2 tests coverage on either side of projected edges. Both use the geometry
families in Table~\ref{{tab:verification_case_b_families}}. The five element types
are {elements}. The higher-order subset is {higher}.

The Regular triangles are equilateral and the Regular quadrilaterals are
square. Affine shears about the element centroid. The listed shear is
the horizontal displacement across the full undeformed height.
Bulge Out and Bulge In move each midside node normal to its original edge by
the listed distance. Oblique tilts about the local
\(y\) axis before in-plane rotation.

The baseline uses nominal \(L={p.B_DEFAULT_WIDTH}\) px, an in-plane rotation
of \({p.B_DEFAULT_ANGLE}^\circ\), and the ideal raster anchor \({p.CENTRE}\)
on a \({p.SIZE[0]}\times{p.SIZE[1]}\) sensor. Nominal \(L\) is the edge length
of the undeformed, face-on element in a pinhole view before scaling to fit.
The corner anchor is \({p.CORNER}\). The families in the table sweep nominal
\(L\) over {widths} px. The additional runs use nominal \(L={p.B_DEFAULT_WIDTH}\) px
and change one setting at a time from the baseline.
Both cases repeat these configurations with the six Brown--Conrady presets
listed in the verification overview. The table counts the shared
sweep configurations for each verification case, including all elements and lenses.
When needed, the geometry is
scaled down to keep the sampled projected boundary at least
{p.B_FRAME_MARGIN_PX} px from the sensor edge.

\begin{{table}}[!htbp]
\centering
\small
\caption{{{TABLE_CAPTION}}}
\label{{tab:verification_case_b_families}}
\begin{{tabulary}}{{\linewidth}}{{@{{}}llLLr@{{}}}}
\hline
Geometry & Elements & Baseline cases at \mbox{{\(L={widths}\) px}} & Additional cases at \mbox{{\(L={p.B_DEFAULT_WIDTH}\) px}} & Total cases \\
\hline
{rows}
\hline
\end{{tabulary}}
\end{{table}}

B1 also aligns a near-edge interior point in the Oblique case with a pixel centre.
These targeted runs cover all five elements and all six distortion cases.
The separate barrel figure shows the Regular geometry at the baseline
settings with the Strong barrel preset.

B2 samples {p.B2_POINTS} points on each edge, moving the first and last
samples {p.B2_MARGIN:g} inward in the edge parameter. At each eligible point,
it aligns the edge with a pixel centre, then shifts the principal point by
\(\pm {bracket}\) px along each raster axis whose absolute unit-normal
component is at least {p.B2_MIN_NORMAL:g}.
"""


def main():
    args = parse_args(__doc__)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_b1_tab_configurations.tex").write_text(section_tex(), encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")


if __name__ == "__main__":
    main()

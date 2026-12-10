#!/usr/bin/env python3
"""Generate the shared B1 and B2 element-family and input-sweep tables."""

from paper_figs_common import ASSEMBLY, parse_args, scientific
import verif_params as p


def elements(names):
    return ", ".join(rf"\texttt{{{name}}}" for name in names)


def tables():
    higher = tuple(name for name in p.ELEMENTS if name in p.HIGH_ORDER)
    all_elements = elements(p.ELEMENTS)
    high_elements = elements(higher)
    families = (
        ("A. Regular", all_elements, "Face-on, with no deformation."),
        ("B. Affine shear", all_elements, r"Add \(s y\) to the transverse \(x\) coordinate."),
        ("C. Outward bulge", high_elements, "Move every midside node outward."),
        ("D. Inward bulge", high_elements, "Move every midside node inward."),
        ("E. Oblique", all_elements,
         rf"Tilt by \({p.B_INCLINATION}^\circ\). Higher-order elements also bulge outward."),
    )
    family_rows = "\n".join(" & ".join(row) + r" \\" for row in families)
    angles = ", ".join(str(a) for a in p.B_ROTATIONS if a != p.B_DEFAULT_ANGLE)
    widths = ", ".join(map(str, p.B_WIDTHS))
    width = str(p.B_DEFAULT_WIDTH)
    shear, extra_shear = p.B_SHEARS
    small_bulge, bulge = p.B_BULGES
    sweep = (
        ("A", rf"Angles \({angles}\) degrees at centre. Corner at baseline angle."),
        ("B", rf"Shear \(s={extra_shear}\)."),
        ("C", rf"Corner placement. Smaller bulge \(|b|={small_bulge}\) at centre."),
        ("D", rf"Bulge magnitude \(|b|={small_bulge}\)."),
        ("E", "Baseline tilt and deformation throughout the width sweep."),
    )
    sweep_rows = "\n".join(" & ".join(row) + r" \\" for row in sweep)
    lens_names = ", ".join(
        "Brown--Conrady plus quadratic displacement" if lens == "brown_conrady_polynomial"
        else lens.replace("_", " ") for lens in p.PIPELINE_LENSES
    )
    stress = ", ".join(f"{k1:+g}" for k1 in p.B1_STRESS_RADIAL_K1.values())
    return (
        r"""\begin{table}[htbp]
\centering
\small
\caption{Manufactured element families shared by B1 and B2. Triangular
elements start from an equilateral shape and quadrilateral elements from a
square. Midside nodes move normal to their edges by a fraction \(|b|\) of
the corresponding edge length.}
\label{tab:verification_case_b_families}
\begin{tabular}{@{}llp{0.38\linewidth}@{}}
\hline
Family & Elements & Geometric change \\
\hline
""" + family_rows + r"""
\hline
\end{tabular}
\end{table}

\begin{table}[htbp]
\centering
\small
\caption{Shared B1 and B2 sweep. For each family, sweep nominal width over
""" + widths + r""" px at the centre. At the baseline width, make the listed
additional runs by changing one setting at a time. Repeat the entire
sweep in pinhole and under each pipeline lens. The baseline uses """ +
        rf"""{width} px nominal width, rotation \({p.B_DEFAULT_ANGLE}^\circ\),
shear \(s={shear}\), and bulge magnitude \(|b|={bulge}\) where applicable.
Centre and corner denote ideal raster anchors \({p.CENTRE}\) and
\({p.CORNER}\). The geometry is scaled down as needed to retain a
{p.B_FRAME_MARGIN_PX} px margin on the sampled projected boundary.""" + r"""}
\label{tab:verification_case_b_sweep}
\begin{tabular}{@{}lp{0.78\linewidth}@{}}
\hline
Family & Additional settings at the baseline width \\
\hline
""" + sweep_rows + r"""
\hline
\end{tabular}

\par\smallskip
\begin{minipage}{\linewidth}
""" + rf"""The family D baseline bulge for \texttt{{tri6}} is
\(|b|={p.B_TRI_INWARD_BULGE_MAX}\).
The pipeline lenses are {lens_names}.
B1 also aligns a near-edge interior point with a pixel centre for family E.
It uses pinhole for all elements and radial stress lenses
(\(k_1={stress}\), \(|b|={p.B1_STRESS_OUTWARD_BULGE}\)) for higher-order elements.
B2 samples {p.B2_POINTS} points per edge, with endpoints inset by
\({p.B2_MARGIN}\) in edge parameter. It applies paired principal-point shifts of
\(\pm {scientific(p.B2_TOL).strip('$')}\) px on axes whose absolute unit-normal
component is at least \({p.B2_MIN_NORMAL}\).""" + r"""
\end{minipage}
\end{table}
"""
    )


def main():
    args = parse_args(__doc__)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "tabs_b_inputs.tex").write_text(tables(), encoding="utf-8")
    (output / "figures.tex").write_text(ASSEMBLY, encoding="utf-8")


if __name__ == "__main__":
    main()

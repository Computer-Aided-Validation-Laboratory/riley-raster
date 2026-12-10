#!/usr/bin/env python3
"""Generate the common verification camera and lens tables."""

from paper_figs_common import ASSEMBLY, parse_args
import verif_params as p


CAMERA_CAPTION = (
    "Standard verification camera. Individual cases specify any changes "
    "to sensor size, focal length, principal point, or sampling."
)
DISTORTION_CAPTION = (
    "Common Brown--Conrady distortion cases for A2, B1, B2, and C2."
)


def camera_table():
    width, height = p.SIZE
    rows = (
        ("Sensor size", rf"${width}\times {height}$ px"),
        ("Pixel pitch", rf"${p.PITCH * 1e6:g}\,\mu\mathrm{{m}}$"),
        ("Focal length", f"{p.FOCAL * 1000:g} mm"),
        ("Principal point", rf"$({width / 2:g}, {height / 2:g})$ px"),
        ("Samples per pixel", "1"),
    )
    body = "\n".join(" & ".join(row) + r" \\" for row in rows)
    return rf"""\begin{{table}}[!htbp]
\centering
\caption{{{CAMERA_CAPTION}}}
\label{{tab:verif_overview_camera}}
\begin{{tabular}}{{ll}}
\hline
Parameter & Value \\
\hline
{body}
\hline
\end{{tabular}}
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
\caption{{{DISTORTION_CAPTION}}}
\label{{tab:verif_overview_distortion}}
\begin{{tabular}}{{lrrrrr}}
\hline
Distortion case & $k_1$ & $k_2$ & $k_3$ & $p_1$ & $p_2$ \\
\hline
{body}
\hline
\end{{tabular}}
\end{{table}}

Raster coordinates increase rightward and downward, with the centre of the
first pixel at \((0.5,0.5)\). All distortion coefficients are zero for Control,
which gives pinhole projection.
"""


def main():
    args = parse_args(__doc__)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_0_tab_camera.tex").write_text(camera_table(), encoding="utf-8")
    (output / "verif_0_tab_distortion.tex").write_text(distortion_table(), encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")


if __name__ == "__main__":
    main()

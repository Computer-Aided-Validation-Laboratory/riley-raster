#!/usr/bin/env python3
"""Generate the common verification lens table."""

from paper_figs_common import finalize_bundle, parse_args
import verif_params as p


DISTORTION_CAPTION = (
    "Common Brown--Conrady distortion cases for A2, B1, B2, and C2."
)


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
    (output / "verif_0_tab_camera.tex").unlink(missing_ok=True)
    (output / "verif_0_tab_distortion.tex").write_text(distortion_table(), encoding="utf-8")
    finalize_bundle(args)


if __name__ == "__main__":
    main()

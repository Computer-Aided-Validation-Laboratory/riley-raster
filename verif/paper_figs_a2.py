#!/usr/bin/env python3
"""Generate the A2 Brown–Conrady maps and tables from the native verification driver."""

from pathlib import Path
from tempfile import TemporaryDirectory

from common import Case, preflight
from inversion import a2
import paper_figs_a_params as style
from paper_figs_a_plot import plot_panel, subfigure
from paper_figs_common import ASSEMBLY, parse_args, scientific
import verif_params as p


def figures():
    panels = [
        subfigure(f"verif_a2_fig_{lens}.pdf", name, alignment="t")
        for lens, name in p.DISTORTION_CASES.items()
    ]
    rows = (" & ".join(panels[start:start + 3]) for start in range(0, len(panels), 3))
    return "\n".join([
        r"\begin{figure}[htbp]", r"\centering", r"\begin{tabular}{ccc}",
        *(row + r" \\" for row in rows), r"\end{tabular}",
        rf"\caption{{{style.A2_MAP_CAPTION}}}", r"\label{fig:verif_a2_reprojection}",
        r"\end{figure}", "",
    ])


def plot_maps(output, maps):
    width, height = p.SIZE
    dx = (width - 1) / (p.A2_GRID - 1)
    dy = (height - 1) / (p.A2_GRID - 1)
    extent = (.5 - dx / 2, width - .5 + dx / 2, height - .5 + dy / 2, .5 - dy / 2)
    for lens in p.DISTORTION_CASES:
        plot_panel(
            maps[lens], output / f"verif_a2_fig_{lens}.pdf",
            extent=extent, origin="upper", xlim=(0, width), ylim=(height, 0),
            xticks=(0, width // 2, width), yticks=(0, height // 2, height),
            xlabel="x [px]", ylabel="y [px]",
        )


def tables(case):
    parameters = []
    for lens, name in p.DISTORTION_CASES.items():
        coefficients = p.LENSES[lens]["brown"]
        values = [f"{coefficients[key]:g}" for key in ("k1", "k2", "k3", "p1", "p2")]
        parameters.append(" & ".join([name, *values]) + r" \\")

    results = []
    for config, row in zip(case.configs, case.rows, strict=True):
        lens = config["lens"]
        if row["status"] != "PASS" or row["iterations_max"] is None:
            raise RuntimeError(f"A2 did not pass with iteration counts: {lens}, {config['camera']['size']}")
        rms = scientific(row["reprojection_px_rms"])
        max_error = scientific(row["reprojection_px_max"])
        results.append(
            rf"{p.DISTORTION_CASES[lens]} & {rms} & {max_error} & "
            rf"{row['iterations_mean']:.3f} & {row['iterations_max']:.0f} \\"
        )
    lenses_tex = r"""\begin{table}[htbp]
\centering
\caption{""" + style.A2_LENSES_CAPTION + r"""}
\label{tab:verif_a2_lenses}
""" + style.TABLE_STYLE + r"""
\begin{tabular}{lrrrrr}
\hline
Case & $k_1$ & $k_2$ & $k_3$ & $p_1$ & $p_2$ \\
\hline
""" + "\n".join(parameters) + r"""
\hline
\end{tabular}
\end{table}
"""
    results_tex = r"""\begin{table}[htbp]
\centering
\caption{""" + style.A2_RESULTS_CAPTION + r"""}
\label{tab:verif_a2_results}
""" + style.TABLE_STYLE + r"""
\begin{tabular}{lrrrr}
\hline
Case & RMS Err. [px] & Max Err. [px] & Mean iters. & Max iters. \\
\hline
""" + "\n".join(results) + r"""
\hline
\end{tabular}
\end{table}
"""
    return lenses_tex, results_tex


def main():
    args = parse_args(__doc__)
    preflight(("A2",))
    with TemporaryDirectory(prefix="riley-paper-a2-") as work:
        case = Case("A2", False, Path(work))
        maps = {}
        a2(case, maps, sizes=(p.SIZE,))
        lenses_tex, results_tex = tables(case)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    plot_maps(output, maps)
    (output / "verif_a2_fig_reprojection.tex").write_text(figures(), encoding="utf-8")
    (output / "verif_a2_tab_lenses.tex").write_text(lenses_tex, encoding="utf-8")
    (output / "verif_a2_tab_results.tex").write_text(results_tex, encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"A2: generated {len(p.DISTORTION_CASES)} reprojection maps and two tables in {output}")


if __name__ == "__main__":
    main()

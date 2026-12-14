#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the A2 Brown–Conrady maps and results table from the native verification driver."""

from pathlib import Path
from tempfile import TemporaryDirectory

from common import Case, preflight
from inversion import a2
import paper_captions as cap
import paper_figs_a_params as style
from paper_figs_a_plot import plot_panel, subfigure
from paper_figs_common import finalize_bundle, parse_args, scientific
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
        rf"\caption{{{cap.A2_FIG_REPROJECTION}}}", r"\label{fig:verif_a2_reprojection}",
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
            symbol=r"\epsilon_{\mathrm{dr}}",
        )


def results_table(case):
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
    return r"""\begin{table}[htbp]
\centering
\caption{""" + cap.A2_TAB_RESULTS + r"""}
\label{tab:verif_a2_results}
""" + style.TABLE_STYLE + r"""
\begin{tabular}{lrrrr}
\hline
Case & RMSE [px] & Max Err. [px] & Mean iters. & Max iters. \\
\hline
""" + "\n".join(results) + r"""
\hline
\end{tabular}
\end{table}
"""


def main():
    args = parse_args(__doc__)
    preflight(("A2",))
    with TemporaryDirectory(prefix="riley-paper-a2-") as work:
        case = Case("A2", False, Path(work))
        maps = {}
        a2(case, maps, sizes=(p.SIZE,))
        results_tex = results_table(case)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    plot_maps(output, maps)
    (output / "verif_a2_fig_reprojection.tex").write_text(figures(), encoding="utf-8")
    (output / "verif_a2_tab_results.tex").write_text(results_tex, encoding="utf-8")
    finalize_bundle(args)
    print(f"A2: generated {len(p.DISTORTION_CASES)} reprojection maps and the results table in {output}")


if __name__ == "__main__":
    main()

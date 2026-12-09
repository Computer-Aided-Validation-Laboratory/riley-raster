#!/usr/bin/env python3
"""Generate the A2 Brown–Conrady maps and tables from the native verification driver."""

from pathlib import Path
from tempfile import TemporaryDirectory

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.colors import Normalize

from common import Case, preflight
from inversion import a2
from paper_figs_common import ASSEMBLY, parse_args, scientific
import verif_params as p


LENSES = {
    p.A2_CONTROL_LENS: "Zero-coefficient control",
    "mild_barrel": "Mild barrel",
    "mild_pincushion": "Mild pincushion",
    "strong_barrel": "Strong barrel",
    "mixed_asymmetric": "Mixed asymmetric",
    "brown_conrady_ext": "Extended Brown--Conrady",
}

FIGURE = r"""\begin{figure}[p]
\centering
\includegraphics[height=0.85\textheight,keepaspectratio]{fig_a2_reprojection.pdf}
\caption{Case A2 lens-inversion reprojection error on a $1024\times1024$ sensor. Each panel shows a $101\times101$ probe grid on the same linear error scale. Raster coordinates run right and down. The zero-coefficient Brown--Conrady control has zero error.}
\label{fig:verif_a2_reprojection}
\end{figure}
"""


def plot_maps(output, maps):
    width, height = p.SIZE
    dx = (width - 1) / (p.A2_GRID - 1)
    dy = (height - 1) / (p.A2_GRID - 1)
    extent = (.5 - dx / 2, width - .5 + dx / 2, height - .5 + dy / 2, .5 - dy / 2)
    maximum = max(maps[lens].max() for lens in LENSES)
    scale = Normalize(0, maximum * 1e6)
    fig, axes = plt.subplots(6, 1, figsize=(3.1, 8.0), sharex=True, sharey=True)
    fig.subplots_adjust(left=.23, right=.73, bottom=.07, top=.97, hspace=.32)
    for index, (axis, lens) in enumerate(zip(axes, LENSES, strict=True)):
        image = axis.imshow(
            maps[lens] * 1e6, cmap="viridis", norm=scale, interpolation="nearest",
            extent=extent, origin="upper",
        )
        axis.set_title(f"({chr(97 + index)}) {LENSES[lens].replace('--', '–')}", fontsize=9)
        axis.set(xlim=(0, width), ylim=(height, 0), xticks=(0, width // 2, width), yticks=(0, height // 2, height))
        axis.tick_params(labelsize=7)
    axes[-1].set_xlabel("Raster x [px]", fontsize=9)
    fig.supylabel("Raster y [px]", x=.07, fontsize=9)
    cax = fig.add_axes([.78, .20, .035, .60])
    colorbar = fig.colorbar(image, cax=cax)
    colorbar.ax.tick_params(labelsize=8)
    colorbar.set_label(r"Reprojection error [$10^{-6}$ px]", fontsize=9)
    fig.savefig(output / "fig_a2_reprojection.pdf")
    plt.close(fig)


def tables(case):
    parameters = []
    for lens, name in LENSES.items():
        model = p.LENSES[lens]
        coefficients = model.get("brown", model.get("extended", {}))
        values = [f"{coefficients.get(key, 0):g}" for key in ("k1", "k2", "k4", "k5", "p1", "p2")]
        parameters.append(" & ".join([name, *values]) + r" \\")

    results = []
    for config, row in zip(case.configs, case.rows, strict=True):
        lens = config["lens"]
        if lens not in LENSES:
            continue
        if row["status"] != "PASS" or row["iterations_max"] is None:
            raise RuntimeError(f"A2 did not pass with iteration counts: {lens}, {config['camera']['size']}")
        rms = scientific(row["reprojection_px_rms"])
        max_error = scientific(row["reprojection_px_max"])
        results.append(
            rf"{LENSES[lens]} & {rms} & {max_error} & "
            rf"{row['iterations_mean']:.3f} & {row['iterations_max']:.0f} \\"
        )
    return r"""\begin{table}[htbp]
\centering
\caption{Dimensionless lens coefficients for the six Case A2 configurations shown here. The first case evaluates the Brown--Conrady model with zero coefficients. Coefficients omitted from the table are zero.}
\label{tab:verif_a2_lenses}
\begin{tabular}{lrrrrrr}
\hline
Case & $k_1$ & $k_2$ & $k_4$ & $k_5$ & $p_1$ & $p_2$ \\
\hline
""" + "\n".join(parameters) + r"""
\hline
\end{tabular}
\end{table}

\begin{table}[htbp]
\centering
\small
\caption{Case A2 lens-inversion reprojection errors and Newton updates on a $101\times101$ grid for the $1024\times1024$ sensor. A zero count indicates that the initial estimate already satisfies the residual tolerance.}
\label{tab:verif_a2_results}
\begin{tabular}{lrrrr}
\hline
Case & RMS [px] & Max [px] & Mean iters. & Max iters. \\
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
        table = tables(case)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    plot_maps(output, maps)
    (output / "figs_a2.tex").write_text(FIGURE, encoding="utf-8")
    (output / "tabs_a2.tex").write_text(table, encoding="utf-8")
    (output / "figures.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"A2: generated six reprojection maps and two tables in {output}")


if __name__ == "__main__":
    main()

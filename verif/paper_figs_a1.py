#!/usr/bin/env python3
"""Generate A1 paper maps and statistics for the standard camera."""

from pathlib import Path
from tempfile import TemporaryDirectory

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

from common import Case, preflight
from inversion import legacy_a1
from paper_figs_common import ASSEMBLY, parse_args, scientific
import verif_params as p


def panel_cases():
    for element in ("quad4", "tri6", "quad8", "quad9"):
        yield element, "shear", 10, "regular"
        yield element, "shear", 0, "shear"
        if element != "quad4":
            inward, outward = (8, 1) if element == "tri6" else (9, 2)
            yield element, "bulge", inward, "bulge_in"
            yield element, "bulge", outward, "bulge_out"
            yield element, "bulge", 6, "bulge_regular"


def plot_panel(image, path, element):
    exponent = int(np.floor(np.log10(np.nanmax(image)))) if np.nanmax(image) > 0 else 0
    lower = 0 if element.startswith("tri") else -1
    ticks = (lower, (lower + 1) / 2, 1)
    half_step = (1 - lower) / (2 * (image.shape[0] - 1))
    fig, axis = plt.subplots(figsize=(3.65, 3.65))
    plot = axis.imshow(
        image / (10.0**exponent),
        extent=(lower - half_step, 1 + half_step, lower - half_step, 1 + half_step),
        origin="lower",
        cmap="viridis", interpolation="nearest", vmin=0,
    )
    axis.set(xlabel=r"$\xi$", ylabel=r"$\eta$", xticks=ticks, yticks=ticks,
             xlim=(lower, 1), ylim=(lower, 1))
    axis.set_title(rf"$\epsilon_{{rp}}$ [$10^{{{exponent}}}$ px]")
    fig.colorbar(plot, ax=axis, fraction=.046, pad=.04)
    fig.savefig(path, dpi=300, bbox_inches="tight")
    plt.close(fig)


def results_table(case):
    rows = {
        (config["element"], config["legacy_family"], config["frame"]): row
        for config, row in zip(case.configs, case.rows, strict=True)
        if "legacy_family" in config and row["status"] == "PASS"
    }
    lines = []
    for element in ("quad4", "tri6", "quad8", "quad9"):
        frames = [("shear", 10, "regular"), ("shear", 0, "shear")]
        if element != "quad4":
            inward, outward = (8, 1) if element == "tri6" else (9, 2)
            frames.extend([("bulge", inward, "bulge inward"), ("bulge", outward, "bulge outward")])
        for family, frame, label in frames:
            row = rows[element, family, frame]
            rms = scientific(row["reprojection_px_rms"])
            maximum = scientific(row["reprojection_px_max"])
            lines.append(
                rf"\texttt{{{element}}} & {label} & {rms} & {maximum} & "
                rf"{row['iterations_mean']:.3f} & {row['iterations_max']:.0f} \\"
            )
    return r"""\begin{table}[htbp]
\centering
\caption{Newton inverse solver reprojection accuracy for the original stable geometries evaluated on the current A1 parent grid using the standard $1024\times1024$ sensor.}
\label{tab:verification_case_a_reprojection}
\begin{tabular}{llrrrr}
\hline
Element & Case & RMS [px] & Max [px] & Mean iters. & Max iters. \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""


def main():
    args = parse_args(__doc__)
    preflight(("A1",))
    paper = args.paper_dir.expanduser()
    layout = (paper / "figs_verif_1.tex").read_text(encoding="utf-8")
    layout = layout.replace(
        "in verification case 1.",
        r"for the original A1 geometries using the standard $1024\times1024$ sensor.",
    )
    output = args.output.expanduser()
    maps = {(element, family, frame): None for element, family, frame, _ in panel_cases()}
    with TemporaryDirectory(prefix="riley-paper-a1-") as work:
        case = Case("A1", False, Path(work))
        case.verbose = False
        legacy_a1(case, p.A1_GRID, size=p.SIZE, error_maps=maps)
        table = results_table(case)
    output.mkdir(parents=True, exist_ok=True)
    for element, family, frame, panel in panel_cases():
        image = maps[element, family, frame]
        if image is None or not np.isfinite(image).any():
            raise RuntimeError(f"No A1 map samples for {element} {family} frame {frame}")
        plot_panel(image, output / f"fig_verifa_{element}_{panel}.png", element)
    (output / "figs_a1.tex").write_text(layout, encoding="utf-8")
    (output / "tabs_a1.tex").write_text(table, encoding="utf-8")
    (output / "figures.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"A1: generated {len(maps)} reprojection maps and the results table in {output}")


if __name__ == "__main__":
    main()

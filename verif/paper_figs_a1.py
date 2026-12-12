#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate A1 paper maps and statistics for the standard camera."""

from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np

from common import Case, preflight
from inversion import legacy_a1
import paper_captions as cap
import paper_figs_a_params as style
from paper_figs_a_plot import plot_panel, subfigure
from paper_figs_common import finalize_bundle, parse_args, scientific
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


def plot_parent_panel(image, path, element):
    lower = 0 if element.startswith("tri") else -1
    ticks = (0, 1) if lower == 0 else (-1, 0, 1)
    half_step = (1 - lower) / (2 * (image.shape[0] - 1))
    plot_panel(
        image, path, extent=(lower - half_step, 1 + half_step) * 2,
        origin="lower", xlim=(lower, 1), ylim=(lower, 1),
        xticks=ticks, yticks=ticks, xlabel=r"$\xi$", ylabel=r"$\eta$",
    )


def figures():
    layouts = (
        ("shear", ("quad4", "tri6", "quad8", "quad9"),
         (("Regular", "regular"), ("Shear", "shear")), cap.A1_FIG_SHEAR),
        ("bulge", ("tri6", "quad8", "quad9"),
         (("Outward", "bulge_out"), ("Regular", "bulge_regular"), ("Inward", "bulge_in")),
         cap.A1_FIG_BULGE),
    )
    fragments = []
    for family, elements, panels, caption in layouts:
        rows = [" & ".join(["Element", *(name for name, _ in panels)])]
        for element in elements:
            images = [subfigure(f"verif_a1_fig_{element}_{key}.png") for _, key in panels]
            rows.append(" & ".join([rf"\texttt{{{element}}}", *images]))
        fragments.append("\n".join([
            r"\begin{figure}[htbp]", r"\centering",
            rf"\begin{{tabular}}{{{'c' * (len(panels) + 1)}}}",
            *(row + r" \\" for row in rows), r"\end{tabular}",
            rf"\caption{{{caption}}}", rf"\label{{fig:verification_case_a_{family}}}",
            r"\end{figure}",
        ]))
    return "\n\n".join(fragments) + "\n"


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
\caption{""" + cap.A1_TAB_RESULTS + r"""}
\label{tab:verification_case_a_reprojection}
""" + style.TABLE_STYLE + r"""
\begin{tabular}{llrrrr}
\hline
Element & Case & RMSE [px] & Max Err. [px] & Mean iters. & Max iters. \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""


def main():
    args = parse_args(__doc__)
    preflight(("A1",))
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
        plot_parent_panel(image, output / f"verif_a1_fig_{element}_{panel}.png", element)
    (output / "verif_a1_fig_reprojection.tex").write_text(figures(), encoding="utf-8")
    (output / "verif_a1_tab_results.tex").write_text(table, encoding="utf-8")
    finalize_bundle(args)
    print(f"A1: generated {len(maps)} reprojection maps and the results table in {output}")


if __name__ == "__main__":
    main()

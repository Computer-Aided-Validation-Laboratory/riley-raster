#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the undistorted C1 material-point recovery table."""

from collections import defaultdict
import csv
import json
from math import fsum, sqrt

import paper_captions as cap
from paper_figs_common import ROOT, finalize_bundle, parse_args, scientific
import verif_params as params


GEOMETRIES = {
    "T3-A": ("Planar shear and stretch", r"x=(1+\delta/2)\xi+\delta\eta/2"),
    "T3-B": ("Linear depth gradient", r"d=1+\delta\xi/2+\delta\eta/4"),
    "Q4-A": ("Planar taper", r"y=\eta(1+\delta\xi/2)"),
    "Q4-B": ("Bilinear depth warp", r"d=1+\delta\xi\eta/4"),
    "T6-A": ("Quadratic transverse stretch", r"x=\xi+\delta\xi^2/2"),
    "T6-B": ("In-plane triangular warp", r"x=\xi+\delta\xi(1-\xi-\eta)"),
    "T6-C": ("Parabolic depth warp", r"d=1+\delta\xi^2"),
    "Q8-A": ("Quadratic transverse taper", r"y=\eta(1+\delta\xi^2/4)"),
    "Q8-B": ("Asymmetric transverse warp", r"x=\xi+\delta(1-\xi^2)(1+\eta/2)/6"),
    "Q8-C": ("Depth warp with taper", r"y=\eta(1+\delta\xi^2/4),\quad d=1+\delta\xi^2/8"),
    "Q9-A": ("Biquadratic transverse warp", r"y=\eta+\delta\xi^2\eta^2/4"),
    "Q9-B": ("Interior node shift", r"x=\xi+\delta(1-\xi^2)(1-\eta^2)/4"),
    "Q9-C": ("Depth and transverse warp", r"y=\eta+\delta\xi^2\eta^2/4,\quad d=1+\delta\xi^2/4"),
}


def deformation_cell(configs):
    base_width, _, base_angle, base_ratio, base_centre = params.C1_BASE_SETTINGS
    levels = set()
    for row in configs:
        if row["study"] != "deterministic":
            continue
        width, level, angle, ratio, centre = json.loads(row["settings"])
        if (width, angle, ratio, tuple(centre)) == (base_width, base_angle, base_ratio, base_centre):
            # Older CSVs only recorded the effective value in the settings tuple.
            levels.add(float(row.get("effective_deformation") or level))
    if not levels:
        raise ValueError("Missing deterministic C1 deformation sweep at the baseline settings")
    if levels == {-value for value in levels}:
        entries = ["0"] if 0 in levels else []
        entries.extend(rf"\pm{value:#.2g}" for value in sorted(levels) if value > 0)
    else:
        entries = [f"{value:#.2g}" if value else "0" for value in sorted(levels)]
    return rf"\({', '.join(entries)}\)"


def input_table(families):
    lines = []
    for (element, family), configs in families.items():
        geometry, formula = GEOMETRIES[family]
        deformation = deformation_cell(configs)
        lines.append(rf"\texttt{{{element}}} & {geometry} & \({formula}\) & {deformation} \\")
    return r"""\begin{table}[htbp]
\centering
\small
\caption{""" + cap.C1_TAB_GEOMETRIES + r"""}
\label{tab:verification_case_c1_geometries}
\begin{tabulary}{\linewidth}{@{}lLLL@{}}
\hline
Element & Geometry & Changed components & Tested \(\delta\) \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabulary}
\end{table}
"""


def sweep_table():
    width, _, angle, ratio, centre = params.C1_BASE_SETTINGS
    settings = (
        ("Nominal width [px]", width, params.C_WIDTHS),
        ("In-plane rotation [deg]", angle, params.C_ROTATIONS),
        ("Aspect ratio", ratio, params.C_RATIOS),
        ("Ideal anchor [px]", centre, params.C_POSITIONS),
    )
    lines = [
        rf"{name} & {baseline} & {', '.join(map(str, values))} \\"
        for name, baseline, values in settings
    ]
    return r"""\begin{table}[htbp]
\centering
\small
\caption{""" + cap.C1_TAB_SWEEP + r"""}
\label{tab:verification_case_c1_sweep}
\begin{tabular}{@{}lll@{}}
\hline
Parameter & Baseline & Sweep values \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""


def statistics_row(label, rows):
    scored = [row for row in rows if int(row["material_px_count"] or 0)]
    count = sum(int(row["material_px_count"]) for row in scored)
    rms, maximum = "--", "--"
    if count:
        squared_sum = fsum(
            int(row["material_px_count"]) * float(row["material_px_rms"])**2
            for row in scored
        )
        rms = scientific(sqrt(squared_sum / count))
        maximum = scientific(max(float(row["material_px_max"]) for row in scored))
    return rf"{label} & {rms} & {maximum} \\"


def results_table(results_dir):
    with (results_dir / "configurations.csv").open(newline="", encoding="utf-8") as stream:
        configs = {row["config_id"]: row for row in csv.DictReader(stream)}
    with (results_dir / "results.csv").open(newline="", encoding="utf-8") as stream:
        rows = list(csv.DictReader(stream))
    if not rows or len(rows) != len(configs) or {row["config_id"] for row in rows} != configs.keys():
        raise ValueError("Expected one C1 result per configuration")

    families = defaultdict(list)
    family_configs = defaultdict(list)
    for row in rows:
        config = configs[row["config_id"]]
        if config["lens"] != "none":
            raise ValueError("C1 expects undistorted configurations")
        key = (config["element"], config["family"])
        families[key].append(row)
        family_configs[key].append(config)

    lines = [
        statistics_row(rf"\texttt{{{element}}} & {GEOMETRIES[family][0]}", family_rows)
        for (element, family), family_rows in families.items()
    ]
    passed = sum(row["status"] == "PASS" for row in rows)
    nonfinite = sum(int(row["material_px_nonfinite"] or 0) for row in rows)
    caption = cap.C1_TAB_RESULTS.format(passed=passed, total=len(rows), nonfinite=nonfinite)
    summary = r"""\begin{table}[htbp]
\centering
\small
\caption{""" + caption + r"""}
\label{tab:verification_case_c1_material}
\begin{tabular}{@{}llrr@{}}
\hline
Element & Geometry & RMSE [px] & Max Err. [px] \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""
    return input_table(family_configs), summary


def main():
    args = parse_args(__doc__, results_dir=ROOT / params.OUTPUT_DIR / "verif_c1_material_recovery")
    inputs, table = results_table(args.results.expanduser())
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_c1_tab_inputs.tex").write_text(inputs + "\n" + sweep_table(), encoding="utf-8")
    (output / "verif_c1_tab_results.tex").write_text(table, encoding="utf-8")
    finalize_bundle(args)
    print(f"C1: wrote {output / 'verif_c1_tab_results.tex'}")


if __name__ == "__main__":
    main()

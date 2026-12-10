#!/usr/bin/env python3
"""Generate the undistorted C1 material-point recovery table."""

from collections import defaultdict
import csv
from math import fsum, sqrt

from paper_figs_common import ASSEMBLY, ROOT, parse_args, scientific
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


def input_table(families):
    lines = []
    for element, family in families:
        geometry, formula = GEOMETRIES[family]
        lines.append(rf"\texttt{{{element}}} & {geometry} & \({formula}\) \\")
    return r"""\begin{table}[htbp]
\centering
\small
\caption{Manufactured element geometries for C1 in Riley's parent coordinates
\((\xi,\eta)\). The undeformed map is \((x,y,d)=(\xi,\eta,1)\), where \(d=-z\)
is depth along the camera's viewing direction. The table lists the
components changed by deformation \(\delta\). See
Table~\ref{tab:verification_case_c1_sweep} for the sampling ranges.}
\label{tab:verification_case_c1_geometries}
\begin{tabular}{@{}lll@{}}
\hline
Element & Geometry & Changed components \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""


def sweep_table():
    settings = (
        ("Nominal width [px]", 500, params.C_WIDTHS),
        (r"Deformation \(\delta\)", params.C_BASE_LEVEL, params.C_LEVELS),
        (r"\(\delta\) for \texttt{tri6} in-plane warp", params.C_BASE_LEVEL,
         params.C_TRI6_IN_PLANE_LEVELS),
        ("In-plane rotation [deg]", 30, params.C_ROTATIONS),
        ("Aspect ratio", 1, params.C_RATIOS),
        ("Ideal anchor [px]", params.CENTRE, params.C_POSITIONS),
    )
    lines = [
        rf"{name} & {baseline} & {', '.join(map(str, values))} \\"
        for name, baseline, values in settings
    ]
    return r"""\begin{table}[htbp]
\centering
\small
\caption{C1 input sweep for each geometry. The deterministic sweep varies one
parameter at a time about the baseline. Each family also samples """ + str(params.C_LHS) + r"""
Latin hypercube settings. The deformation interval runs between the
endpoints of the applicable row. Width is sampled logarithmically, and
the anchor coordinates vary independently between the centre and corner.
The narrower in-plane \texttt{tri6} interval keeps midside-node
displacements below the 20\% edge-length limit.}
\label{tab:verification_case_c1_sweep}
\begin{tabular}{@{}lll@{}}
\hline
Parameter & Baseline & Deterministic settings \\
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
    for row in rows:
        config = configs[row["config_id"]]
        if config["lens"] != "none":
            raise ValueError("C1 expects undistorted configurations")
        families[config["element"], config["family"]].append(row)

    lines = [
        statistics_row(rf"\texttt{{{element}}} & {GEOMETRIES[family][0]}", family_rows)
        for (element, family), family_rows in families.items()
    ]
    passed = sum(row["status"] == "PASS" for row in rows)
    nonfinite = sum(int(row["material_px_nonfinite"] or 0) for row in rows)
    summary = r"""\begin{table}[htbp]
\centering
\small
\caption{Undistorted material-point recovery accuracy (C1). The material-coordinate difference is expressed in pixel-equivalent units using the nominal element scale and aspect ratio. RMS and maximum errors pool finite samples covered by both Riley and the reference, excluding boundary ties. """ + (
        f"{passed:,} of {len(rows):,} configurations passed and {nonfinite:,} material errors were nonfinite."
    ) + r"""}
\label{tab:verification_case_c1_material}
\begin{tabular}{@{}llrr@{}}
\hline
Element & Geometry & RMS Err. [px] & Max Err. [px] \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""
    return input_table(families), summary


def main():
    args = parse_args(__doc__, results_dir=ROOT / params.OUTPUT_DIR / "verif_c1_material_recovery")
    inputs, table = results_table(args.results.expanduser())
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_c1_tab_inputs.tex").write_text(inputs + "\n" + sweep_table(), encoding="utf-8")
    (output / "verif_c1_tab_results.tex").write_text(table, encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"C1: wrote {output / 'verif_c1_tab_results.tex'}")


if __name__ == "__main__":
    main()

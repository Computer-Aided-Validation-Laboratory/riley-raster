#!/usr/bin/env python3
"""Generate the distorted C2 material-point recovery table."""

from collections import Counter, defaultdict
import csv

from paper_figs_c1 import GEOMETRIES, statistics_row
from paper_figs_common import ASSEMBLY, ROOT, parse_args
from verif_params import DISTORTION_CASES, OUTPUT_DIR


def results_table(results_dir):
    families = defaultdict(list)
    included_ids = set()
    lenses = set()
    with (results_dir / "configurations.csv").open(newline="", encoding="utf-8") as stream:
        for row in csv.DictReader(stream):
            lenses.add(row["lens"])
            included_ids.add(row["config_id"])
            families[row["element"], row["family"]].append(row)
    if lenses != DISTORTION_CASES.keys():
        raise ValueError("C2 results must use the six shared distortion cases")
    with (results_dir / "results.csv").open(newline="", encoding="utf-8") as stream:
        counts = Counter(
            row["status"] for row in csv.DictReader(stream) if row["config_id"] in included_ids
        )
    if not families or not counts:
        raise ValueError("Expected C2 configurations and probe results")

    lines = [
        statistics_row(rf"\texttt{{{element}}} & {GEOMETRIES[family][0]}", rows)
        for (element, family), rows in families.items()
    ]
    on_sensor = counts.total() - counts["SKIP_NOT_APPLICABLE"]
    return r"""\begin{table}[htbp]
\centering
\small
\caption{Distorted material-point recovery accuracy (C2). RMS and maximum
material-coordinate errors pool finite on-sensor probe errors across the
Brown--Conrady presets and placements for each geometry. Errors are reported
in pixel-equivalent units using the nominal element scale and aspect ratio. """ + (
        f"{counts['PASS']:,} of {on_sensor:,} on-sensor probes passed, "
        f"and {counts['SKIP_NOT_APPLICABLE']:,} off-sensor probes were skipped."
    ) + r"""}
\label{tab:verification_case_c2_material}
\begin{tabular}{@{}llrr@{}}
\hline
Element & Geometry & RMS Err. [px] & Max Err. [px] \\
\hline
""" + "\n".join(lines) + r"""
\hline
\end{tabular}
\end{table}
"""


def main():
    args = parse_args(__doc__, results_dir=ROOT / OUTPUT_DIR / "verif_c2_distorted_material_recovery")
    table = results_table(args.results.expanduser())
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "verif_c2_tab_results.tex").write_text(table, encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"C2: wrote {output / 'verif_c2_tab_results.tex'}")


if __name__ == "__main__":
    main()

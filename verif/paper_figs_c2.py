#!/usr/bin/env python3
"""Generate the distorted C2 material-point recovery table."""

from collections import Counter, defaultdict
import csv

from paper_figs_c1 import GEOMETRIES, statistics_row
from paper_figs_common import ASSEMBLY, ROOT, parse_args
from verif_params import OUTPUT_DIR


def results_table(results_dir):
    families = defaultdict(list)
    with (results_dir / "configurations.csv").open(newline="", encoding="utf-8") as stream:
        for row in csv.DictReader(stream):
            if row["lens"] == "none":
                raise ValueError("C2 expects distorted configurations")
            families[row["element"], row["family"]].append(row)
    with (results_dir / "results.csv").open(newline="", encoding="utf-8") as stream:
        counts = Counter(row["status"] for row in csv.DictReader(stream))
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
tested lens models and placements for each geometry. Errors are reported
in pixel-equivalent units using the nominal element scale and aspect ratio. """ + (
        f"{counts['PASS']:,} of {on_sensor:,} on-sensor probes passed, "
        f"and {counts['SKIP_NOT_APPLICABLE']:,} off-sensor probes were skipped."
    ) + r"""}
\label{tab:verification_case_c2_material}
\begin{tabular}{@{}llrr@{}}
\hline
Element & Geometry & RMS [px] & Max [px] \\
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
    (output / "tabs_c2.tex").write_text(table, encoding="utf-8")
    (output / "figures.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"C2: wrote {output / 'tabs_c2.tex'}")


if __name__ == "__main__":
    main()

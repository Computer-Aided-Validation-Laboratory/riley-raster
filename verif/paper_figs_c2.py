#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the distorted C2 material-point recovery table."""

from collections import Counter, defaultdict
import csv

import paper_captions as cap
from paper_figs_c1 import GEOMETRIES, statistics_row
from paper_figs_common import ROOT, finalize_bundle, parse_args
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
    caption = cap.C2_TAB_RESULTS.format(
        passed=counts["PASS"], on_sensor=on_sensor, off_sensor=counts["SKIP_NOT_APPLICABLE"],
    )
    return r"""\begin{table}[htbp]
\centering
\small
\caption{""" + caption + r"""}
\label{tab:verification_case_c2_material}
\begin{tabular}{@{}llrr@{}}
\hline
Element & Geometry & RMSE [px] & Max Err. [px] \\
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
    finalize_bundle(args)
    print(f"C2: wrote {output / 'verif_c2_tab_results.tex'}")


if __name__ == "__main__":
    main()

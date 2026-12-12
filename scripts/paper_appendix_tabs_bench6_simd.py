#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate a compact appendix LaTeX table from the latest Benchmark 6 SIMD CPU target run."""
from __future__ import annotations

import argparse
import pathlib

from benchmark_catalog import PAPER_SIMD_CPU_TARGETS
from paper_bench3_ablation import ELEMENT_CASES, REPRESENTATIVE_CASE_SUFFIX
from paper_bench_common import fmt_triplet_any, load_case_map_from_dir
from paper_const import PAPER_DIR
from paper_run_common import ROOT


OUT_TEX_NAME = "app_tab_bench6_simd.tex"
DEFAULT_RUN_GLOB = "benchmark6_simd_paper_*"
SELECTED_VARIANTS = ("scalar", "w8")
BENCH6_ELEMENT_CASES = [("tri3", "tri3"), *ELEMENT_CASES]

TAB_BENCH6_CAPTION = (
    "Single-thread end-to-end timings and throughputs by x86-64 CPU target "
    "(\\texttt{-mcpu}) comparing scalar and 8-wide \\texttt{f64} SIMD kernels "
    "with adaptive hulls enabled (\\texttt{sphere2000}, Catmull--Rom LUT-lerp "
    "shader, 25 repetitions). Values are reported as median $\\pm$ median "
    "absolute deviation (MAD)."
)

METRICS = ("E2E Time", "E2E TP")


def is_matrix_run(run_dir: pathlib.Path) -> bool:
    return all(
        (run_dir / variant / tag / "bench_stats_median.csv").is_file()
        for variant in SELECTED_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    )


def find_latest_run(paper_out_root: pathlib.Path) -> pathlib.Path:
    candidates = sorted(
        path for path in paper_out_root.glob(DEFAULT_RUN_GLOB)
        if path.is_dir() and is_matrix_run(path)
    )
    if not candidates:
        raise FileNotFoundError(
            f"No completed Benchmark 6 runs matching {DEFAULT_RUN_GLOB} found in {paper_out_root}"
        )
    return candidates[-1]


def build_table_tex(run_dir: pathlib.Path) -> str:
    stats = {
        (variant, tag): (
            load_case_map_from_dir(run_dir / variant / tag, "bench_stats_median.csv"),
            load_case_map_from_dir(run_dir / variant / tag, "bench_stats_mad.csv"),
        )
        for variant in SELECTED_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    }

    rows: list[str] = []
    for element_idx, (element, case_prefix) in enumerate(BENCH6_ELEMENT_CASES):
        if element_idx > 0:
            rows.append(r"\hline")
        case = f"{case_prefix}_{REPRESENTATIVE_CASE_SUFFIX}"
        for tag in PAPER_SIMD_CPU_TARGETS:
            cells = [rf"\texttt{{{element}}}", rf"\texttt{{{tag}}}"]
            for variant in SELECTED_VARIANTS:
                median_map, mad_map = stats[(variant, tag)]
                median, mad = median_map[case], mad_map[case]
                cells.extend(fmt_triplet_any(median, mad, metric) for metric in METRICS)
            rows.append(" & ".join(cells) + r" \\")

    return "\n".join([
        r"\begin{table}[htbp]",
        r"\centering",
        r"\small",
        r"\setlength{\tabcolsep}{4pt}",
        rf"\caption{{{TAB_BENCH6_CAPTION}}}",
        r"\label{tab:app_bench6_simd}",
        r"\begin{tabular}{@{}llrrrr@{}}",
        r"\hline",
        r" & & \multicolumn{2}{c}{Scalar} & \multicolumn{2}{c}{SIMD} \\",
        r"\makecell{Element} & \makecell{CPU target} & \makecell{End-to-end\\{}[ms]} & "
        r"\makecell{Throughput\\{}[MPx/s]} & \makecell{End-to-end\\{}[ms]} & "
        r"\makecell{Throughput\\{}[MPx/s]} \\",
        r"\hline",
        *rows,
        r"\hline",
        r"\end{tabular}",
        r"\end{table}",
        "",
    ])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--run-dir",
        type=pathlib.Path,
        help="Explicit Benchmark 6 run directory (default: latest under out/paper/)",
    )
    parser.add_argument(
        "--paper-dir",
        type=pathlib.Path,
        default=PAPER_DIR,
        help="Paper directory for exporting app_tab_bench6_simd.tex (default: %(default)s)",
    )
    args = parser.parse_args()

    run_dir = args.run_dir.expanduser().resolve() if args.run_dir else find_latest_run(ROOT / "out" / "paper")
    paper_dir = args.paper_dir.expanduser().resolve()
    paper_dir.mkdir(parents=True, exist_ok=True)

    out_path = paper_dir / OUT_TEX_NAME
    out_path.write_text(build_table_tex(run_dir), encoding="utf-8")
    print(f"Read latest Bench 6 run: {run_dir}")
    print(f"Wrote appendix table:    {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

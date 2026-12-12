#!/usr/bin/env python3
"""Generate appendix LaTeX tables from the latest Benchmark 5 SIMD CPU target run."""
from __future__ import annotations

import argparse
import pathlib

from benchmark_catalog import PAPER_SIMD_CPU_TARGETS, PAPER_SIMD_VARIANTS
from paper_bench3_ablation import ELEMENT_CASES, REPRESENTATIVE_CASE_SUFFIX
from paper_bench_common import fmt_triplet_any, load_case_map_from_dir, row_float
from paper_const import PAPER_DIR
from paper_run_common import ROOT


OUT_TEX_NAME = "app_tab_bench5_simd.tex"
DEFAULT_RUN_GLOB = "benchmark5_simd_paper_*"

VARIANT_LABELS = {
    "scalar": "scalar",
    "w2": "SIMD (2)",
    "w4": "SIMD (4)",
    "w8": "SIMD (8)",
}

TAB_TIMINGS_CAPTION = (
    "Single-thread timings by kernel variant (scalar control and \\texttt{f64} SIMD "
    "vector widths 2, 4, and 8) and x86-64 CPU target (\\texttt{-mcpu}) with adaptive "
    "hulls enabled (\\texttt{sphere2000}, Catmull--Rom LUT-lerp shader, 25 repetitions). "
    "Timings and throughputs are reported as median $\\pm$ median absolute deviation (MAD)."
)

TAB_SPEEDUP_CAPTION = (
    "Raster and end-to-end speedups by kernel variant and x86-64 CPU target relative to "
    "the \\texttt{scalar} \\texttt{baseline} (SSE2) control for each element type."
)

METRICS = (
    ("E2E Time", r"\makecell{End-to-end\\{}[ms]}"),
    ("Geom Time", r"\makecell{Geometry\\{}[ms]}"),
    ("Raster Time", r"\makecell{Raster\\{}[ms]}"),
    ("Raster TP", r"\makecell{Raster\\{}[MPx/s]}"),
)


def is_matrix_run(run_dir: pathlib.Path) -> bool:
    return all(
        (run_dir / variant / tag / "bench_stats_median.csv").is_file()
        for variant in PAPER_SIMD_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    )


def find_latest_run(paper_out_root: pathlib.Path) -> pathlib.Path:
    candidates = sorted(
        path for path in paper_out_root.glob(DEFAULT_RUN_GLOB)
        if path.is_dir() and is_matrix_run(path)
    )
    if not candidates:
        raise FileNotFoundError(
            f"No completed Benchmark 5 matrix runs matching {DEFAULT_RUN_GLOB} found in {paper_out_root}"
        )
    return candidates[-1]


def build_tables_tex(run_dir: pathlib.Path) -> str:
    stats = {
        (variant, tag): (
            load_case_map_from_dir(run_dir / variant / tag, "bench_stats_median.csv"),
            load_case_map_from_dir(run_dir / variant / tag, "bench_stats_mad.csv"),
        )
        for variant in PAPER_SIMD_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    }

    timing_rows: list[str] = []
    speedup_rows: list[str] = []
    for element, case_prefix in ELEMENT_CASES:
        case = f"{case_prefix}_{REPRESENTATIVE_CASE_SUFFIX}"
        baseline = stats[("scalar", "baseline")][0][case]
        for (variant, tag), (median_map, mad_map) in stats.items():
            median, mad = median_map[case], mad_map[case]
            e2e_ratio = row_float(baseline, "E2E Time") / row_float(median, "E2E Time")
            raster_ratio = row_float(baseline, "Raster Time") / row_float(median, "Raster Time")
            row_label = rf"\texttt{{{element}}} & {VARIANT_LABELS[variant]} & \texttt{{{tag}}}"
            cells = [fmt_triplet_any(median, mad, metric) for metric, _ in METRICS]
            timing_rows.append(" & ".join([row_label, *cells]) + r" \\")
            speedup_rows.append(f"{row_label} & ${raster_ratio:.2f}$ & ${e2e_ratio:.2f}$" + r" \\")

    timing_header = " & ".join([
        r"\makecell{Element}",
        r"\makecell{Kernel}",
        r"\makecell{CPU target}",
        *(header for _, header in METRICS),
    ]) + r" \\"
    speedup_header = " & ".join([
        r"\makecell{Element}",
        r"\makecell{Kernel}",
        r"\makecell{CPU target}",
        r"\makecell{Raster\\speedup}",
        r"\makecell{End-to-end\\speedup}",
    ]) + r" \\"

    timings_tex = "\n".join([
        r"\begin{table}[htbp]",
        r"\centering",
        r"\small",
        r"\setlength{\tabcolsep}{4pt}",
        rf"\caption{{{TAB_TIMINGS_CAPTION}}}",
        r"\label{tab:app_bench5_simd_timings}",
        r"\begin{tabular}{@{}lllrrrr@{}}",
        r"\hline",
        timing_header,
        r"\hline",
        *timing_rows,
        r"\hline",
        r"\end{tabular}",
        r"\end{table}",
    ])

    speedups_tex = "\n".join([
        r"\begin{table}[htbp]",
        r"\centering",
        r"\small",
        r"\setlength{\tabcolsep}{4pt}",
        rf"\caption{{{TAB_SPEEDUP_CAPTION}}}",
        r"\label{tab:app_bench5_simd_speedup}",
        r"\begin{tabular}{@{}lllrr@{}}",
        r"\hline",
        speedup_header,
        r"\hline",
        *speedup_rows,
        r"\hline",
        r"\end{tabular}",
        r"\end{table}",
    ])

    return timings_tex + "\n\n" + speedups_tex + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--run-dir",
        type=pathlib.Path,
        help="Explicit Benchmark 5 run directory (default: latest under out/paper/)",
    )
    parser.add_argument(
        "--paper-dir",
        type=pathlib.Path,
        default=PAPER_DIR,
        help="Paper directory for exporting app_tab_bench5_simd.tex (default: %(default)s)",
    )
    args = parser.parse_args()

    run_dir = args.run_dir.expanduser().resolve() if args.run_dir else find_latest_run(ROOT / "out" / "paper")
    paper_dir = args.paper_dir.expanduser().resolve()
    paper_dir.mkdir(parents=True, exist_ok=True)

    out_path = paper_dir / OUT_TEX_NAME
    out_path.write_text(build_tables_tex(run_dir), encoding="utf-8")
    print(f"Read latest Bench 5 run: {run_dir}")
    print(f"Wrote appendix tables:   {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

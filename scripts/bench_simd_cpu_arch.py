#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compare x86-64 CPU targets for Riley's single-thread SIMD raster loop."""
from __future__ import annotations

import argparse
import csv
import json
import os
import pathlib
import platform
import shutil
import subprocess

from benchmark_catalog import PAPER_SIMD_BENCHMARK, PAPER_SIMD_CPU_TARGETS, PAPER_SIMD_VARIANTS
from benchmark_runner import run_command
from paper_bench_common import fmt_triplet_any, load_case_map_from_dir, row_float
from paper_bench3_ablation_assets import ELEMENT_CASES, REPRESENTATIVE_CASE_SUFFIX
from paper_run_common import ROOT, new_run, paper_bin_dir, require_paper_simd_binaries, write_version


BENCH6_ELEMENT_CASES = [("tri3", "tri3"), *ELEMENT_CASES]


METRICS = {
    "E2E Time": ("End-to-end", "ms"),
    "Geom Time": ("Geometry", "ms"),
    "Raster Time": ("Raster", "ms"),
    "Raster TP": ("Raster throughput", "MPx/s"),
}


def write_tables(run: pathlib.Path, smoke: bool) -> None:
    stats = {
        (variant, tag): (
            load_case_map_from_dir(run / variant / tag, "bench_stats_median.csv"),
            load_case_map_from_dir(run / variant / tag, "bench_stats_mad.csv"),
        )
        for variant in PAPER_SIMD_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    }
    timings, speedups = [], []
    csv_path = run / "bench6_summary.csv"
    with csv_path.open("w", newline="") as stream:
        writer = csv.writer(stream)
        columns = [f"{label} {stat} [{unit}]" for label, unit in METRICS.values()
                   for stat in ("median", "MAD")]
        writer.writerow(["Element", "Variant", "CPU target", *columns, "Raster speedup", "End-to-end speedup"])
        for element, case_prefix in BENCH6_ELEMENT_CASES:
            case = f"{case_prefix}_{REPRESENTATIVE_CASE_SUFFIX}"
            baseline = stats[("scalar", "baseline")][0][case]
            for (variant, tag), (median_map, mad_map) in stats.items():
                median, mad = median_map[case], mad_map[case]
                e2e_ratio = row_float(baseline, "E2E Time") / row_float(median, "E2E Time")
                raster_ratio = row_float(baseline, "Raster Time") / row_float(median, "Raster Time")
                writer.writerow([
                    element, variant, tag,
                    *(row_float(row, metric) for metric in METRICS for row in (median, mad)),
                    raster_ratio, e2e_ratio,
                ])
                row_label = f"\\texttt{{{element}}} & \\texttt{{{variant}}} & \\texttt{{{tag}}}"
                cells = [fmt_triplet_any(median, mad, metric) for metric in METRICS]
                timings.append(" & ".join([row_label, *cells]))
                speedups.append(f"{row_label} & ${raster_ratio:.3f}\\times$ & ${e2e_ratio:.3f}\\times$")

    smoke_note = " Reduced smoke workload." if smoke else ""
    tables = [
        (r"Single-thread timings by kernel variant (scalar and SIMD widths 2, 4, 8) and x86-64 CPU target with adaptive hulls enabled. "
         r"Values are median $\pm$ median absolute deviation." + smoke_note,
         "tab:performance_simd_cpu_timings",
         r"Element & Variant & CPU target & \shortstack{End-to-end\\{[ms]}} & \shortstack{Geometry\\{[ms]}} & "
         r"\shortstack{Raster\\{[ms]}} & \shortstack{Raster\\{[MPx/s]}}",
         timings, "lllrrrr"),
        ("Raster and end-to-end speedups relative to the scalar baseline CPU target for each element."
         + smoke_note, "tab:performance_simd_cpu_speedup",
         "Element & Variant & CPU target & Raster speedup & End-to-end speedup", speedups, "lllrr"),
    ]
    separator = " " + r"\\" + "\n"
    parts = []
    for caption, label, header, rows, alignment in tables:
        parts.append(
            "\\begin{table}[htbp]\n\\centering\n\\small\n\\setlength{\\tabcolsep}{4pt}\n"
            f"\\caption{{{caption}}}\n\\label{{{label}}}\n"
            f"\\begin{{tabular}}{{{alignment}}}\n\\toprule\n"
            + header + separator + "\\midrule\n"
            + separator.join(rows) + separator
            + "\\bottomrule\n\\end{tabular}\n\\end{table}\n"
        )
    (run / "bench6_tabs.tex").write_text("\n".join(parts))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="Use one repetition and a small sensor")
    parser.add_argument("--bin-dir", type=pathlib.Path, default=paper_bin_dir(), help="Directory containing the five tagged executables")
    parser.add_argument("--runs", type=int, help="Repetitions per case (paper default 25)")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript table export")
    parser.add_argument("--core", type=int, help="Pin to this logical CPU (Linux default: first allowed)")
    args = parser.parse_args()
    if platform.machine().lower() not in ("x86_64", "amd64"):
        parser.error("Baseline and v2–v4 targets require an x86-64 host")
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")
    allowed = os.sched_getaffinity(0) if hasattr(os, "sched_getaffinity") else set()
    core = min(allowed) if args.core is None and allowed else args.core
    if core is not None and core not in allowed:
        parser.error(f"Logical CPU {core} is unavailable for affinity")

    bin_dir = args.bin_dir.resolve()
    try:
        binaries = require_paper_simd_binaries(bin_dir)
    except FileNotFoundError as error:
        parser.error(str(error))

    metadata = bin_dir / f"{PAPER_SIMD_BENCHMARK}_build.json"
    build = json.loads(metadata.read_text()) if metadata.is_file() else {}
    version = build.get("riley_version", "unknown")

    profile = "smoke" if args.smoke else "paper"
    run = new_run(args.out_dir, "benchmark6_simd", args.smoke,
                  prefix=ROOT / "out" / f"benchmark6_simd_{profile}")
    pixels = ["--pixels-x", "64", "--pixels-y", "40"] if args.smoke else []
    if core is not None:
        os.sched_setaffinity(0, {core})
    for (variant, tag), binary in binaries.items():
        simd_mode, lanes = PAPER_SIMD_VARIANTS[variant]
        case = run / variant / tag
        command = [
            str(binary), "--out-dir", str(case), "--runs", str(runs),
            "--total-threads", "1", "--save-strategy", "memory",
            "--hull-mode", "on_no_fallback", "--sub-sample", "1",
            "--shader-subset", "paper", *pixels,
        ]
        print(f"Running {binary.name} on logical CPU {core}", flush=True)
        try:
            run_command(command, case, {
                "variant": variant, "simd": simd_mode, "simd_vector_width": lanes,
                "cpu_target": PAPER_SIMD_CPU_TARGETS[tag], "logical_cpu": core,
                "runs": runs, "precision": "f64",
                "optimize": build.get("optimize"),
            })
        except subprocess.CalledProcessError as error:
            raise SystemExit(f"{variant}/{tag} exited with status {error.returncode}. See {case / 'stderr.txt'}") from error
        write_version(case, version)

    write_tables(run, args.smoke)
    write_version(run, version)
    if args.paper_dir:
        args.paper_dir.mkdir(parents=True, exist_ok=True)
        for name in ("bench6_tabs.tex", "bench6_summary.csv", "riley-version.txt"):
            shutil.copy2(run / name, args.paper_dir)
    print(f"Benchmark 6 tables: {run / 'bench6_tabs.tex'}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

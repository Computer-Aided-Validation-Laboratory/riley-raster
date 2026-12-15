#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compare single-root and multi-root rendering of cylinder and sphere meshes."""

import argparse
import csv
import datetime as dt
import itertools
from pathlib import Path
import statistics

from bench_common import native_exe, repo_root
from benchmark_catalog import binary_name
from benchmark_runner import run_command


ROOT = repo_root()
DEFAULT_OUT_ROOT = ROOT / "out" / "bench_stats_multiroot_meshes"
DEFAULT_WIDTH = 512
DEFAULT_HEIGHT = 512
DEFAULT_SUB_SAMPLE = 4
DEFAULT_RUNS = 30
DEFAULT_WARMUP = 1
DEFAULT_THREADS = 1

MESH_CASES = (
    ("cylinder", ("tri6", "quad4", "quad8", "quad9"), ("initial", "deformed")),
    ("sphere200", ("tri6", "quad8", "quad9"), ("initial",)),
    ("sphere2000", ("tri6", "quad8", "quad9"), ("initial",)),
)
SOLVER_MODES = ("singleroot", "multiroot_fast", "multiroot_robust")
SUMMARY_FIELDS = ("geometry_ms", "prepare_ms", "raster_ms", "e2e_ms", "visible", "shaded")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-root", type=Path, default=DEFAULT_OUT_ROOT)
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--width", type=int, default=DEFAULT_WIDTH)
    parser.add_argument("--height", type=int, default=DEFAULT_HEIGHT)
    parser.add_argument("--sub-sample", type=int, default=DEFAULT_SUB_SAMPLE)
    parser.add_argument("--runs", type=int, default=DEFAULT_RUNS)
    parser.add_argument("--warmup", type=int, default=DEFAULT_WARMUP)
    parser.add_argument("--threads", type=int, default=DEFAULT_THREADS)
    parser.add_argument("--quick", action="store_true", help="Use one repetition and no warmup")
    args = parser.parse_args()
    if args.quick:
        args.runs = 1
        args.warmup = 0
    if min(args.width, args.height, args.sub_sample, args.runs, args.threads) < 1 or args.warmup < 0:
        parser.error("Benchmark dimensions, runs and threads must be positive and warmup non-negative")

    binary = args.binary.resolve() if args.binary else native_exe(ROOT / "bin" / binary_name("multiroot_meshes"))
    if not binary.is_file():
        parser.error(f"{binary} is missing. Build it with scripts/compile_benchmarks.py multiroot_meshes.")
    stamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    out_dir = args.out_root.resolve() / stamp
    out_dir.mkdir(parents=True)
    raw_rows = []
    summary = []
    for scene, elements, frames in MESH_CASES:
        for element, frame in itertools.product(elements, frames):
            baseline_ms = None
            for mode in SOLVER_MODES:
                case_dir = out_dir / f"{scene}_{element}_{frame}_{mode}"
                command = [
                    str(binary), "--out-dir", str(case_dir),
                    "--scene", scene, "--element-type", element, "--frame", frame,
                    "--mode", mode, "--width", str(args.width), "--height", str(args.height),
                    "--sub-sample", str(args.sub_sample), "--runs", str(args.runs),
                    "--warmup", str(args.warmup), "--threads", str(args.threads),
                ]
                print(case_dir.name, flush=True)
                run_command(command, case_dir)
                with (case_dir / "raw_stats_multiroot_meshes.csv").open(newline="") as file:
                    samples = list(csv.DictReader(file))
                raw_rows.extend(samples)
                medians = {
                    f"{field}_median": statistics.median(float(row[field]) for row in samples)
                    for field in SUMMARY_FIELDS
                }
                e2e_ms = medians["e2e_ms_median"]
                if mode == "singleroot":
                    baseline_ms = e2e_ms
                summary.append({
                    "scene": scene, "element_type": element, "frame": frame, "mode": mode,
                    "elements": samples[0]["elements"], "runs": len(samples),
                    **medians, "e2e_vs_single_root": e2e_ms / baseline_ms,
                })
                print(f"  {e2e_ms:.3f} ms  {e2e_ms / baseline_ms:.2f}x single-root", flush=True)

    for filename, rows in (("mesh_cases_raw.csv", raw_rows), ("mesh_cases_summary.csv", summary)):
        with (out_dir / filename).open("w", newline="") as file:
            writer = csv.DictWriter(file, fieldnames=rows[0].keys())
            writer.writeheader()
            writer.writerows(rows)
    print(f"Mesh timing comparison: {out_dir / 'mesh_cases_summary.csv'}")


if __name__ == "__main__":
    main()

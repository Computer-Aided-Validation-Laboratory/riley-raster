#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
from __future__ import annotations

import argparse
import os
import pathlib
import shutil
import subprocess
import sys

from bench_common import command_path
from benchmark_runner import run_command
from paper_bench_common import combined_case_dir_name
from paper_run_common import (
    PAPER_BENCH_DIRS, PAPER_CYLINDER_RUN_DIR, PAPER_SIMD_RUN_DIR, ROOT, dicuq_dataset, new_run, paper_bin_dir,
    require_bench_binaries, require_paper_simd_binaries, write_version,
)
from study_dicuq import experiment_8_paper_cases


SCRIPT_ORDER = (
    "paper_bench1_raster_assets.py",
    "paper_bench2_geom_assets.py",
    "paper_bench3_ablation_assets.py",
    "paper_bench4_threading_assets.py",
    "paper_bench5_cyl_subtess_assets.py",
)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate benchmark data and paper assets.")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--bin-dir", type=pathlib.Path, default=paper_bin_dir())
    parser.add_argument("--runs", type=int, help="Repetitions per case (paper default 25)")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript asset export")
    parser.add_argument("--dicuq-data", type=pathlib.Path, help="Riley CSV dataset for benchmark 4")
    parser.add_argument(
        "--max-threads",
        type=int,
        default=None,
        help="Cap Benchmark 4 thread scaling at this thread count and run only the paper Tx1 curve.",
    )
    parser.add_argument(
        "--dicuq-runs",
        type=int,
        default=None,
        help="Repetitions per Benchmark 4 case (defaults to --runs, or 5 when --max-threads is set).",
    )
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")
    bin_dir = args.bin_dir.resolve()
    binaries = require_bench_binaries(range(1, 5), bin_dir)
    require_paper_simd_binaries(bin_dir)
    version_file = bin_dir / "paper-bench-version.txt"
    version = version_file.read_text().strip() if version_file.is_file() else "unknown"
    try:
        dicuq_data = dicuq_dataset(args.dicuq_data, args.smoke)
    except FileNotFoundError as error:
        parser.error(str(error))

    profile = "smoke" if args.smoke else "paper"
    run = new_run(args.out_dir, "benchmark", args.smoke, prefix=ROOT / "out" / f"benchmark_{profile}")
    paper_dir = (args.paper_dir or run / "paper").resolve()
    geom_suffix = "geom_1e2" if args.smoke else "geom_1e5"
    env = dict(
        os.environ, RILEY_PAPER_BENCH_ROOT=str(run),
        RILEY_PAPER_VERIF_ROOT=str(run / "analysis"), RILEY_PAPER_DIR=str(paper_dir),
        RILEY_PAPER_GEOM_SUFFIX=geom_suffix, RILEY_PAPER_BIN_DIR=str(bin_dir),
    )
    pixels = ["--pixels-x", "64", "--pixels-y", "40"] if args.smoke else []
    for name in ("fullraster", "geom", "sphere2000"):
        tag = f"bench_{name}"
        variants = [("on", "on_no_fallback")]
        if name == "sphere2000":
            variants += [("on", "off"), ("off", "off"), ("off", "on_no_fallback")]
        for simd, hull in variants:
            label = "simd" if simd == "on" else "scalar"
            case = run / PAPER_BENCH_DIRS[tag] / "experiment_1" / combined_case_dir_name(tag, label, hull, "memory")
            options = ["--total-threads", "1", "--save-strategy", "memory",
                       "--hull-mode", hull, "--sub-sample", "1", "--shader-subset", "paper", *pixels]
            if name == "geom":
                options += ["--data-suffix", geom_suffix]
            execute_case(run, case, binaries[name, simd], runs, options, version)

    seen = set()
    dicuq_dir = run / PAPER_BENCH_DIRS["bench_dicuq"]
    image_dir = dicuq_dir / "images"
    dicuq_runs = args.dicuq_runs if args.dicuq_runs is not None else (5 if args.max_threads is not None and not args.smoke else runs)
    dicuq_cases = experiment_8_paper_cases(max_threads=args.max_threads)
    for case in dicuq_cases:
        options = list(case["args"])
        options[options.index("--sample-mode") + 1] = "direct"
        if args.smoke:
            threads = options[options.index("--total-threads") + 1]
            save = options[options.index("--save-strategy") + 1]
            key = (threads, save)
            if int(threads) > 2 or key in seen:
                continue
            seen.add(key)
        case_dir = dicuq_dir / case["experiment"] / case["case_name"]
        execute_case(run, case_dir, binaries["dicuq", "on"], dicuq_runs, [
            *options, "--data-dir", command_path(dicuq_data), *pixels,
            "--image-out-dir", command_path(image_dir),
        ], version)

    write_version(image_dir, version)
    cylinder_run = run / PAPER_CYLINDER_RUN_DIR
    cylinder_command = [
        sys.executable, str(ROOT / "scripts" / "bench_cylinder_tess.py"),
        "--view", "faceon", "--out-dir", str(cylinder_run),
        "--bin-dir", str(bin_dir), "--reps", str(runs),
    ]
    if args.smoke:
        cylinder_command.append("--smoke")
    print(f"Running {PAPER_CYLINDER_RUN_DIR}", flush=True)
    with (run / f"{PAPER_CYLINDER_RUN_DIR}.log").open("w") as cylinder_log:
        subprocess.run(cylinder_command, cwd=ROOT, env=env, stdout=cylinder_log,
                       stderr=subprocess.STDOUT, check=True)
    write_version(cylinder_run, version)

    for script_name in SCRIPT_ORDER:
        subprocess.run([sys.executable, str(ROOT / "scripts" / script_name)],
                       cwd=ROOT, env=env, check=True)
    simd_run = run / PAPER_SIMD_RUN_DIR
    simd_command = [
        sys.executable, str(ROOT / "scripts" / "bench_simd_cpu_arch.py"),
        "--bin-dir", str(bin_dir), "--out-dir", str(simd_run), "--runs", str(runs),
    ]
    if args.smoke:
        simd_command.append("--smoke")
    subprocess.run(simd_command, cwd=ROOT, env=env, check=True)
    for filename in ("bench6_tabs.tex", "bench6_summary.csv"):
        shutil.copy2(simd_run / filename, paper_dir)
    write_version(paper_dir, version)
    print(f"Completed all benchmark scripts. Paper assets: {paper_dir}")
    return 0


def execute_case(
    run: pathlib.Path, case: pathlib.Path, binary: pathlib.Path, runs: int, options: list[str], version: str
) -> None:
    command = [str(binary), "--out-dir", command_path(case), "--runs", str(runs), *options]
    print(f"Running {case.relative_to(run)}", flush=True)
    try:
        run_command(command, case, {"binary": binary.name, "runs": runs})
    except subprocess.CalledProcessError:
        print(f"Benchmark failed. See {case / 'stderr.txt'}", file=sys.stderr)
        raise
    write_version(case, version)


if __name__ == "__main__":
    raise SystemExit(main())

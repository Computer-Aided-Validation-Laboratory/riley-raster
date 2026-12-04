#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys

from bench_common import command_path, native_exe
from benchmark_catalog import binary_name
from benchmark_runner import run_command
from paper_bench_common import combined_case_dir_name
from paper_run_common import ROOT, new_run, write_version
from study_dicuq import experiment_5_cases


SCRIPT_ORDER = (
    "paper_bench1_raster.py",
    "paper_bench2_geom.py",
    "paper_bench3_ablation.py",
    "paper_bench4_threading.py",
)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate benchmark data and paper assets.")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--runs", type=int, help="Repetitions per case (paper default 25)")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript asset export")
    parser.add_argument("--dicuq-data", type=pathlib.Path, help="Riley CSV dataset for benchmark 4")
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")
    dicuq_data = (args.dicuq_data or ROOT / "data" / "FE" / (
        "platehole3d_2mr_7f" if args.smoke else "platehole3d_6mr_63f"
    )).resolve()
    if not dicuq_data.is_dir():
        parser.error(f"Benchmark 4 input missing. Supply the paper FE dataset with --dicuq-data: {dicuq_data}")

    optimize = "Debug" if args.smoke else "ReleaseFast"
    run = new_run(args.out_dir, "benchmark", args.smoke)
    paper_dir = (args.paper_dir or run / "paper").resolve()
    geom_suffix = "geom_1e2" if args.smoke else "geom_1e5"
    env = dict(
        os.environ, RILEY_PAPER_BENCH_ROOT=str(run),
        RILEY_PAPER_VERIF_ROOT=str(run / "analysis"), RILEY_PAPER_DIR=str(paper_dir),
        RILEY_PAPER_GEOM_SUFFIX=geom_suffix,
    )
    targets = ("fullraster", "geom", "sphere2000", "dicuq")
    builds = (
        ("on", targets),
        ("off", ("sphere2000",)),
    )
    with (run / "build.log").open("w") as log:
        try:
            for simd, names in builds:
                subprocess.run(
                    ["zig", "build", *(f"install-bench-{name}" for name in names),
                     "--prefix", str(run), "-Dprecision=f64", f"-Dsimd={simd}",
                     f"-Doptimize={optimize}", "-j2"],
                    cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True,
                )
        except subprocess.CalledProcessError:
            print(f"Benchmark build failed. See {log.name}", file=sys.stderr)
            raise

    pixels = ["--pixels-x", "64", "--pixels-y", "40"] if args.smoke else []
    for name in targets[:3]:
        tag = f"bench_{name}"
        variants = [("on", "on_no_fallback")]
        if name == "sphere2000":
            variants += [("on", "off"), ("off", "off"), ("off", "on_no_fallback")]
        for simd, hull in variants:
            label = "simd" if simd == "on" else "scalar"
            case = run / tag / "experiment_1" / combined_case_dir_name(tag, label, hull, "memory")
            options = ["--total-threads", "1", "--save-strategy", "memory",
                       "--hull-mode", hull, "--sub-sample", "1", "--shader-subset", "paper", *pixels]
            if name == "geom":
                options += ["--data-suffix", geom_suffix]
            execute_case(run, case, name, simd, runs, options)

    seen = set()
    for case in experiment_5_cases():
        options = case["args"]
        if args.smoke:
            threads = options[options.index("--total-threads") + 1]
            save = options[options.index("--save-strategy") + 1]
            key = (threads, save)
            if int(threads) > 2 or key in seen:
                continue
            seen.add(key)
        case_dir = run / "bench_dicuq" / case["experiment"] / case["case_name"]
        image_dir = case_dir / "images"
        execute_case(run, case_dir, "dicuq", "on", runs, [
            *options, "--data-dir", command_path(dicuq_data), *pixels,
            "--image-out-dir", command_path(image_dir),
        ])

    for script_name in SCRIPT_ORDER:
        subprocess.run([sys.executable, str(ROOT / "scripts" / script_name)],
                       cwd=ROOT, env=env, check=True)
    write_version(paper_dir)
    print(f"Completed all benchmark scripts. Paper assets: {paper_dir}")
    return 0


def execute_case(
    run: pathlib.Path, case: pathlib.Path, name: str, simd: str, runs: int, options: list[str]
) -> None:
    binary = native_exe(run / "bin" / binary_name(name, simd=simd))
    command = [str(binary), "--out-dir", command_path(case), "--runs", str(runs), *options]
    print(f"Running {case.relative_to(run)}", flush=True)
    try:
        run_command(command, case, {"benchmark": name, "simd": simd, "runs": runs})
    except subprocess.CalledProcessError:
        print(f"Benchmark failed. See {case / 'stderr.txt'}", file=sys.stderr)
        raise
    write_version(case)


if __name__ == "__main__":
    raise SystemExit(main())

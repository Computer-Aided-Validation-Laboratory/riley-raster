# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Shared helpers for standalone paper benchmark runner scripts."""
from __future__ import annotations

import argparse
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from bench_common import command_path  # noqa: E402
from benchmark_runner import run_command  # noqa: E402
from paper_bench_common import combined_case_dir_name  # noqa: E402
from paper_run_common import (  # noqa: E402
    new_run,
    paper_bin_dir,
    require_bench_binaries,
    write_version,
)


def make_common_parser(description: str) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument(
        "--smoke",
        action="store_true",
        help="Run a quick smoke test (1 rep, small image).",
    )
    parser.add_argument(
        "--bin-dir",
        type=pathlib.Path,
        default=paper_bin_dir(),
        help="Directory containing compiled binaries (default: ./bin).",
    )
    parser.add_argument(
        "--runs",
        type=int,
        default=None,
        help="Repetitions per case (default: 25, or 1 with --smoke).",
    )
    parser.add_argument(
        "--out-dir",
        type=pathlib.Path,
        default=None,
        help="Output directory for this run (default: ./out/<tag>_<stamp>).",
    )
    return parser


def read_bin_version(bin_dir: pathlib.Path) -> str:
    version_file = bin_dir / "paper-bench-version.txt"
    if version_file.is_file():
        return version_file.read_text().strip()
    return "unknown"


def execute_case(
    run_root: pathlib.Path,
    case_dir: pathlib.Path,
    binary: pathlib.Path,
    runs: int,
    options: list[str],
    version: str,
) -> None:
    cmd = [
        str(binary),
        "--out-dir",
        command_path(case_dir),
        "--runs",
        str(runs),
        *options,
    ]
    print(f"Running {case_dir.relative_to(run_root)}", flush=True)
    try:
        run_command(cmd, case_dir, {"binary": binary.name, "runs": runs})
    except subprocess.CalledProcessError:
        print(
            f"Benchmark failed. See {case_dir / 'stderr.txt'}",
            file=sys.stderr,
        )
        raise
    write_version(case_dir, version)


def run_simple_bench(
    bench_id: int,
    name: str,
    dir_name: str,
    variants: list[tuple[str, str]],
    description: str,
    extra_geom_suffix: bool = False,
) -> int:
    parser = make_common_parser(description)
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")

    bin_dir = args.bin_dir.resolve()
    binaries = require_bench_binaries((bench_id,), bin_dir)
    version = read_bin_version(bin_dir)

    profile = "smoke" if args.smoke else "paper"
    run_root = new_run(
        args.out_dir,
        dir_name,
        args.smoke,
        prefix=ROOT / "out" / f"{dir_name}_{profile}",
    )
    pixels = ["--pixels-x", "64", "--pixels-y", "40"] if args.smoke else []
    geom_suffix = "geom_1e2" if args.smoke else "geom_1e5"
    tag = f"bench_{name}"

    for simd, hull in variants:
        label = "simd" if simd == "on" else "scalar"
        case_name = combined_case_dir_name(tag, label, hull, "memory")
        case_dir = run_root / dir_name / "experiment_1" / case_name
        options = [
            "--total-threads",
            "1",
            "--save-strategy",
            "memory",
            "--hull-mode",
            hull,
            "--sub-sample",
            "1",
            "--shader-subset",
            "paper",
            *pixels,
        ]
        if extra_geom_suffix:
            options += ["--data-suffix", geom_suffix]
        execute_case(
            run_root, case_dir, binaries[name, simd], runs, options, version
        )

    write_version(run_root, version)
    print(f"Completed {dir_name}. Output: {run_root}", flush=True)
    return 0

#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Study runner for the DIC Representative (bench_dicrep) benchmark."""
from __future__ import annotations

import argparse
import datetime as dt
import shlex
import subprocess
import sys
from enum import Enum
from pathlib import Path


DEFAULT_OUT_ROOT: Path = Path("out") / "benchmarks" / "dicrep"
DEFAULT_BINARY: Path = Path("bin") / "bench_dicrep_f64_simd"
DEFAULT_RUNS: int = 10
DEFAULT_THREADS: int = 6
DEFAULT_SAVE_STRATEGY: str = "memory"


class EDicRepMode(Enum):
    FULL = "full"
    CAM = "cam"
    RASTER = "raster"


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def default_out_dir(root: Path, mode: EDicRepMode) -> Path:
    stamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    return root / DEFAULT_OUT_ROOT / f"{stamp}_{mode.value}"


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Run the Riley DIC representative benchmark (bench_dicrep) "
            "in full (120 cases), cam (60 cases), or raster (60 cases) mode."
        )
    )
    parser.add_argument(
        "--mode",
        choices=[mode.value for mode in EDicRepMode],
        default=EDicRepMode.FULL.value,
        help="Benchmark mode: full (120), cam (60), or raster (60).",
    )
    parser.add_argument(
        "--runs",
        type=int,
        default=DEFAULT_RUNS,
        help=f"Number of timed runs per case (default: {DEFAULT_RUNS}).",
    )
    parser.add_argument(
        "--threads",
        type=int,
        default=DEFAULT_THREADS,
        help=f"Total worker threads (default: {DEFAULT_THREADS}).",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=None,
        help="Output directory for benchmark CSVs and metadata.",
    )
    parser.add_argument(
        "--image-out-dir",
        type=str,
        default="",
        help="Optional directory to save rendered images (default: '').",
    )
    parser.add_argument(
        "--save-strategy",
        type=str,
        default=DEFAULT_SAVE_STRATEGY,
        help=f"Save strategy passed to bench_dicrep (default: memory).",
    )
    parser.add_argument(
        "--binary",
        type=Path,
        default=None,
        help="Path to bench_dicrep binary (default: bin/bench_dicrep_f64_simd).",
    )
    parser.add_argument(
        "--smoke",
        action="store_true",
        help="Run minimal smoke subset.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    root = repo_root()
    mode = EDicRepMode(args.mode)

    binary = args.binary if args.binary is not None else root / DEFAULT_BINARY
    if not binary.is_absolute():
        binary = root / binary
    if not binary.is_file():
        print(f"Error: benchmark binary not found: {binary}", file=sys.stderr)
        return 1

    out_dir = (
        args.out_dir
        if args.out_dir is not None
        else default_out_dir(root, mode)
    )
    if not out_dir.is_absolute():
        out_dir = root / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    cmd: list[str] = [
        str(binary),
        "--mode",
        mode.value,
        "--out-dir",
        str(out_dir),
        "--runs",
        str(args.runs),
        "--total-threads",
        str(args.threads),
        "--image-out-dir",
        args.image_out_dir,
        "--save-strategy",
        args.save_strategy,
    ]
    if args.smoke:
        cmd.extend(["--smoke", "true"])

    print(f"Running: {shlex.join(cmd)}")
    print(f"Output : {out_dir}")
    proc = subprocess.run(cmd, cwd=root, check=False)
    return proc.returncode


if __name__ == "__main__":
    raise SystemExit(main())

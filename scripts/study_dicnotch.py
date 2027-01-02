#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Study runner for the DIC Notched-Plate (bench_dicnotch) benchmark."""
from __future__ import annotations

import argparse
import datetime as dt
from enum import Enum
from pathlib import Path
import shlex
import subprocess
import sys


from bench_common import benchmark_out_root, build_run_root, repo_root


DEFAULT_OUT_ROOT: Path = benchmark_out_root("dicnotch")
DEFAULT_BINARY: Path = Path("bin") / "bench_dicnotch_f64_simd"
DEFAULT_RUNS: int = 10
DEFAULT_THREADS: int = 6
DEFAULT_SAVE_STRATEGY: str = "memory"


class EDicNotchMode(Enum):
    FULL = "full"
    CAM = "cam"
    RASTER = "raster"
    CAM_STUDY = "cam_study"
    PSF = "psf"


class ESubPixelCenterMap(Enum):
    PER_TILE = "per_tile"
    FULL_IN_MEM = "full_in_mem"


def default_out_dir(root: Path, mode: EDicNotchMode) -> Path:
    return root / build_run_root("dicnotch", None, suffix=mode.value)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Run the Riley DIC notched-plate benchmark (bench_dicnotch) "
            "in full (120 cases), cam (60 cases), or raster (60 cases) mode."
        )
    )
    parser.add_argument(
        "--mode",
        choices=[mode.value for mode in EDicNotchMode],
        default=EDicNotchMode.FULL.value,
        help=(
            "Benchmark mode: full (120), cam (60), raster (60), "
            "cam_study (8 tri3 optics-matrix cases), "
            "or psf (18 tri3 PSF x buffer-mode cases)."
        ),
    )
    parser.add_argument(
        "--frames",
        type=int,
        default=1,
        help="Number of frames per case (duplicated displacements; default: 1).",
    )
    parser.add_argument(
        "--subpixel-center-map",
        choices=[item.value for item in ESubPixelCenterMap],
        default=ESubPixelCenterMap.PER_TILE.value,
        help="Camera subpixel center map mode (default: per_tile).",
    )
    parser.add_argument(
        "--cam-mode-sweep",
        action="store_true",
        help=(
            "Run cam_study across frames=(2,4,8) and "
            "subpixel_center_map=(per_tile,full_in_mem)."
        ),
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
        help="Save strategy passed to bench_dicnotch (default: memory).",
    )
    parser.add_argument(
        "--binary",
        type=Path,
        default=None,
        help=(
            "Path to bench_dicnotch binary "
            "(default: bin/bench_dicnotch_f64_simd)."
        ),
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
    mode = EDicNotchMode(args.mode)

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

    if args.cam_mode_sweep:
        sweep_root = (
            args.out_dir
            if args.out_dir is not None
            else default_out_dir(root, EDicNotchMode.CAM_STUDY)
        )
        if not sweep_root.is_absolute():
            sweep_root = root / sweep_root
        sweep_root.mkdir(parents=True, exist_ok=True)
        for frames in (2, 4, 8):
            for center_map in ESubPixelCenterMap:
                sub_dir = sweep_root / f"f{frames}_{center_map.value}"
                sub_dir.mkdir(parents=True, exist_ok=True)
                cmd: list[str] = [
                    str(binary),
                    "--mode",
                    EDicNotchMode.CAM_STUDY.value,
                    "--frames",
                    str(frames),
                    "--subpixel-center-map",
                    center_map.value,
                    "--out-dir",
                    str(sub_dir),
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
                proc = subprocess.run(cmd, cwd=root, check=False)
                if proc.returncode != 0:
                    return proc.returncode
        print(f"Sweep complete. Output root: {sweep_root}")
        return 0

    cmd: list[str] = [
        str(binary),
        "--mode",
        mode.value,
        "--frames",
        str(args.frames),
        "--subpixel-center-map",
        args.subpixel_center_map,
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

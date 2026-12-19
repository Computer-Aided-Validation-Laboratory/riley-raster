#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 6: SIMD CPU-architecture target sweep."""
from __future__ import annotations

import os
import subprocess
import sys

from _bench_util import ROOT, make_common_parser, read_bin_version
from paper_run_common import (
    PAPER_SIMD_RUN_DIR,
    new_run,
    require_paper_simd_binaries,
    write_version,
)


def main() -> int:
    parser = make_common_parser(__doc__)
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")

    bin_dir = args.bin_dir.resolve()
    require_paper_simd_binaries(bin_dir)
    version = read_bin_version(bin_dir)
    profile = "smoke" if args.smoke else "paper"
    run_root = new_run(
        args.out_dir,
        PAPER_SIMD_RUN_DIR,
        args.smoke,
        prefix=ROOT / "out" / f"{PAPER_SIMD_RUN_DIR}_{profile}",
    )
    simd_run = run_root / PAPER_SIMD_RUN_DIR
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "bench_simd_cpu_arch.py"),
        "--bin-dir",
        str(bin_dir),
        "--out-dir",
        str(simd_run),
        "--runs",
        str(runs),
    ]
    if args.smoke:
        cmd.append("--smoke")

    env = dict(os.environ, RILEY_PAPER_BIN_DIR=str(bin_dir))
    print(f"Running {PAPER_SIMD_RUN_DIR}", flush=True)
    subprocess.run(cmd, cwd=ROOT, env=env, check=True)
    write_version(simd_run, version)
    write_version(run_root, version)
    print(f"Completed {PAPER_SIMD_RUN_DIR}. Output: {run_root}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

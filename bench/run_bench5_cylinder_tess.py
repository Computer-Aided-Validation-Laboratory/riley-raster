#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 5: cylinder sub-tessellation accuracy and speed."""
from __future__ import annotations

import os
import subprocess
import sys

from _bench_util import ROOT, make_common_parser, read_bin_version
from paper_run_common import PAPER_CYLINDER_RUN_DIR, new_run, write_version


def main() -> int:
    parser = make_common_parser(__doc__)
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")

    bin_dir = args.bin_dir.resolve()
    version = read_bin_version(bin_dir)
    profile = "smoke" if args.smoke else "paper"
    run_root = new_run(
        args.out_dir,
        PAPER_CYLINDER_RUN_DIR,
        args.smoke,
        prefix=ROOT / "out" / f"{PAPER_CYLINDER_RUN_DIR}_{profile}",
    )
    cyl_run = run_root / PAPER_CYLINDER_RUN_DIR
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "bench_cylinder_tess.py"),
        "--view",
        "faceon",
        "--out-dir",
        str(cyl_run),
        "--bin-dir",
        str(bin_dir),
        "--reps",
        str(runs),
    ]
    if args.smoke:
        cmd.append("--smoke")

    env = dict(os.environ, RILEY_PAPER_BIN_DIR=str(bin_dir))
    print(f"Running {PAPER_CYLINDER_RUN_DIR}", flush=True)
    with (run_root / f"{PAPER_CYLINDER_RUN_DIR}.log").open("w") as log_file:
        subprocess.run(
            cmd,
            cwd=ROOT,
            env=env,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            check=True,
        )
    write_version(cyl_run, version)
    write_version(run_root, version)
    print(f"Completed {PAPER_CYLINDER_RUN_DIR}. Output: {run_root}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

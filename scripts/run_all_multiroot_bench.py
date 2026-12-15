#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Run the raster and mesh multi-root benchmarks in sequence."""

import argparse
import datetime as dt
from pathlib import Path
import subprocess
import sys

from bench_common import repo_root


ROOT = repo_root()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-root", type=Path, default=ROOT / "out" / "bench_multiroot")
    parser.add_argument("--runs", type=int, help="Timed repetitions per case for both benchmarks")
    parser.add_argument("--quick", action="store_true", help="Use one repetition and no warmup")
    args = parser.parse_args()
    if args.runs is not None and args.runs < 1:
        parser.error("--runs must be positive")

    stamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    out_dir = args.out_root.resolve() / stamp
    options = ["--runs", str(args.runs)] if args.runs is not None else []
    if args.quick:
        options.append("--quick")
    for name, selector in (("raster", ["--study", "--"]), ("meshes", [])):
        script = ROOT / "scripts" / f"bench_multiroot_{name}.py"
        subprocess.run(
            [sys.executable, str(script), *selector, "--out-root", str(out_dir / name), *options],
            cwd=ROOT,
            check=True,
        )
    print(f"Multi-root benchmark results: {out_dir}")


if __name__ == "__main__":
    main()

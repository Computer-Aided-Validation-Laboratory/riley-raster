#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compile the six paper verification executables."""
import argparse
import pathlib
import sys
import shlex
import subprocess

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from paper_run_common import ROOT, VERIF_SMOKE_PREFIX, riley_version


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="Compile smaller Debug verification cases")
    parser.add_argument("--prefix", type=pathlib.Path, help="Install prefix for the bin directory")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    prefix = (args.prefix or (VERIF_SMOKE_PREFIX if args.smoke else ROOT)).resolve()
    optimize = "Debug" if args.smoke else "ReleaseFast"
    command = [
        "zig", "build", "install-paper-verif", "--prefix", str(prefix),
        "-Dprecision=f64", "-Dsimd=on", f"-Doptimize={optimize}",
        f"-Dpaper-smoke={str(args.smoke).lower()}",
    ]
    print(shlex.join(command), flush=True)
    if not args.dry_run:
        version = riley_version()
        subprocess.run(command, cwd=ROOT, check=True)
        (prefix / "bin" / "paper-verif-version.txt").write_text(version + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

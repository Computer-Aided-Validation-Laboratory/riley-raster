#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Run the paper figure generators in verification case order."""

from pathlib import Path
import subprocess
import sys

from paper_common import parse_args, sync_to_paper


GENERATORS = (
    "paper_overview_assets.py", "paper_a1_assets.py", "paper_a2_assets.py",
    "paper_b_inputs_assets.py", "paper_b1_assets.py",
    "paper_c1_assets.py", "paper_c2_assets.py",
    "paper_d_assets.py", "paper_e_assets.py", "paper_f_assets.py",
)


def main():
    args = parse_args(__doc__)
    directory = Path(__file__).resolve().parent
    for generator in GENERATORS:
        result = subprocess.run([
            sys.executable, str(directory / generator),
            "--paper-dir", str(args.paper_dir), "--output", str(args.output),
            "--no-sync-paper",
        ])
        if result.returncode:
            return result.returncode
    if args.sync_paper:
        copied = sync_to_paper(args.output, args.paper_dir)
        print(f"Synced {copied} verif_* assets to {args.paper_dir.expanduser()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

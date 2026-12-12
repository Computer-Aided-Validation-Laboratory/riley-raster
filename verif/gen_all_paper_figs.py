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

from paper_figs_common import parse_args, sync_to_paper


GENERATORS = (
    "paper_figs_overview.py", "paper_figs_a1.py", "paper_figs_a2.py",
    "paper_figs_b_inputs.py", "paper_figs_b1.py",
    "paper_figs_c1.py", "paper_figs_c2.py",
    "paper_figs_d.py", "paper_figs_e.py", "paper_figs_f.py",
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

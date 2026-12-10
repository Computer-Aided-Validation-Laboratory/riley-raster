#!/usr/bin/env python3
"""Run the paper figure generators in verification case order."""

from pathlib import Path
import subprocess
import sys

from paper_figs_common import parse_args


GENERATORS = (
    "paper_figs_overview.py", "paper_figs_a1.py", "paper_figs_a2.py",
    "paper_figs_b_inputs.py", "paper_figs_b1.py",
    "paper_figs_c1.py", "paper_figs_c2.py", "paper_figs_e.py", "paper_figs_f.py",
)


def main():
    args = parse_args(__doc__)
    directory = Path(__file__).resolve().parent
    for generator in GENERATORS:
        result = subprocess.run([
            sys.executable, str(directory / generator),
            "--paper-dir", str(args.paper_dir), "--output", str(args.output),
        ])
        if result.returncode:
            return result.returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

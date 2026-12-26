# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Run selected standalone cases in paper order."""
import argparse
import csv
import subprocess
import sys
from pathlib import Path

from common import ROOT, TAGS, case_output_path, csv_rows, output_root, preflight, stem
import verif_params as p

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true", default=p.SMOKE_MODE)
    parser.add_argument("--case", action="append", choices=TAGS)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--accuracy-px", type=float)
    args = parser.parse_args()
    cases = [case for case in TAGS if case in (args.case or p.RUN_CASES)]
    preflight(cases)
    output = output_root(args.smoke, args.output)
    output.mkdir(parents=True, exist_ok=True)
    summary = output / ("verif_summary.csv" if args.output is None else "summary.csv")
    rows = []
    for case in cases:
        cmd = [sys.executable, str(ROOT / "verif" / f"verif_{stem(case)}.py")]
        if args.output is not None:
            cmd.extend(("--output", str(args.output.resolve())))
        if args.smoke:
            cmd.append("--smoke")
        if args.accuracy_px is not None:
            cmd.extend(("--accuracy-px", str(args.accuracy_px)))
        try:
            subprocess.run(cmd, cwd=ROOT, check=True)
            code = 0
        except subprocess.CalledProcessError as error:
            code = error.returncode
        totals={}
        child_summary=case_output_path(case, args.smoke, args.output)/"summary.csv"
        if child_summary.is_file():
            with child_summary.open() as stream:
                totals=next(csv.DictReader(stream),{})
            totals.pop("case",None)
        rows.append(dict(case=case,exit_code=code,**totals))
        csv_rows(summary,rows)
    raise SystemExit(any(row["exit_code"] for row in rows))

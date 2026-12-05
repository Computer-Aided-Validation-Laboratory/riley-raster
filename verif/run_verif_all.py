"""Run selected standalone cases in paper order."""
import argparse
import csv
import subprocess
import sys
from pathlib import Path

from common import ROOT, TAGS, csv_rows, preflight, stem
import verif_params as p

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true", default=p.SMOKE_MODE)
    parser.add_argument("--case", action="append", choices=TAGS)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    cases = [case for case in TAGS if case in (args.case or p.RUN_CASES)]
    preflight(cases)
    output = args.output or ROOT / p.OUTPUT_DIR
    if args.output is None and args.smoke:
        output /= "smoke"
    output.mkdir(parents=True, exist_ok=True)
    rows = []
    for case in cases:
        cmd = [sys.executable, str(ROOT / "verif" / f"verif_{stem(case)}.py"),
               "--output", str(output.resolve())]
        if args.smoke:
            cmd.append("--smoke")
        try:
            subprocess.run(cmd, cwd=ROOT, check=True)
            code = 0
        except subprocess.CalledProcessError as error:
            code = error.returncode
        totals={}
        child_summary=output/stem(case)/"summary.csv"
        if child_summary.is_file():
            with child_summary.open() as stream:
                totals=next(csv.DictReader(stream),{})
            totals.pop("case",None)
        rows.append(dict(case=case,exit_code=code,**totals))
        csv_rows(output/"summary.csv",rows)
    raise SystemExit(any(row["exit_code"] for row in rows))

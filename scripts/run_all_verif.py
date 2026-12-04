#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys

from paper_run_common import ROOT, new_run, write_version


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate verification data and paper assets.")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript asset export")
    args = parser.parse_args()

    optimize = "Debug" if args.smoke else "ReleaseFast"
    run = new_run(args.out_dir, "verification", args.smoke)
    for name in ("data", "texture"):
        (run / name).symlink_to(ROOT / name, target_is_directory=True)
    data_dir = run / "verif"
    paper_dir = (args.paper_dir or run / "paper").resolve()
    env = dict(os.environ, RILEY_PAPER_VERIF_ROOT=str(data_dir), RILEY_PAPER_DIR=str(paper_dir))
    build = [
        "zig", "build", "paper-verif", "-Dprecision=f64", "-Dsimd=on",
        f"-Doptimize={optimize}", f"-Dpaper-work-dir={run}",
    ]
    if args.smoke:
        build.extend(["-Dpaper-smoke=true", "-j2"])
    with (run / "build.log").open("w") as log:
        try:
            subprocess.run(build, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True)
        except subprocess.CalledProcessError:
            print(f"Verification generation failed. See {log.name}", file=sys.stderr)
            raise

    for case in range(1, 7):
        case_dir = data_dir / f"verif_{case}"
        write_version(case_dir)
        if case in (2, 6):
            subprocess.run(
                [sys.executable, str(ROOT / "scripts" / f"paper_verif_{case}_helper.py")],
                cwd=ROOT, env=env, check=True,
            )
        subprocess.run(
            [sys.executable, str(ROOT / "scripts" / f"paper_verif_{case}.py")],
            cwd=ROOT, env=env, check=True,
        )

    write_version(paper_dir)
    print(f"Completed all verification scripts. Paper assets: {paper_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

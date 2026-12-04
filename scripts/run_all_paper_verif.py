#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys

from paper_run_common import ROOT, VERIF_SMOKE_PREFIX, new_run, paper_bin_dir, require_verif_binaries, write_version


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate verification data and paper assets.")
    parser.add_argument("--smoke", action="store_true", help="Use the separately compiled smoke binaries")
    parser.add_argument("--bin-dir", type=pathlib.Path, help="Directory containing the verification executables")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript asset export")
    args = parser.parse_args()

    default_bin_dir = VERIF_SMOKE_PREFIX / "bin" if args.smoke else paper_bin_dir()
    bin_dir = (args.bin_dir or default_bin_dir).resolve()
    binaries = require_verif_binaries(range(1, 7), bin_dir, args.smoke)
    version_file = bin_dir / "paper-verif-version.txt"
    version = version_file.read_text().strip() if version_file.is_file() else "unknown"
    run = new_run(args.out_dir, "verification", args.smoke)
    for name in ("data", "texture"):
        (run / name).symlink_to(ROOT / name, target_is_directory=True)
    data_dir = run / "verif"
    paper_dir = (args.paper_dir or run / "paper").resolve()
    env = dict(
        os.environ, RILEY_PAPER_VERIF_ROOT=str(data_dir), RILEY_PAPER_DIR=str(paper_dir),
        RILEY_PAPER_BIN_DIR=str(bin_dir),
    )
    with (run / "verification.log").open("w") as log:
        for binary in binaries:
            print(f"Running {binary.name}", flush=True)
            try:
                subprocess.run([str(binary)], cwd=run, stdout=log, stderr=subprocess.STDOUT, check=True)
            except subprocess.CalledProcessError:
                print(f"{binary.name} failed. See {log.name}", file=sys.stderr)
                raise

    for case in range(1, 7):
        case_dir = data_dir / f"verif_{case}"
        write_version(case_dir, version)
        if case in (2, 6):
            helper_args = ["--edge-segments", "128"] if args.smoke else []
            subprocess.run(
                [sys.executable, str(ROOT / "scripts" / f"paper_verif_{case}_helper.py"), *helper_args],
                cwd=ROOT, env=env, check=True,
            )
        subprocess.run(
            [sys.executable, str(ROOT / "scripts" / f"paper_verif_{case}.py")],
            cwd=ROOT, env=env, check=True,
        )

    write_version(paper_dir, version)
    print(f"Completed all verification scripts. Paper assets: {paper_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

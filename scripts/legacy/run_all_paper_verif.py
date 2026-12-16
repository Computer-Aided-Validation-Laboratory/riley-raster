#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
from __future__ import annotations

import argparse
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from paper_run_common import ROOT, VERIF_SMOKE_PREFIX, new_run, paper_bin_dir, require_verif_binaries, write_version


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate verification data and paper assets.")
    parser.add_argument("--smoke", action="store_true", help="Use the separately compiled smoke binaries")
    parser.add_argument("--bin-dir", type=pathlib.Path, help="Directory containing the verification executables")
    parser.add_argument("--out-dir", type=pathlib.Path, help="New directory for this run (default: out/verif_<timestamp>)")
    parser.add_argument("--paper-dir", type=pathlib.Path, help="Optional manuscript asset export")
    args = parser.parse_args()

    default_bin_dir = VERIF_SMOKE_PREFIX / "bin" if args.smoke else paper_bin_dir()
    bin_dir = (args.bin_dir or default_bin_dir).resolve()
    cases = range(1, 7)
    binaries = require_verif_binaries(cases, bin_dir, args.smoke)
    version_file = bin_dir / "paper-verif-version.txt"
    version = version_file.read_text().strip() if version_file.is_file() else "unknown"
    run = new_run(args.out_dir, "verification", args.smoke, prefix=ROOT / "out" / "verif")
    paper_dir = (args.paper_dir or run / "paper").resolve()
    env = dict(
        os.environ, RILEY_PAPER_VERIF_ROOT=str(run), RILEY_PAPER_DIR=str(paper_dir),
        RILEY_PAPER_BIN_DIR=str(bin_dir),
    )
    log_path = run / "verification.log"
    with tempfile.TemporaryDirectory(prefix=".work-", dir=run) as directory, log_path.open("w") as log:
        work_dir = pathlib.Path(directory)
        for name in ("data", "texture"):
            (work_dir / name).symlink_to(ROOT / name, target_is_directory=True)
        # The native executables write to verif/ relative to their working directory.
        (work_dir / "verif").symlink_to(run, target_is_directory=True)
        for binary in binaries:
            print(f"Running {binary.name}", flush=True)
            try:
                subprocess.run([str(binary)], cwd=work_dir, stdout=log, stderr=subprocess.STDOUT, check=True)
            except subprocess.CalledProcessError:
                print(f"{binary.name} failed. See {log_path}", file=sys.stderr)
                raise

    for case in cases:
        case_dir = run / f"verif_{case}"
        write_version(case_dir, version)
        if case in (2, 6):
            helper_args = ["--edge-segments", "128"] if args.smoke else []
            subprocess.run(
                [sys.executable, str(ROOT / "scripts" / "legacy" / f"paper_verif_{case}_helper.py"), *helper_args],
                cwd=ROOT, env=env, check=True,
            )
        subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "legacy" / f"paper_verif_{case}.py")],
            cwd=ROOT, env=env, check=True,
        )
        if case in (5, 6) and paper_dir != case_dir:
            paper_dir.mkdir(parents=True, exist_ok=True)
            for name in (f"tabs_verif_{case}.tex", f"figs_verif_{case}.tex"):
                shutil.copy2(case_dir / name, paper_dir)
            for figure in sorted(case_dir.glob(f"fig_verif_{case}_*.png")):
                shutil.copy2(figure, paper_dir)

    write_version(paper_dir, version)
    print(f"Completed all verification scripts. Paper assets: {paper_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

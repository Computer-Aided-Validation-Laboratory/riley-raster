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

import pathlib
import subprocess
import sys

from bench_common import repo_root


def python_path() -> pathlib.Path:
    venv_python = repo_root() / ".venv" / "bin" / "python"
    if venv_python.exists():
        return venv_python
    return pathlib.Path(sys.executable)


def run_script(script_name: str) -> None:
    script_path = repo_root() / "scripts" / script_name
    print(f"Running {script_name}...")
    subprocess.run(
        [str(python_path()), str(script_path)],
        cwd=repo_root(),
        check=True,
    )


def main() -> int:
    bench_scripts = [
        "paper_bench1_raster.py",
        "paper_bench2_geom.py",
        "paper_bench3_ablation.py",
        "paper_bench4_threading.py",
    ]

    print("Running paper benchmark scripts...")
    for script_name in bench_scripts:
        run_script(script_name)

    print("Completed all paper benchmark scripts.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

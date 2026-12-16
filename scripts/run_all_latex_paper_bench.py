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

import os
import pathlib
import subprocess
import sys

from bench_common import repo_root
from paper_run_common import PAPER_SIMD_RUN_DIR


def python_path() -> pathlib.Path:
    venv_python = repo_root() / ".venv" / "bin" / "python"
    if venv_python.exists():
        return venv_python
    return pathlib.Path(sys.executable)


def run_script(script_name: str, env: dict[str, str]) -> None:
    script_path = repo_root() / "scripts" / script_name
    print(f"Running {script_name}...", flush=True)
    subprocess.run(
        [str(python_path()), str(script_path)],
        cwd=repo_root(),
        env=env,
        check=True,
    )


def main() -> int:
    env = dict(os.environ)
    source = env.get("RILEY_PAPER_BENCH_ROOT")
    if source:
        run_dir = pathlib.Path(source).expanduser().resolve()
    else:
        paper_runs = repo_root() / "out"
        run_dir = next(
            (path for path in sorted(paper_runs.glob("benchmark_paper_*"), reverse=True)
             if (path / PAPER_SIMD_RUN_DIR / "bench6_summary.csv").is_file()),
            None,
        )
    if run_dir is not None:
        env["RILEY_PAPER_BENCH_ROOT"] = str(run_dir)
        if (run_dir / "analysis").is_dir():
            env.setdefault("RILEY_PAPER_VERIF_ROOT", str(run_dir / "analysis"))
        print(f"Using paper benchmark results from {run_dir}", flush=True)

    bench_scripts = [
        "paper_bench1_raster_assets.py",
        "paper_bench2_geom_assets.py",
        "paper_bench3_ablation_assets.py",
        "paper_bench4_threading_assets.py",
        "paper_bench5_cyl_subtess_assets.py",
        "paper_bench5_app_simd_assets.py",
    ]

    print("Running paper benchmark scripts...")
    for script_name in bench_scripts:
        run_script(script_name, env)

    print("Completed all paper benchmark scripts.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

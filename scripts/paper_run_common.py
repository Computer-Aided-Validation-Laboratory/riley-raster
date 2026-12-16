# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Paths and provenance for fresh paper analysis runs."""
from __future__ import annotations

import datetime
import os
import pathlib
import re

from bench_common import native_exe, repo_root
from benchmark_catalog import (
    PAPER_SIMD_BENCHMARK, PAPER_SIMD_CPU_TARGETS, PAPER_SIMD_VARIANTS, binary_name,
)


ROOT = repo_root()
VERSION_FILE = "riley-version.txt"
VERIF_SMOKE_PREFIX = ROOT / "out" / "paper" / "build-verif-smoke"
PAPER_BENCH_BINARIES = {
    1: (("fullraster", "on"),),
    2: (("geom", "on"),),
    3: (("sphere2000", "on"), ("sphere2000", "off")),
    4: (("dicuq", "on"),),
}
PAPER_BENCH_DIRS = {
    "bench_fullraster": "bench1_fullraster",
    "bench_geom": "bench2_geom",
    "bench_sphere2000": "bench3_sphere2000",
    "bench_dicuq": "bench4_dicuq",
}
PAPER_SIMD_RUN_DIR = "bench6_simd"
PAPER_CYLINDER_RUN_DIR = "bench5_cylinder_tess"
VERIF_ROOT = pathlib.Path(os.environ.get("RILEY_PAPER_VERIF_ROOT", ROOT / "verif"))


def riley_version() -> str:
    manifest = (ROOT / "build.zig.zon").read_text()
    version = re.search(r'^\s*\.version\s*=\s*"([^"]+)"\s*,', manifest, re.MULTILINE)
    if version is None:
        raise ValueError("Missing .version in build.zig.zon")
    return version[1]


def write_version(directory: pathlib.Path, version: str | None = None) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / VERSION_FILE).write_text((version if version is not None else riley_version()) + "\n")


def new_run(path: pathlib.Path | None, kind: str, smoke: bool, *,
            prefix: pathlib.Path | None = None) -> pathlib.Path:
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    profile = "smoke" if smoke else "paper"
    prefix = prefix or ROOT / "out" / "paper" / f"{kind}_{profile}"
    run = (path or prefix.with_name(f"{prefix.name}_{stamp}")).resolve()
    run.mkdir(parents=True)
    print(f"Run directory: {run}", flush=True)
    return run


def dicuq_dataset(path: pathlib.Path | None, smoke: bool) -> pathlib.Path:
    name = "platehole3d_2mr_7f" if smoke else "platehole3d_6mr_63f"
    bundled = ROOT / "data" / "FE" / "platewithhole" / name
    sibling = ROOT.parent / "riley-raster-data-fe" / "data" / name
    dataset = (path or (sibling if not bundled.is_dir() and sibling.is_dir() else bundled)).resolve()
    for file_name in ("coords.csv", "connect.csv", "uvs.csv", *(f"field_disp_{axis}.csv" for axis in "xyz")):
        if not (dataset / file_name).is_file():
            raise FileNotFoundError(f"{dataset / file_name}. Supply the paper FE dataset with --dicuq-data.")
    return dataset


def paper_bin_dir() -> pathlib.Path:
    return pathlib.Path(os.environ.get("RILEY_PAPER_BIN_DIR", ROOT / "bin")).resolve()


def require_binaries(paths: list[pathlib.Path], build_command: str) -> None:
    missing = [str(path) for path in paths if not path.is_file() or not os.access(path, os.X_OK)]
    if missing:
        raise FileNotFoundError(
            "Missing or non-executable paper binaries:\n  " + "\n  ".join(missing)
            + f"\nBuild them with {build_command}"
        )


def require_verif_binaries(cases: range | tuple[int, ...], bin_dir: pathlib.Path | None = None,
                           smoke: bool = False) -> list[pathlib.Path]:
    directory = bin_dir or paper_bin_dir()
    binaries = [native_exe(directory / f"paper-verif-{case}") for case in cases]
    command = "python scripts/legacy/compile_verif.py" + (" --smoke" if smoke else "")
    require_binaries(binaries, command)
    return binaries


def require_bench_binaries(cases: range | tuple[int, ...],
                           bin_dir: pathlib.Path | None = None) -> dict[tuple[str, str], pathlib.Path]:
    directory = bin_dir or paper_bin_dir()
    binaries = {
        (name, simd): native_exe(directory / binary_name(name, simd=simd))
        for case in cases
        for name, simd in PAPER_BENCH_BINARIES[case]
    }
    require_binaries(list(binaries.values()), "python scripts/compile_benchmarks.py paper_bench")
    return binaries


def require_paper_simd_binaries(bin_dir: pathlib.Path) -> dict[tuple[str, str], pathlib.Path]:
    binaries = {
        (variant, tag): native_exe(bin_dir / f"{PAPER_SIMD_BENCHMARK}_{variant}_{tag}")
        for variant in PAPER_SIMD_VARIANTS
        for tag in PAPER_SIMD_CPU_TARGETS
    }
    require_binaries(list(binaries.values()), f"python scripts/compile_benchmarks.py {PAPER_SIMD_BENCHMARK}")
    return binaries

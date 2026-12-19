#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Compile all Riley paper benchmark binaries using ziglang from the venv."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import pathlib
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from bench_common import native_exe  # noqa: E402
from benchmark_catalog import (  # noqa: E402
    CYLINDER_TESS_BENCHMARKS,
    PAPER_SIMD_BENCHMARK,
    PAPER_SIMD_CPU_TARGETS,
    PAPER_SIMD_VARIANTS,
    binary_name,
)
from paper_run_common import PAPER_BENCH_BINARIES, riley_version  # noqa: E402

ALL_GROUPS = ("paper_bench", "cylinder_tess", "paper_bench6_simd")


def zig_command() -> list[str]:
    """Return the zig invocation, preferring the venv's ziglang package."""
    if importlib.util.find_spec("ziglang") is not None:
        return [sys.executable, "-m", "ziglang"]
    zig_exe = shutil.which("zig")
    if zig_exe is not None:
        return [zig_exe]
    raise RuntimeError(
        "No Zig compiler found. Install riley with dev extras "
        "(pip install -e '.[dev]') so the ziglang package is available, "
        "or put zig on PATH."
    )


def compile_paper_bench(
    zig_cmd: list[str],
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
) -> None:
    """Compile bench1-bench4 binaries (f64, simd on/off as needed)."""
    def run_builds(prefix: pathlib.Path) -> None:
        for simd in ("on", "off"):
            targets = [
                f"install-bench-{name}"
                for cases in PAPER_BENCH_BINARIES.values()
                for name, mode in cases
                if mode == simd
            ]
            cmd = [
                *zig_cmd,
                "build",
                *targets,
                "--prefix",
                str(prefix),
                "-Dprecision=f64",
                f"-Dsimd={simd}",
                f"-Doptimize={optimize}",
            ]
            print(shlex.join(cmd), flush=True)
            if not dry_run:
                subprocess.run(cmd, cwd=ROOT, check=True)

    if dry_run:
        run_builds(bin_dir / ".paper_bench_build")
        return

    version = riley_version()
    bin_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bin_dir) as staging:
        prefix = pathlib.Path(staging)
        run_builds(prefix)
        for cases in PAPER_BENCH_BINARIES.values():
            for name, simd in cases:
                src = native_exe(prefix / "bin" / binary_name(name, simd=simd))
                src.replace(bin_dir / src.name)
        meta = prefix / "paper-bench-version.txt"
        meta.write_text(version + "\n")
        meta.replace(bin_dir / meta.name)


def compile_cylinder_tess(
    zig_cmd: list[str],
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
) -> None:
    """Compile bench5 cylinder tessellation accuracy and render binaries."""
    targets = [
        f"install-bench-{name.replace('_', '-')}"
        for name in CYLINDER_TESS_BENCHMARKS
    ]

    def run_build(prefix: pathlib.Path) -> None:
        cmd = [
            *zig_cmd,
            "build",
            *targets,
            "--prefix",
            str(prefix),
            "-Dprecision=f64",
            "-Dsimd=on",
            f"-Doptimize={optimize}",
        ]
        print(shlex.join(cmd), flush=True)
        if not dry_run:
            subprocess.run(cmd, cwd=ROOT, check=True)

    if dry_run:
        run_build(bin_dir / ".cylinder_tess_build")
        return

    bin_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bin_dir) as staging:
        prefix = pathlib.Path(staging)
        run_build(prefix)
        for name in CYLINDER_TESS_BENCHMARKS:
            src = native_exe(prefix / "bin" / binary_name(name, simd="on"))
            src.replace(bin_dir / src.name)


def compile_paper_simd(
    zig_cmd: list[str],
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
    jobs: int = 2,
    skip_existing: bool = False,
) -> None:
    """Compile bench6 SIMD CPU-architecture target matrix."""
    targets = [
        (variant, simd, lanes, tag, cpu)
        for variant, (simd, lanes) in PAPER_SIMD_VARIANTS.items()
        for tag, cpu in PAPER_SIMD_CPU_TARGETS.items()
    ]

    def build_cmd(
        simd: str,
        lanes: int | None,
        cpu: str,
        prefix: pathlib.Path,
    ) -> list[str]:
        cmd = [
            *zig_cmd,
            "build",
            "install-bench-sphere2000",
            "--prefix",
            str(prefix),
            f"-Dcpu={cpu}",
            f"-Doptimize={optimize}",
            "-Dprecision=f64",
            f"-Dsimd={simd}",
            "-Dstrip=true",
            "-j1",
        ]
        if lanes is not None:
            cmd.append(f"-Dsimd-vector-width={lanes}")
        return cmd

    if dry_run:
        for variant, simd, lanes, tag, cpu in targets:
            dest = native_exe(
                bin_dir / f"{PAPER_SIMD_BENCHMARK}_{variant}_{tag}"
            )
            prefix = (
                bin_dir / f".{PAPER_SIMD_BENCHMARK}_build" / f"{variant}_{tag}"
            )
            cmd = build_cmd(simd, lanes, cpu, prefix)
            print(f"{dest.name}: {shlex.join(cmd)}", flush=True)
        return

    version = riley_version()
    bin_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bin_dir) as staging:
        staging_dir = pathlib.Path(staging)

        def compile_one(
            entry: tuple[str, str, int | None, str, str],
        ) -> None:
            variant, simd, lanes, tag, cpu = entry
            dest = native_exe(
                bin_dir / f"{PAPER_SIMD_BENCHMARK}_{variant}_{tag}"
            )
            if skip_existing and dest.is_file():
                print(f"{dest.name}: skipping (already exists)", flush=True)
                return
            prefix = staging_dir / f"{variant}_{tag}"
            cmd = build_cmd(simd, lanes, cpu, prefix)
            print(f"{dest.name}: {shlex.join(cmd)}", flush=True)
            subprocess.run(cmd, cwd=ROOT, check=True)
            src_name = binary_name("sphere2000", simd=simd, lanes=lanes)
            src = native_exe(prefix / "bin" / src_name)
            src.replace(dest)

        with ThreadPoolExecutor(max_workers=jobs) as pool:
            list(pool.map(compile_one, targets))

        meta = staging_dir / f"{PAPER_SIMD_BENCHMARK}_build.json"
        meta.write_text(
            json.dumps(
                {
                    "riley_version": version,
                    "optimize": optimize,
                    "variants": {
                        k: {"simd": s, "lanes": l}
                        for k, (s, l) in PAPER_SIMD_VARIANTS.items()
                    },
                },
                indent=2,
            )
            + "\n"
        )
        meta.replace(bin_dir / meta.name)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "groups",
        nargs="*",
        choices=ALL_GROUPS,
        help="Optional subset of groups to build (default: all).",
    )
    parser.add_argument(
        "--bin-dir",
        type=pathlib.Path,
        default=ROOT / "bin",
        help="Output directory for compiled binaries (default: ./bin).",
    )
    parser.add_argument(
        "--optimize",
        choices=("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"),
        default="ReleaseFast",
        help="Zig optimization mode (default: ReleaseFast).",
    )
    parser.add_argument(
        "--jobs",
        type=int,
        default=2,
        help="Concurrent builds for bench6 SIMD matrix (default: 2).",
    )
    parser.add_argument(
        "--skip-existing",
        action="store_true",
        help="Skip existing bench6 SIMD binaries.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print build commands without executing them.",
    )
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")

    zig_cmd = zig_command()
    print(f"Using Zig: {shlex.join(zig_cmd)}", flush=True)
    bin_dir = args.bin_dir.resolve()
    selected = tuple(args.groups) if args.groups else ALL_GROUPS

    if "paper_bench" in selected:
        compile_paper_bench(zig_cmd, bin_dir, args.optimize, args.dry_run)
    if "cylinder_tess" in selected:
        compile_cylinder_tess(zig_cmd, bin_dir, args.optimize, args.dry_run)
    if "paper_bench6_simd" in selected:
        compile_paper_simd(
            zig_cmd,
            bin_dir,
            args.optimize,
            args.dry_run,
            jobs=args.jobs,
            skip_existing=args.skip_existing,
        )
    print(f"Done. Binaries in: {bin_dir}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

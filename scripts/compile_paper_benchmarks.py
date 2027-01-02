#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Compile only the binaries required by scripts/run_all_paper_bench.py."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import pathlib
import shlex
import subprocess

from bench_common import native_exe
from benchmark_catalog import (
    CYLINDER_TESS_BENCHMARKS,
    binary_name,
    build_command,
)
from compile_benchmarks import (
    ROOT,
    compile_paper_bench,
    compile_paper_simd,
    compute_source_hash,
    is_up_to_date,
    make_build_config,
    resolve_fork_paths,
    warn_skipped,
    write_binary_metadata,
)
from paper_run_common import riley_version


def compile_cylinder_tess(
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
    jobs: int = 2,
    extra_build_flags: list[str] | None = None,
    *,
    source_hash: str,
    version: str,
    fork_paths: list[str] | None = None,
    force: bool = False,
) -> None:
    flags = extra_build_flags or []

    def compile_one(name: str) -> None:
        dest = native_exe(bin_dir / binary_name(name, "f64", "on", None))
        config = make_build_config(
            optimize=optimize,
            precision="f64",
            simd="on",
            forks=fork_paths,
        )
        if not force and is_up_to_date(dest, source_hash, config):
            warn_skipped(dest)
            return
        command = build_command(name, "f64", "on", None)
        if flags:
            command = [*command[:2], *flags, *command[2:]]
        opt_idx = command.index("-Doptimize=ReleaseFast")
        command[opt_idx] = f"-Doptimize={optimize}"
        if bin_dir != ROOT / "bin":
            command.extend(("--prefix-exe-dir", str(bin_dir)))
        print(shlex.join(command), flush=True)
        if not dry_run:
            subprocess.run(command, cwd=ROOT, check=True)
            write_binary_metadata(dest, source_hash, version, config)

    with ThreadPoolExecutor(max_workers=jobs) as pool:
        list(pool.map(compile_one, CYLINDER_TESS_BENCHMARKS))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--jobs",
        type=int,
        default=2,
        help="Concurrent benchmark builds (default: 2)",
    )
    parser.add_argument(
        "--bin-dir",
        type=pathlib.Path,
        default=ROOT / "bin",
        help="Output directory for benchmark binaries",
    )
    parser.add_argument(
        "--optimize",
        choices=("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"),
        default="ReleaseFast",
        help="Zig build mode",
    )
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument(
        "--force",
        action="store_true",
        help="Recompile even if binaries match the current source hash",
    )
    parser.add_argument(
        "--skip-existing",
        action="store_true",
        help="Skip building paper_bench6_simd binaries that already exist",
    )
    parser.add_argument(
        "--dev",
        action="store_true",
        help="Use editable sibling forks (../lagomath, ../luca-render)",
    )
    parser.add_argument(
        "--fork",
        action="append",
        dest="forks",
        default=None,
        help="Repeatable local dependency fork path passed as --fork=<path>",
    )
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")

    bin_dir = args.bin_dir.resolve()
    fork_paths = resolve_fork_paths(args.dev, args.forks)
    extra_flags = [f"--fork={path}" for path in fork_paths]
    source_hash = compute_source_hash(fork_paths)
    version = riley_version()

    compile_paper_bench(
        bin_dir,
        args.optimize,
        args.dry_run,
        extra_build_flags=extra_flags,
        source_hash=source_hash,
        fork_paths=fork_paths,
        force=args.force,
    )
    compile_cylinder_tess(
        bin_dir,
        args.optimize,
        args.dry_run,
        jobs=args.jobs,
        extra_build_flags=extra_flags,
        source_hash=source_hash,
        version=version,
        fork_paths=fork_paths,
        force=args.force,
    )
    compile_paper_simd(
        bin_dir,
        args.optimize,
        args.dry_run,
        jobs=args.jobs,
        skip_existing=args.skip_existing,
        extra_build_flags=extra_flags,
        source_hash=source_hash,
        fork_paths=fork_paths,
        force=args.force,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

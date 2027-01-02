#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compile benchmarks; defaults to the standard catalog and all paper variants."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import pathlib
import shlex
import subprocess
import sys
import tempfile
from bench_common import native_exe, repo_root
from benchmark_catalog import (
    BENCHMARKS,
    CYLINDER_TESS_BENCHMARKS,
    PAPER_SIMD_BENCHMARK,
    PAPER_SIMD_CPU_TARGETS,
    PAPER_SIMD_VARIANTS,
    SPECKLE_BENCHMARK,
    binary_name,
    build_command,
)
from paper_run_common import PAPER_BENCH_BINARIES, riley_version


ROOT = repo_root()
COMPILE_BENCHMARKS = (*BENCHMARKS, SPECKLE_BENCHMARK, *CYLINDER_TESS_BENCHMARKS)
PAPER_BENCH = "paper_bench"
DEV_FORKS = ("../lagomath", "../luca-render")


def resolve_fork_paths(dev: bool, forks: list[str] | None) -> list[str]:
    paths: list[str] = []
    if dev:
        paths.extend(DEV_FORKS)
    if forks:
        paths.extend(forks)
    return list(dict.fromkeys(paths))


def fork_flags(dev: bool, forks: list[str] | None) -> list[str]:
    return [f"--fork={path}" for path in resolve_fork_paths(dev, forks)]


def _collect_source_files(
    label: str, root_dir: pathlib.Path
) -> list[tuple[str, pathlib.Path]]:
    files: list[pathlib.Path] = []
    for name in ("build.zig", "build.zig.zon"):
        candidate = root_dir / name
        if candidate.is_file():
            files.append(candidate)
    src_dir = root_dir / "src"
    if src_dir.is_dir():
        files.extend(sorted(src_dir.rglob("*.zig")))
    return [
        (f"{label}:{path.relative_to(root_dir).as_posix()}", path)
        for path in files
    ]


def compute_source_hash(fork_paths: list[str] | None = None) -> str:
    hasher = hashlib.sha256()
    entries = _collect_source_files("riley", ROOT)
    for fork in fork_paths or []:
        fork_dir = (ROOT / fork).resolve()
        if fork_dir.is_dir():
            entries.extend(_collect_source_files(f"fork:{fork}", fork_dir))
    for key, path in entries:
        hasher.update(f"{key}\0".encode("utf-8"))
        hasher.update(path.read_bytes())
        hasher.update(b"\0")
    return hasher.hexdigest()


def metadata_path(binary_path: pathlib.Path) -> pathlib.Path:
    if binary_path.suffix == ".exe":
        return binary_path.with_suffix(".json")
    return binary_path.with_name(f"{binary_path.name}.json")


def make_build_config(
    *,
    optimize: str,
    precision: str,
    simd: str,
    lanes: int | None = None,
    cpu: str | None = None,
    forks: list[str] | None = None,
) -> dict[str, object]:
    return {
        "optimize": optimize,
        "precision": precision,
        "simd": simd,
        "lanes": lanes,
        "cpu": cpu,
        "forks": list(forks or []),
    }


def is_up_to_date(
    binary_path: pathlib.Path,
    source_hash: str,
    build_config: dict[str, object],
) -> bool:
    meta_file = metadata_path(binary_path)
    if not binary_path.is_file() or not meta_file.is_file():
        return False
    try:
        data = json.loads(meta_file.read_text())
    except (OSError, json.JSONDecodeError):
        return False
    return (
        data.get("source_hash") == source_hash
        and data.get("build_config") == build_config
    )


def warn_skipped(binary_path: pathlib.Path) -> None:
    print(
        f"WARNING: {binary_path.name} is already compiled for current source "
        "hash; skipping (pass --force to recompile).",
        file=sys.stderr,
        flush=True,
    )


def write_binary_metadata(
    binary_path: pathlib.Path,
    source_hash: str,
    version: str,
    build_config: dict[str, object],
) -> None:
    meta_file = metadata_path(binary_path)
    payload = {
        "binary": binary_path.name,
        "source_hash": source_hash,
        "riley_version": version,
        "build_config": build_config,
    }
    meta_file.write_text(json.dumps(payload, indent=2) + "\n")


def compile_paper_bench(
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
    extra_build_flags: list[str] | None = None,
    *,
    source_hash: str | None = None,
    fork_paths: list[str] | None = None,
    force: bool = False,
) -> None:
    flags = extra_build_flags or []
    src_hash = (
        source_hash
        if source_hash is not None
        else compute_source_hash(fork_paths)
    )
    pending: list[tuple[str, str, dict[str, object]]] = []
    for cases in PAPER_BENCH_BINARIES.values():
        for name, simd in cases:
            dest = native_exe(bin_dir / binary_name(name, simd=simd))
            config = make_build_config(
                optimize=optimize,
                precision="f64",
                simd=simd,
                forks=fork_paths,
            )
            if not force and is_up_to_date(dest, src_hash, config):
                warn_skipped(dest)
                continue
            pending.append((name, simd, config))

    if not pending:
        return

    def compile_binaries(prefix: pathlib.Path) -> None:
        for simd in ("on", "off"):
            targets = [
                f"install-bench-{name}"
                for name, mode, _ in pending
                if mode == simd
            ]
            if not targets:
                continue
            command = [
                "zig",
                "build",
                *flags,
                *targets,
                "--prefix",
                str(prefix),
                "-Dprecision=f64",
                f"-Dsimd={simd}",
                f"-Doptimize={optimize}",
            ]
            print(shlex.join(command), flush=True)
            if not dry_run:
                subprocess.run(command, cwd=ROOT, check=True)

    if dry_run:
        compile_binaries(bin_dir / ".paper_bench_build")
        return

    version = riley_version()
    bin_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bin_dir) as staging:
        prefix = pathlib.Path(staging)
        compile_binaries(prefix)
        for name, simd, config in pending:
            source = native_exe(prefix / "bin" / binary_name(name, simd=simd))
            dest = bin_dir / source.name
            source.replace(dest)
            write_binary_metadata(dest, src_hash, version, config)
        metadata = prefix / "paper-bench-version.txt"
        metadata.write_text(version + "\n")
        metadata.replace(bin_dir / metadata.name)


def compile_paper_simd(
    bin_dir: pathlib.Path,
    optimize: str,
    dry_run: bool,
    jobs: int = 2,
    skip_existing: bool = False,
    extra_build_flags: list[str] | None = None,
    *,
    source_hash: str | None = None,
    fork_paths: list[str] | None = None,
    force: bool = False,
) -> None:
    flags = extra_build_flags or []
    src_hash = (
        source_hash
        if source_hash is not None
        else compute_source_hash(fork_paths)
    )
    targets = [
        (variant, simd, lanes, tag, cpu)
        for variant, (simd, lanes) in PAPER_SIMD_VARIANTS.items()
        for tag, cpu in PAPER_SIMD_CPU_TARGETS.items()
    ]

    def build_cmd(
        simd: str, lanes: int | None, cpu: str, prefix: pathlib.Path
    ) -> list[str]:
        command = [
            "zig",
            "build",
            *flags,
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
            command.append(f"-Dsimd-vector-width={lanes}")
        return command

    def target_config(
        simd: str, lanes: int | None, cpu: str
    ) -> dict[str, object]:
        return make_build_config(
            optimize=optimize,
            precision="f64",
            simd=simd,
            lanes=lanes,
            cpu=cpu,
            forks=fork_paths,
        )

    if dry_run:
        for variant, simd, lanes, tag, cpu in targets:
            dest = native_exe(
                bin_dir / f"{PAPER_SIMD_BENCHMARK}_{variant}_{tag}"
            )
            config = target_config(simd, lanes, cpu)
            if not force and is_up_to_date(dest, src_hash, config):
                warn_skipped(dest)
                continue
            if skip_existing and dest.is_file():
                print(f"{dest.name}: skipping (already exists)", flush=True)
                continue
            prefix = (
                bin_dir
                / f".{PAPER_SIMD_BENCHMARK}_build"
                / f"{variant}_{tag}"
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
            config = target_config(simd, lanes, cpu)
            if not force and is_up_to_date(dest, src_hash, config):
                warn_skipped(dest)
                return
            if skip_existing and dest.is_file():
                print(f"{dest.name}: skipping (already exists)", flush=True)
                return
            prefix = staging_dir / f"{variant}_{tag}"
            cmd = build_cmd(simd, lanes, cpu, prefix)
            print(f"{dest.name}: {shlex.join(cmd)}", flush=True)
            subprocess.run(cmd, cwd=ROOT, check=True)
            source = native_exe(
                prefix
                / "bin"
                / binary_name("sphere2000", simd=simd, lanes=lanes)
            )
            source.replace(dest)
            write_binary_metadata(dest, src_hash, version, config)

        with ThreadPoolExecutor(max_workers=jobs) as pool:
            list(pool.map(compile_one, targets))

        metadata = staging_dir / f"{PAPER_SIMD_BENCHMARK}_build.json"
        metadata.write_text(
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
        metadata.replace(bin_dir / metadata.name)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "benchmarks",
        nargs="*",
        help=(
            f"Benchmark names, including {PAPER_BENCH} and "
            f"{PAPER_SIMD_BENCHMARK}; omit to build the standard catalog "
            "and all paper variants"
        ),
    )
    parser.add_argument("--precision", choices=("f64", "f32"), default="f64")
    parser.add_argument("--simd", choices=("on", "off"), default="on")
    parser.add_argument("--lanes", type=int)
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
    names = args.benchmarks or (
        *COMPILE_BENCHMARKS,
        PAPER_BENCH,
        PAPER_SIMD_BENCHMARK,
    )
    bin_dir = args.bin_dir.resolve()
    fork_paths = resolve_fork_paths(args.dev, args.forks)
    extra_flags = [f"--fork={path}" for path in fork_paths]
    source_hash = compute_source_hash(fork_paths)
    version = riley_version()
    default_variant = (args.precision, args.simd) == (
        "f64",
        "on",
    ) and args.lanes in (None, 8)
    if args.lanes is not None and args.lanes < 1:
        parser.error("--lanes must be positive")
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    for name in names:
        if name not in (
            *COMPILE_BENCHMARKS,
            PAPER_BENCH,
            PAPER_SIMD_BENCHMARK,
        ):
            parser.error(f"Unknown benchmark: {name}")

    if PAPER_BENCH in names:
        if args.benchmarks and not default_variant:
            parser.error(
                "The paper benchmark suite uses f64 and the default SIMD width"
            )
        compile_paper_bench(
            bin_dir,
            args.optimize,
            args.dry_run,
            extra_build_flags=extra_flags,
            source_hash=source_hash,
            fork_paths=fork_paths,
            force=args.force,
        )

    if PAPER_SIMD_BENCHMARK in names:
        if args.benchmarks and not default_variant:
            parser.error(
                "Benchmark 6 compiles its own scalar and width {2, 4, 8} "
                "matrix in f64"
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

    def compile_one(name: str) -> None:
        dest = native_exe(
            bin_dir
            / binary_name(name, args.precision, args.simd, args.lanes)
        )
        config = make_build_config(
            optimize=args.optimize,
            precision=args.precision,
            simd=args.simd,
            lanes=args.lanes,
            forks=fork_paths,
        )
        if not args.force and is_up_to_date(dest, source_hash, config):
            warn_skipped(dest)
            return
        command = build_command(name, args.precision, args.simd, args.lanes)
        if extra_flags:
            command = [*command[:2], *extra_flags, *command[2:]]
        opt_idx = command.index("-Doptimize=ReleaseFast")
        command[opt_idx] = f"-Doptimize={args.optimize}"
        if bin_dir != ROOT / "bin":
            command.extend(("--prefix-exe-dir", str(bin_dir)))
        print(shlex.join(command), flush=True)
        if not args.dry_run:
            subprocess.run(command, cwd=ROOT, check=True)
            write_binary_metadata(dest, source_hash, version, config)

    standard_names = dict.fromkeys(
        name for name in names if name in COMPILE_BENCHMARKS
    )
    if PAPER_BENCH in names and default_variant:
        for cases in PAPER_BENCH_BINARIES.values():
            for name, _ in cases:
                standard_names.pop(name, None)
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        list(pool.map(compile_one, standard_names))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())

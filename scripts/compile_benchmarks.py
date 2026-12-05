#!/usr/bin/env python3
"""Compile benchmarks; defaults to the standard catalog and all paper variants."""
import argparse
import json
import pathlib
import shlex
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from bench_common import native_exe, repo_root
from benchmark_catalog import (
    BENCHMARKS, PAPER_SIMD_BENCHMARK, PAPER_SIMD_CPU_TARGETS, SPECKLE_BENCHMARK,
    binary_name, build_command,
)
from paper_run_common import PAPER_BENCH_BINARIES, riley_version


ROOT = repo_root()
COMPILE_BENCHMARKS = (*BENCHMARKS, SPECKLE_BENCHMARK)
PAPER_BENCH = "paper_bench"


def compile_paper_bench(bin_dir: pathlib.Path, optimize: str, dry_run: bool) -> None:
    def compile_binaries(prefix: pathlib.Path) -> None:
        for simd in ("on", "off"):
            targets = [f"install-bench-{name}" for cases in PAPER_BENCH_BINARIES.values()
                       for name, mode in cases if mode == simd]
            command = [
                "zig", "build", *targets, "--prefix", str(prefix),
                "-Dprecision=f64", f"-Dsimd={simd}", f"-Doptimize={optimize}",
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
        for cases in PAPER_BENCH_BINARIES.values():
            for name, simd in cases:
                source = native_exe(prefix / "bin" / binary_name(name, simd=simd))
                source.replace(bin_dir / source.name)
        metadata = prefix / "paper-bench-version.txt"
        metadata.write_text(version + "\n")
        metadata.replace(bin_dir / metadata.name)


def compile_paper_simd(bin_dir: pathlib.Path, optimize: str, dry_run: bool) -> None:
    def compile_one(tag: str, cpu: str, prefix: pathlib.Path) -> None:
        dest = native_exe(bin_dir / f"{PAPER_SIMD_BENCHMARK}_{tag}")
        command = [
            "zig", "build", "install-bench-sphere2000", "--prefix", str(prefix),
            f"-Dcpu={cpu}", f"-Doptimize={optimize}", "-Dprecision=f64",
            "-Dsimd=on", "-Dsimd-vector-width=8", "-Dstrip=true", "-j1",
        ]
        print(f"{dest.name}: {shlex.join(command)}", flush=True)
        if not dry_run:
            subprocess.run(command, cwd=ROOT, check=True)

    if dry_run:
        for tag, cpu in PAPER_SIMD_CPU_TARGETS.items():
            compile_one(tag, cpu, bin_dir / f".{PAPER_SIMD_BENCHMARK}_build" / tag)
        return

    version = riley_version()
    bin_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=bin_dir) as staging:
        for tag, cpu in PAPER_SIMD_CPU_TARGETS.items():
            compile_one(tag, cpu, pathlib.Path(staging) / tag)
        for tag in PAPER_SIMD_CPU_TARGETS:
            source = native_exe(pathlib.Path(staging) / tag / "bin" / binary_name("sphere2000"))
            source.replace(native_exe(bin_dir / f"{PAPER_SIMD_BENCHMARK}_{tag}"))
        metadata = pathlib.Path(staging) / f"{PAPER_SIMD_BENCHMARK}_build.json"
        metadata.write_text(json.dumps({"riley_version": version, "optimize": optimize}, indent=2) + "\n")
        metadata.replace(bin_dir / metadata.name)


def main():
    parser = argparse.ArgumentParser(__doc__)
    parser.add_argument("benchmarks", nargs="*", help=f"Benchmark names, including {PAPER_BENCH} and {PAPER_SIMD_BENCHMARK}; omit to build the standard catalog and all paper variants")
    parser.add_argument("--precision", choices=("f64", "f32"), default="f64")
    parser.add_argument("--simd", choices=("on", "off"), default="on")
    parser.add_argument("--lanes", type=int)
    parser.add_argument("--jobs", type=int, default=2, help="Concurrent benchmark builds (default: 2)")
    parser.add_argument("--bin-dir", type=pathlib.Path, default=ROOT / "bin", help="Output directory for benchmark binaries")
    parser.add_argument("--optimize", choices=("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"),
                        default="ReleaseFast", help="Zig build mode")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    names = args.benchmarks or (*COMPILE_BENCHMARKS, PAPER_BENCH, PAPER_SIMD_BENCHMARK)
    bin_dir = args.bin_dir.resolve()
    default_variant = (args.precision, args.simd) == ("f64", "on") and args.lanes in (None, 8)
    if args.lanes is not None and args.lanes < 1:
        parser.error("--lanes must be positive")
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    for name in names:
        if name not in (*COMPILE_BENCHMARKS, PAPER_BENCH, PAPER_SIMD_BENCHMARK):
            parser.error(f"Unknown benchmark: {name}")

    if PAPER_BENCH in names:
        if args.benchmarks and not default_variant:
            parser.error("The paper benchmark suite uses f64 and the default SIMD width")
        compile_paper_bench(bin_dir, args.optimize, args.dry_run)

    if PAPER_SIMD_BENCHMARK in names:
        if args.benchmarks and not default_variant:
            parser.error("Benchmark 5 requires f64, SIMD on, and eight SIMD lanes")
        compile_paper_simd(bin_dir, args.optimize, args.dry_run)

    def compile_one(name):
        command = build_command(name, args.precision, args.simd, args.lanes)
        command[command.index("-Doptimize=ReleaseFast")] = f"-Doptimize={args.optimize}"
        if bin_dir != ROOT / "bin":
            command.extend(("--prefix-exe-dir", str(bin_dir)))
        print(shlex.join(command), flush=True)
        if not args.dry_run:
            subprocess.run(command, cwd=ROOT, check=True)
    standard_names = dict.fromkeys(name for name in names if name in COMPILE_BENCHMARKS)
    if PAPER_BENCH in names and default_variant:
        for cases in PAPER_BENCH_BINARIES.values():
            for name, _ in cases:
                standard_names.pop(name, None)
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        list(pool.map(compile_one, standard_names))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())

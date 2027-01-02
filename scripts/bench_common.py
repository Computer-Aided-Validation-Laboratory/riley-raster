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


import csv
import datetime as dt
import pathlib
import sys


def native_exe(path: pathlib.Path) -> pathlib.Path:
    """Return the host executable path without duplicating an existing suffix."""
    if sys.platform == "win32" and path.suffix.lower() != ".exe":
        return path.with_name(path.name + ".exe")
    return path


def benchmark_tag(benchmark_name: str) -> str:
    return benchmark_name.removeprefix("bench_")


def repo_root() -> pathlib.Path:
    return pathlib.Path(__file__).resolve().parent.parent


BENCHMARKS_OUT_ROOT = pathlib.Path("out") / "benchmarks"


def benchmark_out_root(benchmark_name: str) -> pathlib.Path:
    return BENCHMARKS_OUT_ROOT / benchmark_tag(benchmark_name)


def build_run_root(
    benchmark_name: str,
    out_root: pathlib.Path | None,
    suffix: str | None = None,
) -> pathlib.Path:
    root_dir = out_root or benchmark_out_root(benchmark_name)
    timestamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    run_name = f"{timestamp}_{suffix}" if suffix else timestamp
    return root_dir / run_name


def default_image_out_dir(benchmark_name: str) -> pathlib.Path:
    return pathlib.Path("out") / f"bench_images_{benchmark_tag(benchmark_name)}"


def timestamp_string() -> str:
    return dt.datetime.now().strftime("%Y%m%d_%H%M%S")


def command_path(path: pathlib.Path) -> str:
    path_abs = path.resolve()
    root_abs = repo_root().resolve()
    try:
        return str(path_abs.relative_to(root_abs))
    except ValueError:
        return str(path_abs)


def format_duration(seconds: float) -> str:
    if seconds >= 3600.0:
        return f"{seconds / 3600.0:.2f} h"
    if seconds >= 60.0:
        return f"{seconds / 60.0:.2f} min"
    return f"{seconds:.2f} s"


def write_timing_csv(
    benchmark_name: str,
    rows: list[dict[str, object]],
    timestamp: str,
) -> pathlib.Path:
    out_dir = repo_root() / "out"
    out_dir.mkdir(parents=True, exist_ok=True)
    csv_path = out_dir / f"time_{benchmark_name}_{timestamp}.csv"
    with csv_path.open("w", newline="") as csv_file:
        writer = csv.DictWriter(
            csv_file,
            fieldnames=[
                "benchmark",
                "kind",
                "name",
                "seconds",
            ],
        )
        writer.writeheader()
        for row in rows:
            writer.writerow(row)
    return csv_path


if __name__ == "__main__":
    raise SystemExit(
        "Import this module from a bench_X.py script.",
    )

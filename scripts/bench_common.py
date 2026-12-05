#!/usr/bin/env python3
from __future__ import annotations


import csv
import datetime as dt
import hashlib
import json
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


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha256_file(path: pathlib.Path) -> str:
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def write_json(path: pathlib.Path, value) -> None:
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8')


def claim_output(out: pathlib.Path, *, allow_empty: bool = False) -> None:
    """Reserve a fresh destination, retaining the claim even on failure."""
    message = 'use a fresh output directory; no resume; results are never overwritten'
    try:
        out.mkdir(parents=True, exist_ok=allow_empty)
        if allow_empty:
            require(not any(out.iterdir()), message)
            # Two processes can both see an empty directory, but only one can create the claim.
            (out / '.comparison-claim').open('x').close()
    except FileExistsError as exc:
        raise ValueError(message) from exc


def build_run_root(
    benchmark_name: str,
    out_root: pathlib.Path | None,
) -> pathlib.Path:
    root_dir = out_root or (
        pathlib.Path("out") / f"bench_stats_{benchmark_tag(benchmark_name)}"
    )
    timestamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S")
    return root_dir / timestamp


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

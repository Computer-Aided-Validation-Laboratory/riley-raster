#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compare multi-root policies and prepared edge functions on SIMD.

Defaults: 96 elements, 512x512 pixels, 1x1 subsampling. --typical selects
1000 elements, 1024x1024 pixels, and 2x2 subsampling. Summary CSV includes
timings, throughput, solver metrics, and end-to-end ratios to the one-root
baseline. Experiment3 sweeps both edge modes for both scenes and varies
subsampling to expose preparation/containment crossover behaviour.
"""

from __future__ import annotations

from benchmark_runner import run_command

from bench_common import native_exe, repo_root
from benchmark_catalog import binary_name as catalog_binary_name

import argparse
import csv
import datetime as dt
import math
import itertools
import pathlib
import statistics


ROOT = repo_root()
FIELDS = (
    "geometry_ms",
    "prepare_ms",
    "raster_ms",
    "active_ms",
    "e2e_ms",
    "solver_calls",
    "solver_iters",
    "solver_diverged",
    "visible",
    "shaded",
    "melems_s",
    "mpx_s",
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(__doc__)
    parser.add_argument(
        "--out-root",
        type=pathlib.Path,
        default=pathlib.Path("out/bench_stats_multiroot"),
    )
    parser.add_argument("--elements-per-type", type=int, default=24)
    parser.add_argument("--width", type=int, default=512)
    parser.add_argument("--height", type=int, default=512)
    parser.add_argument("--sub-sample", type=int, default=4)
    parser.add_argument(
        "--typical",
        action="store_true",
        help="Use 1000 elements, 1024x1024, 2x2 subsampling",
    )
    parser.add_argument("--runs", type=int, default=30)
    parser.add_argument("--warmup", type=int, default=1)
    parser.add_argument("--threads", type=int, default=1)
    parser.add_argument(
        "--quick",
        action="store_true",
        help="One short run of each mode",
    )
    parser.add_argument("--shading-study", action="store_true",
                        help="Compare checker/nodal/Catmull-Rom/pipe shading across scenes and buffers")
    parser.add_argument("--binary", type=pathlib.Path, help="Use a preserved benchmark binary")
    args = parser.parse_args()
    if args.typical:
        args.elements_per_type = 250
        args.width = 1024
        args.height = 1024
        args.sub_sample = 2
    if args.quick:
        args.runs = 1
        args.warmup = 0
    return args


def run_case(
    args: argparse.Namespace,
    backend: str,
    name: str,
    mode: str,
    scene: str = "multi_root",
    flat_scale: float = 1.0,
    runs: int | None = None,
    warmup: int | None = None,
    one_root_edge_mode: str = "on_the_fly",
    multi_root_edge_mode: str = "on_the_fly",
    buffer_mode: str = "tile_local",
    sub_sample: int | None = None,
    shader: str = "checker",
) -> list[dict[str, str]]:
    if args.binary is not None:
        exe = args.binary.resolve()
    else:
        simd = "off" if backend == "scalar" else "on"
        exe = native_exe(ROOT / "bin" / catalog_binary_name("multiroot", simd=simd))
    case_dir = args.out_dir / name
    cmd = [
        str(exe),
        "--out-dir",
        str(case_dir),
        "--shader",
        shader,
        "--elements-per-type",
        str(args.elements_per_type),
        "--width",
        str(args.width),
        "--height",
        str(args.height),
        "--sub-sample",
        str(args.sub_sample if sub_sample is None else sub_sample),
        "--runs",
        str(args.runs if runs is None else runs),
        "--warmup",
        str(args.warmup if warmup is None else warmup),
        "--threads",
        str(args.threads),
        "--mode",
        mode,
        "--one-root-edge-mode",
        one_root_edge_mode,
        "--multi-root-edge-mode",
        multi_root_edge_mode,
        "--buffer-mode",
        buffer_mode,
        "--scene",
        scene,
        "--flat-scale",
        str(flat_scale),
    ]
    print(name, flush=True)
    run_command(cmd, case_dir)
    with (case_dir / "raw_stats_multiroot.csv").open(newline="") as file:
        return [
            {"backend": backend, **row} for row in csv.DictReader(file)
        ]


def match_flat_shading(args: argparse.Namespace, target: int) -> float:
    """Match aggregate shaded subpixels outside timed baseline runs."""
    scale = 1.0
    best_scale = scale
    best_error = float("inf")
    tolerance = max(0.005, 16 / target)
    for attempt in range(10):
        rows = run_case(
            args,
            "simd",
            f"calibrate_flat_{attempt}",
            mode="multiroot_fast",
            scene="one_root",
            flat_scale=scale,
            runs=1,
            warmup=0,
        )
        shaded = int(rows[0]["shaded"])
        if shaded == 0:
            raise RuntimeError("Flat baseline shaded no samples")
        error = abs(shaded - target) / target
        if error < best_error:
            best_scale = scale
            best_error = error
        if error <= tolerance:
            return scale
        scale *= math.sqrt(target / shaded)
    if best_error <= tolerance:
        return best_scale
    raise RuntimeError(
        f"Flat baseline shading mismatch: best error {best_error:.2%}, "
        f"allowed {tolerance:.2%}"
    )


def run_shading_study(args: argparse.Namespace) -> None:
    rows = []
    summary = []
    for scene, shader, buffer_mode in itertools.product(
        ("multi_root", "one_root"), ("checker", "nodal", "texture", "pipe"),
        ("tile_local", "global_subpx_full", "global_subpx_stripe"),
    ):
        for mode in (("multiroot_fast", "multiroot_robust") if scene == "multi_root" else ("multiroot_fast",)):
            name = f"{scene}_{shader}_{buffer_mode}_{mode}"
            samples = run_case(args, "simd", name, mode, scene,
                               buffer_mode=buffer_mode, shader=shader)
            rows.extend(samples)
            item = {"scene": scene, "shader": shader, "buffer_mode": buffer_mode, "mode": mode}
            for field in FIELDS:
                values = [float(sample[field]) for sample in samples]
                median = statistics.median(values)
                item[f"{field}_median"] = median
                item[f"{field}_mad"] = statistics.median(abs(value - median) for value in values)
            summary.append(item)
    for filename, records in (("shading_raw.csv", rows), ("shading_summary.csv", summary)):
        with (args.out_dir / filename).open("w", newline="") as file:
            writer = csv.DictWriter(file, fieldnames=records[0].keys())
            writer.writeheader()
            writer.writerows(records)
    print(f"Shading study: {args.out_dir}")


def main() -> None:
    args = parse_args()
    timestamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S")
    args.out_dir = args.out_root / timestamp
    args.out_dir.mkdir(parents=True, exist_ok=True)
    backends = ("simd",)
    if args.shading_study:
        run_shading_study(args)
        return

    modes = ("multiroot_fast", "multiroot_robust")
    raw_rows: list[dict[str, str]] = []
    for backend in backends:
        for mode in modes:
            name = f"{backend}_{mode}"
            raw_rows.extend(
                run_case(args, backend, name, mode=mode, scene="multi_root")
            )

    reference = next(
        row for row in raw_rows
        if row["backend"] == "simd" and row["mode"] == "multiroot_fast"
    )
    target_shaded = int(reference["shaded"])
    if target_shaded == 0:
        raise RuntimeError("Multi-root reference shaded no samples")

    flat_scale = match_flat_shading(args, target_shaded)
    for backend in backends:
        raw_rows.extend(
            run_case(
                args,
                backend,
                f"{backend}_one_root_baseline",
                mode="multiroot_fast",
                scene="one_root",
                flat_scale=flat_scale,
            )
        )

    with (args.out_dir / "raw_stats_multiroot.csv").open(
        "w", newline=""
    ) as file:
        writer = csv.DictWriter(file, fieldnames=raw_rows[0].keys())
        writer.writeheader()
        writer.writerows(raw_rows)

    summary_rows = []
    for backend in backends:
        cases = [
            ("multi_root", "multiroot_fast"),
            ("multi_root", "multiroot_robust"),
            ("one_root", "multiroot_fast"),
        ]
        for scene, mode in cases:
            group = [
                row for row in raw_rows
                if row["backend"] == backend and
                row["scene"] == scene and
                row["mode"] == mode
            ]
            row_summary = {
                "backend": backend,
                "scene": scene,
                "mode": mode if scene == "multi_root" else "flat_baseline",
                "runs": len(group),
            }
            for field in FIELDS:
                values = [float(item[field]) for item in group]
                row_summary[f"{field}_median"] = statistics.median(values)
                row_summary[f"{field}_mean"] = statistics.mean(values)
                row_summary[f"{field}_std"] = (
                    statistics.stdev(values) if len(values) > 1 else 0.0
                )
                row_summary[f"{field}_min"] = min(values)
                row_summary[f"{field}_max"] = max(values)
            summary_rows.append(row_summary)

    for row in summary_rows:
        baseline = next(
            item for item in summary_rows
            if item["backend"] == row["backend"] and
            item["scene"] == "one_root"
        )
        row["e2e_vs_one_root"] = (
            row["e2e_ms_median"] / baseline["e2e_ms_median"]
        )
        row["shaded_delta_pct"] = 100 * (
            row["shaded_median"] / baseline["shaded_median"] - 1
        )

    summary_path = args.out_dir / "summary_stats_multiroot.csv"
    with summary_path.open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=summary_rows[0].keys())
        writer.writeheader()
        writer.writerows(summary_rows)

    top_summary = ROOT / "out" / (
        f"summary_bench_multiroot_median_{timestamp}.csv"
    )
    top_summary.parent.mkdir(parents=True, exist_ok=True)
    with top_summary.open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=summary_rows[0].keys())
        writer.writeheader()
        writer.writerows(summary_rows)

    print(f"Raw and summary CSV: {args.out_dir}")

    experiment3_rows: list[dict[str, str]] = []
    for scene, mode, one_edge, multi_edge in itertools.product(
        ("multi_root", "one_root"),
        ("multiroot_fast", "multiroot_robust"),
        ("on_the_fly", "pre_calc"),
        ("on_the_fly", "pre_calc"),
    ):
        name = f"experiment3_{scene}_{mode}_{one_edge}_{multi_edge}"
        experiment3_rows.extend(run_case(
            args, "simd", name, mode, scene,
            flat_scale=flat_scale if scene == "one_root" else 1.0,
            one_root_edge_mode=one_edge,
            multi_root_edge_mode=multi_edge,
        ))

    with (args.out_dir / "experiment3_raw.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=experiment3_rows[0].keys())
        writer.writeheader()
        writer.writerows(experiment3_rows)

    grouped = {}
    for row in experiment3_rows:
        key = (row["scene"], row["mode"], row["one_root_edge_mode"],
               row["multi_root_edge_mode"])
        grouped.setdefault(key, []).append(row)
    experiment3_summary = []
    for key, rows in grouped.items():
        item = dict(zip(("scene", "mode", "one_root_edge_mode",
                         "multi_root_edge_mode"), key))
        item["runs"] = len(rows)
        for field in FIELDS:
            values = [float(row[field]) for row in rows]
            item[f"{field}_median"] = statistics.median(values)
            item[f"{field}_min"] = min(values)
            item[f"{field}_max"] = max(values)
        experiment3_summary.append(item)
    for item in experiment3_summary:
        reference = next(row for row in experiment3_summary if
            row["scene"] == item["scene"] and
            row["mode"] == item["mode"] and
            row["one_root_edge_mode"] == (
                "on_the_fly" if item["scene"] == "one_root"
                else item["one_root_edge_mode"]
            ) and
            row["multi_root_edge_mode"] == (
                "on_the_fly" if item["scene"] == "multi_root"
                else item["multi_root_edge_mode"]
            ))
        for field in ("prepare_ms", "raster_ms", "e2e_ms"):
            item[f"{field}_speedup"] = (
                reference[f"{field}_median"] / item[f"{field}_median"]
            )
        item["shaded_delta"] = (
            item["shaded_median"] - reference["shaded_median"]
        )
    with (args.out_dir / "experiment3_summary.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=experiment3_summary[0].keys())
        writer.writeheader()
        writer.writerows(experiment3_summary)

    crossover_rows: list[dict[str, str]] = []
    for scene, edge_mode, sub_sample in itertools.product(
        ("multi_root", "one_root"),
        ("on_the_fly", "pre_calc"),
        (1, 2, 4),
    ):
        name = f"experiment3_crossover_{scene}_{edge_mode}_{sub_sample}x"
        crossover_rows.extend(run_case(
            args, "simd", name, "multiroot_fast", scene,
            flat_scale=flat_scale if scene == "one_root" else 1.0,
            one_root_edge_mode=edge_mode,
            multi_root_edge_mode=edge_mode,
            sub_sample=sub_sample,
        ))
    buffer_mode_rows: list[dict[str, str]] = []
    for scene, mode, buff_mode in itertools.product(
        ("multi_root", "one_root"),
        ("multiroot_fast", "multiroot_robust"),
        ("tile_local", "global_subpx_full", "global_subpx_stripe"),
    ):
        name = f"buffer_mode_{scene}_{mode}_{buff_mode}"
        buffer_mode_rows.extend(run_case(
            args, "simd", name, mode, scene,
            flat_scale=flat_scale if scene == "one_root" else 1.0,
            buffer_mode=buff_mode,
        ))
    with (args.out_dir / "buffer_mode_raw.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=buffer_mode_rows[0].keys())
        writer.writeheader()
        writer.writerows(buffer_mode_rows)

    buff_grouped = {}
    for row in buffer_mode_rows:
        key = (row["scene"], row["mode"], row["buffer_mode"])
        buff_grouped.setdefault(key, []).append(row)
    buff_summary = []
    for key, rows in buff_grouped.items():
        item = dict(zip(("scene", "mode", "buffer_mode"), key))
        item["runs"] = len(rows)
        for field in FIELDS:
            values = [float(row[field]) for row in rows]
            item[f"{field}_median"] = statistics.median(values)
            item[f"{field}_min"] = min(values)
            item[f"{field}_max"] = max(values)
        buff_summary.append(item)
    for item in buff_summary:
        reference = next(row for row in buff_summary if
            row["scene"] == item["scene"] and
            row["mode"] == item["mode"] and
            row["buffer_mode"] == "tile_local"
        )
        for field in ("geometry_ms", "raster_ms", "e2e_ms"):
            item[f"{field}_vs_tile_local"] = (
                item[f"{field}_median"] / reference[f"{field}_median"]
            )
    with (args.out_dir / "buffer_mode_summary.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=buff_summary[0].keys())
        writer.writeheader()
        writer.writerows(buff_summary)


if __name__ == "__main__":
    main()

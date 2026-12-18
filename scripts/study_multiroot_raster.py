#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compare multi-root render policies, edge preparation, buffers and scene sizes."""

from __future__ import annotations

from benchmark_runner import run_command

from bench_common import native_exe, repo_root
from benchmark_catalog import binary_name as catalog_binary_name

import argparse
from copy import copy
import csv
import datetime as dt
import math
import itertools
import pathlib
import statistics


ROOT = repo_root()
# Default workload. Synthetic scenes place four element types over a sensor grid.
DEFAULT_OUT_ROOT = pathlib.Path("out/bench_stats_multiroot_raster")
DEFAULT_ELEMENTS_PER_TYPE = 24
DEFAULT_WIDTH = 512
DEFAULT_HEIGHT = 512
DEFAULT_SUB_SAMPLE = 4
DEFAULT_RUNS = 30
DEFAULT_WARMUP = 1
DEFAULT_THREADS = 1
DEFAULT_SHADER = "checker"
DEFAULT_BUFFER_MODE = "tile_local"
DEFAULT_EDGE_MODE = "on_the_fly"
DEFAULT_FLAT_SCALE = 1.0

TYPICAL_ELEMENTS_PER_TYPE = 250
TYPICAL_WIDTH = 1024
TYPICAL_HEIGHT = 1024
TYPICAL_SUB_SAMPLE = 2
QUICK_RUNS = 1
QUICK_WARMUP = 0

# The default study sweeps scene density. The policy, edge and buffer
# experiments use a flat control calibrated to match folded-scene shading work.
DEFAULT_POLICY_COMPARISON = False
DEFAULT_EDGE_PREPARATION = False
DEFAULT_EDGE_CROSSOVER = False
DEFAULT_BUFFER_COMPARISON = False
DEFAULT_SCENE_SIZES = True
DEFAULT_SHADING_STUDY = False
BACKEND = "simd"
SCENES = ("multi_root", "one_root")
FOLDED_SCENE = "multi_root"
FLAT_SCENE = "one_root"
REFERENCE_MODE = "multiroot_fast"
POLICY_MODES = (REFERENCE_MODE, "multiroot_robust")
CALIBRATION_ATTEMPTS = 10
CALIBRATION_REL_TOL = 0.005
CALIBRATION_SAMPLE_TOL = 16

EDGE_PREPARATION_SCENES = SCENES
EDGE_PREPARATION_MODES = POLICY_MODES
ONE_ROOT_EDGE_MODES = (DEFAULT_EDGE_MODE, "pre_calc")
MULTI_ROOT_EDGE_MODES = (DEFAULT_EDGE_MODE, "pre_calc")

EDGE_CROSSOVER_SCENES = SCENES
EDGE_CROSSOVER_MODE = REFERENCE_MODE
EDGE_CROSSOVER_MODES = (DEFAULT_EDGE_MODE, "pre_calc")
EDGE_CROSSOVER_SUB_SAMPLES = (1, 2, 4)

BUFFER_COMPARISON_SCENES = SCENES
BUFFER_COMPARISON_MODES = POLICY_MODES
BUFFER_MODES = (DEFAULT_BUFFER_MODE, "global_subpx_full", "global_subpx_stripe")

SHADING_MODES_BY_SCENE = {FOLDED_SCENE: POLICY_MODES, FLAT_SCENE: (REFERENCE_MODE,)}
SHADING_SHADERS = ("checker", "nodal", "texture", "pipe")
SHADING_BUFFER_MODES = BUFFER_MODES

# Multiply by four for the total mixed-scene element count.
SCENE_SIZE_ELEMENTS_PER_TYPE = (24, 240, 2400)
SCENE_SIZE_BASELINE = (FLAT_SCENE, "singleroot")
SCENE_SIZE_CASES = (
    SCENE_SIZE_BASELINE,
    (FOLDED_SCENE, "multiroot_fast"),
    (FOLDED_SCENE, "multiroot_robust"),
)
SCENE_SIZE_SUMMARY_FIELDS = ("geometry_ms", "prepare_ms", "raster_ms", "e2e_ms", "shaded")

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
        default=DEFAULT_OUT_ROOT,
    )
    parser.add_argument("--elements-per-type", type=int, default=DEFAULT_ELEMENTS_PER_TYPE)
    parser.add_argument("--width", type=int, default=DEFAULT_WIDTH)
    parser.add_argument("--height", type=int, default=DEFAULT_HEIGHT)
    parser.add_argument("--sub-sample", type=int, default=DEFAULT_SUB_SAMPLE)
    parser.add_argument(
        "--typical",
        action="store_true",
        help="Use 1000 elements, 1024x1024, 2x2 subsampling",
    )
    parser.add_argument("--runs", type=int, default=DEFAULT_RUNS)
    parser.add_argument("--warmup", type=int, default=DEFAULT_WARMUP)
    parser.add_argument("--threads", type=int, default=DEFAULT_THREADS)
    parser.add_argument(
        "--quick",
        action="store_true",
        help="One short run of each mode",
    )
    for flag, default, help_text in (
        ("--policy-comparison", DEFAULT_POLICY_COMPARISON, "Compare policies against the matched flat control"),
        ("--edge-preparation", DEFAULT_EDGE_PREPARATION, "Sweep one-root and multi-root edge preparation"),
        ("--edge-crossover", DEFAULT_EDGE_CROSSOVER, "Sweep edge preparation across subsampling levels"),
        ("--buffer-comparison", DEFAULT_BUFFER_COMPARISON, "Compare buffer layouts"),
        ("--scene-sizes", DEFAULT_SCENE_SIZES, "Sweep grid density at fixed sensor size"),
        ("--shading-study", DEFAULT_SHADING_STUDY, "Run the shader and buffer matrix instead of the standard study"),
    ):
        parser.add_argument(flag, action=argparse.BooleanOptionalAction, default=default, help=help_text)
    parser.add_argument(
        "--scene-size-elements-per-type", nargs="+", type=int, default=SCENE_SIZE_ELEMENTS_PER_TYPE,
        help="Element counts per type for the scene-size sweep",
    )
    parser.add_argument("--binary", type=pathlib.Path, help="Use a preserved benchmark binary")
    args = parser.parse_args()
    if any(count < 1 for count in args.scene_size_elements_per_type):
        parser.error("--scene-size-elements-per-type requires positive counts")
    if args.typical:
        args.elements_per_type = TYPICAL_ELEMENTS_PER_TYPE
        args.width = TYPICAL_WIDTH
        args.height = TYPICAL_HEIGHT
        args.sub_sample = TYPICAL_SUB_SAMPLE
    if args.quick:
        args.runs = QUICK_RUNS
        args.warmup = QUICK_WARMUP
    return args


def run_case(
    args: argparse.Namespace,
    name: str,
    mode: str,
    scene: str = FOLDED_SCENE,
    flat_scale: float = DEFAULT_FLAT_SCALE,
    runs: int | None = None,
    warmup: int | None = None,
    one_root_edge_mode: str = DEFAULT_EDGE_MODE,
    multi_root_edge_mode: str = DEFAULT_EDGE_MODE,
    buffer_mode: str = DEFAULT_BUFFER_MODE,
    sub_sample: int | None = None,
    shader: str = DEFAULT_SHADER,
) -> list[dict[str, str]]:
    if args.binary is not None:
        exe = args.binary.resolve()
    else:
        exe = native_exe(ROOT / "bin" / catalog_binary_name("multiroot_raster"))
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
    raw_csv = case_dir / "raw_stats_multiroot_raster.csv"
    if args.binary is not None and not raw_csv.is_file():
        raw_csv = case_dir / "raw_stats_multiroot.csv"
    with raw_csv.open(newline="") as file:
        return [
            {"backend": BACKEND, **row} for row in csv.DictReader(file)
        ]


def match_flat_shading(args: argparse.Namespace, target: int) -> float:
    """Match aggregate shaded subpixels outside timed baseline runs."""
    scale = DEFAULT_FLAT_SCALE
    best_scale = scale
    best_error = float("inf")
    tolerance = max(CALIBRATION_REL_TOL, CALIBRATION_SAMPLE_TOL / target)
    for attempt in range(CALIBRATION_ATTEMPTS):
        rows = run_case(
            args,
            f"calibrate_flat_{attempt}",
            mode=REFERENCE_MODE,
            scene=FLAT_SCENE,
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
        SHADING_MODES_BY_SCENE, SHADING_SHADERS, SHADING_BUFFER_MODES,
    ):
        for mode in SHADING_MODES_BY_SCENE[scene]:
            name = f"{scene}_{shader}_{buffer_mode}_{mode}"
            samples = run_case(args, name, mode, scene,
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


def calibrate_policy_comparison(args: argparse.Namespace) -> tuple[list[dict[str, str]], float]:
    modes = (REFERENCE_MODE, *POLICY_MODES) if args.policy_comparison else (REFERENCE_MODE,)
    raw_rows = []
    for mode in dict.fromkeys(modes):
        raw_rows.extend(run_case(args, f"{BACKEND}_{mode}", mode, FOLDED_SCENE))

    reference = next(row for row in raw_rows if row["mode"] == REFERENCE_MODE)
    target_shaded = int(reference["shaded"])
    if target_shaded == 0:
        raise RuntimeError("Multi-root reference shaded no samples")
    return raw_rows, match_flat_shading(args, target_shaded)


def run_policy_comparison(args: argparse.Namespace, raw_rows: list[dict[str, str]], flat_scale: float) -> None:
    raw_rows.extend(run_case(
        args, f"{BACKEND}_one_root_baseline", REFERENCE_MODE, FLAT_SCENE,
        flat_scale=flat_scale,
    ))

    with (args.out_dir / "raw_stats_multiroot_raster.csv").open(
        "w", newline=""
    ) as file:
        writer = csv.DictWriter(file, fieldnames=raw_rows[0].keys())
        writer.writeheader()
        writer.writerows(raw_rows)

    summary_rows = []
    cases = [(FOLDED_SCENE, mode) for mode in dict.fromkeys((REFERENCE_MODE, *POLICY_MODES))]
    cases.append((FLAT_SCENE, REFERENCE_MODE))
    for scene, mode in cases:
        group = [
            row for row in raw_rows
            if row["scene"] == scene and
            row["mode"] == mode
        ]
        row_summary = {
            "backend": BACKEND,
            "scene": scene,
            "mode": mode if scene == FOLDED_SCENE else "flat_baseline",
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


    baseline = summary_rows[-1]
    for row in summary_rows:
        row["e2e_vs_one_root"] = (
            row["e2e_ms_median"] / baseline["e2e_ms_median"]
        )
        row["shaded_delta_pct"] = 100 * (
            row["shaded_median"] / baseline["shaded_median"] - 1
        )

    summary_path = args.out_dir / "summary_stats_multiroot_raster.csv"
    with summary_path.open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=summary_rows[0].keys())
        writer.writeheader()
        writer.writerows(summary_rows)

    top_summary = ROOT / "out" / (
        f"summary_bench_multiroot_raster_median_{args.out_dir.name}.csv"
    )
    top_summary.parent.mkdir(parents=True, exist_ok=True)
    with top_summary.open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=summary_rows[0].keys())
        writer.writeheader()
        writer.writerows(summary_rows)

    print(f"Raw and summary CSV: {args.out_dir}")


def run_edge_preparation(args: argparse.Namespace, flat_scale: float) -> None:
    experiment3_rows: list[dict[str, str]] = []
    for scene, mode, one_edge, multi_edge in itertools.product(
        EDGE_PREPARATION_SCENES, EDGE_PREPARATION_MODES,
        ONE_ROOT_EDGE_MODES, MULTI_ROOT_EDGE_MODES,
    ):
        name = f"experiment3_{scene}_{mode}_{one_edge}_{multi_edge}"
        experiment3_rows.extend(run_case(
            args, name, mode, scene,
            flat_scale=flat_scale if scene == FLAT_SCENE else DEFAULT_FLAT_SCALE,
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
        reference = next((row for row in experiment3_summary if
            row["scene"] == item["scene"] and
            row["mode"] == item["mode"] and
            row["one_root_edge_mode"] == (
                DEFAULT_EDGE_MODE if item["scene"] == FLAT_SCENE
                else item["one_root_edge_mode"]
            ) and
            row["multi_root_edge_mode"] == (
                DEFAULT_EDGE_MODE if item["scene"] == FOLDED_SCENE
                else item["multi_root_edge_mode"]
            )), None)
        for field in ("prepare_ms", "raster_ms", "e2e_ms"):
            item[f"{field}_speedup"] = (
                reference[f"{field}_median"] / item[f"{field}_median"] if reference else None
            )
        item["shaded_delta"] = (
            item["shaded_median"] - reference["shaded_median"] if reference else None
        )
    with (args.out_dir / "experiment3_summary.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=experiment3_summary[0].keys())
        writer.writeheader()
        writer.writerows(experiment3_summary)


def run_edge_crossover(args: argparse.Namespace, flat_scale: float) -> None:
    crossover_rows: list[dict[str, str]] = []
    for scene, edge_mode, sub_sample in itertools.product(
        EDGE_CROSSOVER_SCENES, EDGE_CROSSOVER_MODES, EDGE_CROSSOVER_SUB_SAMPLES,
    ):
        name = f"experiment3_crossover_{scene}_{edge_mode}_{sub_sample}x"
        crossover_rows.extend(run_case(
            args, name, EDGE_CROSSOVER_MODE, scene,
            flat_scale=flat_scale if scene == FLAT_SCENE else DEFAULT_FLAT_SCALE,
            one_root_edge_mode=edge_mode,
            multi_root_edge_mode=edge_mode,
            sub_sample=sub_sample,
        ))
    with (args.out_dir / "experiment3_crossover_raw.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=crossover_rows[0].keys())
        writer.writeheader()
        writer.writerows(crossover_rows)


def run_buffer_comparison(args: argparse.Namespace, flat_scale: float) -> None:
    buffer_mode_rows: list[dict[str, str]] = []
    for scene, mode, buff_mode in itertools.product(
        BUFFER_COMPARISON_SCENES, BUFFER_COMPARISON_MODES, BUFFER_MODES,
    ):
        name = f"buffer_mode_{scene}_{mode}_{buff_mode}"
        buffer_mode_rows.extend(run_case(
            args, name, mode, scene,
            flat_scale=flat_scale if scene == FLAT_SCENE else DEFAULT_FLAT_SCALE,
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
        reference = next((row for row in buff_summary if
            row["scene"] == item["scene"] and
            row["mode"] == item["mode"] and
            row["buffer_mode"] == DEFAULT_BUFFER_MODE
        ), None)
        for field in ("geometry_ms", "raster_ms", "e2e_ms"):
            item[f"{field}_vs_tile_local"] = (
                item[f"{field}_median"] / reference[f"{field}_median"] if reference else None
            )
    with (args.out_dir / "buffer_mode_summary.csv").open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=buff_summary[0].keys())
        writer.writeheader()
        writer.writerows(buff_summary)


def run_scene_sizes(args: argparse.Namespace) -> None:
    rows = []
    summary = []
    case_args = copy(args)
    for count in args.scene_size_elements_per_type:
        case_args.elements_per_type = count
        comparisons = {}
        for scene, mode in SCENE_SIZE_CASES:
            name = f"scene_sizes_{count * 4}_{scene}_{mode}"
            samples = run_case(case_args, name, mode, scene)
            rows.extend(samples)
            comparisons[scene, mode] = {
                f"{field}_median": statistics.median(float(row[field]) for row in samples)
                for field in SCENE_SIZE_SUMMARY_FIELDS
            }
        baseline_ms = comparisons[SCENE_SIZE_BASELINE]["e2e_ms_median"]
        for (scene, mode), medians in comparisons.items():
            e2e_ms = medians["e2e_ms_median"]
            ratio = e2e_ms / baseline_ms
            summary.append({
                "elements": count * 4, "scene": scene, "mode": mode,
                **medians, "e2e_vs_single_root": ratio,
            })
            print(f"  {count * 4:>5}  {scene:<10}  {mode:<17}  {e2e_ms:8.3f} ms  {ratio:6.2f}x")

    for filename, records in (("scene_sizes_raw.csv", rows), ("scene_sizes_summary.csv", summary)):
        with (args.out_dir / filename).open("w", newline="") as file:
            writer = csv.DictWriter(file, fieldnames=records[0].keys())
            writer.writeheader()
            writer.writerows(records)
    print(f"Scene size timing comparison: {args.out_dir / 'scene_sizes_summary.csv'}")


def main() -> None:
    args = parse_args()
    timestamp = dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    args.out_dir = args.out_root / timestamp
    args.out_dir.mkdir(parents=True, exist_ok=True)
    if args.shading_study:
        run_shading_study(args)
        return

    if args.policy_comparison or args.edge_preparation or args.edge_crossover or args.buffer_comparison:
        raw_rows, flat_scale = calibrate_policy_comparison(args)
        if args.policy_comparison:
            run_policy_comparison(args, raw_rows, flat_scale)
        if args.edge_preparation:
            run_edge_preparation(args, flat_scale)
        if args.edge_crossover:
            run_edge_crossover(args, flat_scale)
        if args.buffer_comparison:
            run_buffer_comparison(args, flat_scale)
    if args.scene_sizes:
        run_scene_sizes(args)


if __name__ == "__main__":
    main()

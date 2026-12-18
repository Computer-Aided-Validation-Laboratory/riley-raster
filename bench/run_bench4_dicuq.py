#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 4: DIC UQ multi-threading scaling."""
from __future__ import annotations

import pathlib

from _bench_util import (
    ROOT,
    execute_case,
    make_common_parser,
    read_bin_version,
)
from bench_common import command_path
from paper_run_common import (
    PAPER_BENCH_DIRS,
    dicuq_dataset,
    new_run,
    require_bench_binaries,
    write_version,
)
from study_dicuq import (
    EXPERIMENT_8_DISTORT_MODES,
    EXPERIMENT_8_DISTORT_SUBPX_MAPS,
    EXPERIMENT_8_SAVE_STRATEGIES,
    make_case,
    unique_cases,
    workers_per_group,
)


def resolve_thread_list(
    threads_arg: str | None,
    max_threads: int | None,
) -> list[int]:
    if threads_arg is not None:
        values = [
            int(tok.strip())
            for tok in threads_arg.split(",")
            if tok.strip()
        ]
        if not values or any(v < 1 for v in values):
            raise ValueError("--threads must contain positive integers")
        return sorted(set(values))
    cap = max_threads if max_threads is not None else 64
    if cap < 1:
        raise ValueError("--max-threads must be positive")
    values = []
    cur = 1
    while cur <= cap:
        values.append(cur)
        cur *= 2
    if cap not in values:
        values.append(cap)
    return values


def build_dicuq_cases(
    thread_list: list[int],
    distort_modes: tuple[str, ...] | None = None,
) -> list[dict[str, object]]:
    modes = (
        distort_modes
        if distort_modes is not None
        else tuple(EXPERIMENT_8_DISTORT_MODES)
    )
    cases: list[dict[str, object]] = []
    for distort in modes:
        subpx_maps = (
            ["per_tile"]
            if distort == "none"
            else list(EXPERIMENT_8_DISTORT_SUBPX_MAPS)
        )
        for subpx_map in subpx_maps:
            for total_threads in thread_list:
                group_counts = [1] if total_threads == 1 else [1, total_threads]
                for group_count in group_counts:
                    group_workers = workers_per_group(
                        total_threads, group_count
                    )
                    for save_strategy in EXPERIMENT_8_SAVE_STRATEGIES:
                        cases.append(
                            make_case(
                                experiment="experiment_8_paper",
                                total_threads=total_threads,
                                render_group_count=group_count,
                                render_mode="offline",
                                frame_batch_size_per_group=group_workers,
                                max_geom_jobs_in_flight_per_group=group_workers,
                                max_geom_workers_per_job=1,
                                geom_scheduling_mode="spread",
                                max_raster_workers_per_job=group_workers,
                                save_strategy=save_strategy,
                                distort=distort,
                                subpixel_center_map=subpx_map,
                            )
                        )
    return unique_cases(cases)


def run_dicuq_bench(
    description: str,
    distort_modes: tuple[str, ...] | None = None,
    run_tag: str = "bench4_dicuq",
) -> int:
    parser = make_common_parser(description)
    parser.add_argument(
        "--dicuq-data",
        type=pathlib.Path,
        default=None,
        help="Path to Riley FE CSV dataset for Benchmark 4.",
    )
    parser.add_argument(
        "--max-threads",
        type=int,
        default=None,
        help="Run power-of-2 thread counts up to this cap (default: 64).",
    )
    parser.add_argument(
        "--threads",
        type=str,
        default=None,
        help="Explicit comma-separated thread counts (e.g. 1,2,4,8,16,32,64).",
    )
    args = parser.parse_args()
    runs = args.runs if args.runs is not None else (1 if args.smoke else 25)
    if runs < 1:
        parser.error("--runs must be positive")
    try:
        thread_list = resolve_thread_list(args.threads, args.max_threads)
    except ValueError as err:
        parser.error(str(err))

    bin_dir = args.bin_dir.resolve()
    binaries = require_bench_binaries((4,), bin_dir)
    version = read_bin_version(bin_dir)
    try:
        dataset = dicuq_dataset(args.dicuq_data, args.smoke)
    except FileNotFoundError as err:
        parser.error(str(err))

    profile = "smoke" if args.smoke else "paper"
    dir_name = PAPER_BENCH_DIRS["bench_dicuq"]
    run_root = new_run(
        args.out_dir,
        run_tag,
        args.smoke,
        prefix=ROOT / "out" / f"{run_tag}_{profile}",
    )
    dicuq_dir = run_root / dir_name
    image_dir = dicuq_dir / "images"
    pixels = ["--pixels-x", "64", "--pixels-y", "40"] if args.smoke else []

    seen: set[tuple[str, str]] = set()
    cases = build_dicuq_cases(thread_list, distort_modes=distort_modes)
    print(
        f"Thread counts: {thread_list} ({len(cases)} configs, {runs} runs)",
        flush=True,
    )
    for case in cases:
        options = list(case["args"])
        options[options.index("--sample-mode") + 1] = "direct"
        if args.smoke:
            threads = options[options.index("--total-threads") + 1]
            save = options[options.index("--save-strategy") + 1]
            key = (threads, save)
            if int(threads) > 2 or key in seen:
                continue
            seen.add(key)
        case_dir = dicuq_dir / str(case["experiment"]) / str(case["case_name"])
        execute_case(
            run_root,
            case_dir,
            binaries["dicuq", "on"],
            runs,
            [
                *options,
                "--data-dir",
                command_path(dataset),
                *pixels,
                "--image-out-dir",
                command_path(image_dir),
            ],
            version,
        )

    write_version(image_dir, version)
    write_version(run_root, version)
    print(f"Completed {run_tag}. Output: {run_root}", flush=True)
    return 0


def main() -> int:
    return run_dicuq_bench(description=__doc__ or "")


if __name__ == "__main__":
    raise SystemExit(main())

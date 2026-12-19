# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Run the v5 workload matrix and report only work or material timing changes."""

import argparse
import csv
import statistics
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "out/multiroot_v5_baseline/benchmark"
COUNTERS = (
    "visible", "shaded", "solver_calls", "solver_iters", "solver_diverged",
    "hull_checks", "hull_passes", "multiroot_admitted", "multiroot_attempts",
    "multiroot_lane_slots", "certified_early",
)
TIMES = ("prepare_ms", "geometry_ms", "raster_ms", "e2e_ms")
MAX_CSV_BYTES = 128 * 1024
MIN_TIMING_DELTA_MS = 0.025


def read_rows(path):
    if path.stat().st_size > MAX_CSV_BYTES:
        raise ValueError(f"Refusing to parse {path} ({path.stat().st_size:,} bytes)")
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def run_block(binary, dest, scene, element, count, mode, args):
    dest.mkdir(parents=True)
    command = [
        "taskset", "-c", str(args.cpu), str(binary), "--scene", scene,
        "--element-type", element, "--elements-per-type", str(count // 4),
        "--mode", mode, "--runs", str(args.runs), "--warmup", str(args.warmup),
        "--threads", "1", "--width", "512", "--height", "512", "--sub-sample", "4",
        "--out-dir", str(dest),
    ]
    with (dest / "run.log").open("w") as log:
        result = subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        raise ValueError(f"Benchmark failed. See {dest / 'run.log'}")
    raw = dest / "raw_stats_multiroot_raster.csv"
    rows = read_rows(raw if raw.is_file() else dest / "raw_stats_multiroot.csv")
    if len(rows) != args.runs or any(row["multi_root_edge_mode"] != "pre_calc" for row in rows):
        raise ValueError(f"Unexpected benchmark samples in {dest}")
    return rows


def configuration_name(case):
    return "-".join(case[key] for key in ("scene", "element", "elements", "mode"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--cpu", type=int, default=4)
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--warmup", type=int, default=5)
    parser.add_argument("--timing-percent", type=float, default=5,
                        help="Flag changes above this percentage and 0.025 ms in both paired blocks")
    parser.add_argument("--configuration", action="append", default=[],
                        help="Limit a confirmation run to a reported configuration name")
    parser.add_argument("--reference", type=Path, action="append", default=[],
                        help="Additional paired reference binary, for example step 4")
    args = parser.parse_args()
    if args.runs < 1 or args.warmup < 0 or args.timing_percent <= 0:
        parser.error("runs and timing threshold must be positive and warmup nonnegative")
    cases = read_rows(BASELINE / "summary.csv")
    if args.configuration:
        selected = set(args.configuration)
        cases = [case for case in cases if configuration_name(case) in selected]
        if len(cases) != len(selected):
            parser.error("unknown benchmark configuration")

    output = args.output.resolve()
    output.mkdir(parents=True)
    binaries = {
        "v5": BASELINE / "install/bin/bench_multiroot_f64_simd",
        **{f"reference{i}": path.resolve(strict=True) for i, path in enumerate(args.reference, 1)},
        "candidate": args.binary.resolve(strict=True),
    }
    flagged = []
    regression = False
    with (output / "summary.csv").open("x", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(("configuration", "reference", "metric", "block0_pct", "block1_pct"))
        for case in cases:
            scene, element, mode = (case[key] for key in ("scene", "element", "mode"))
            elements = int(case["elements"])
            count = 96 if scene.startswith("sphere") else elements
            name = configuration_name(case)
            samples = {label: [] for label in binaries}
            for block, labels in enumerate((list(binaries), list(reversed(binaries)))):
                for label in labels:
                    samples[label].append(run_block(
                        binaries[label], output / name / f"{block}-{label}",
                        scene, element, count, mode, args,
                    ))
            changed = [
                key for key in COUNTERS
                if any(int(row[key]) != int(float(case[key]))
                       for block in samples["candidate"] for row in block)
            ]
            if changed:
                regression = True
                flagged.append(f"{name}: changed v5 work counters {', '.join(changed)}")
            for label in binaries:
                if label == "candidate":
                    continue
                for metric in TIMES:
                    deltas = []
                    thresholds = []
                    for before, after in zip(samples[label], samples["candidate"], strict=True):
                        ref = statistics.median(float(row[metric]) for row in before)
                        new = statistics.median(float(row[metric]) for row in after)
                        deltas.append(100 * (new / ref - 1))
                        thresholds.append(max(args.timing_percent, 100 * MIN_TIMING_DELTA_MS / ref))
                    writer.writerow((name, label, metric, *deltas))
                    if label != "v5":
                        continue
                    slower = all(delta >= threshold for delta, threshold in zip(deltas, thresholds, strict=True))
                    faster = all(delta <= -threshold for delta, threshold in zip(deltas, thresholds, strict=True))
                    if slower or faster:
                        flagged.append(f"{name}: {metric} vs {label} {deltas[0]:+.1f}% / {deltas[1]:+.1f}%")
                    regression |= slower
            stream.flush()
    if flagged:
        print(f"Benchmark: {len(flagged)} differences across {len(cases)} configurations.")
        print("\n".join(flagged[:12]))
        if len(flagged) > 12:
            print(f"{len(flagged) - 12} more differences. See {output / 'summary.csv'}.")
    else:
        print(f"Benchmark: {len(cases)} configurations match v5 within the reporting threshold.")
    (output / "differences.txt").write_text("\n".join(flagged) + "\n" if flagged else "")
    return int(regression)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        raise SystemExit(f"Benchmark: {error}") from None

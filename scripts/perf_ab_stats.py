#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Paired Wilcoxon signed-rank A/B statistics for Riley benchmark outputs."""
import argparse
import csv
import math
import re
import sys
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
import numpy as np
from scipy import stats


RUN_FILE_RE = re.compile(r"^bench_run(\d+)\.csv$")
CASE_SUBSAMPLE_RE = re.compile(r"_(ss\d+)_")
CASE_DIST_RE = re.compile(r"_(dist-(?:on|off))_")
CASE_PSF_RE = re.compile(r"_(psf-(?:on|off))_")
CASE_SIZE_RE = re.compile(r"_(1e\d+)_")
CASE_SHADER_RE = re.compile(
    r"_(catmull_rom_direct|speckle_disk_4px)$"
)

DEFAULT_METRICS = (
    "Raster Time [ms]",
    "Frame Time [ms]",
    "Elem Loop Time [ms]",
    "Cam Inv Time [ms]",
    "Resolve Time [ms]",
)


class EVerdict(Enum):
    FASTER = "FASTER"
    SLOWER = "SLOWER"
    NEUTRAL = "NS"


class EGroupBy(Enum):
    ALL = "all"
    SUBSAMPLE = "ss"
    ELEMENT = "element"
    SIZE = "size"
    DISTORT = "dist"
    PSF = "psf"
    SHADER = "shader"


class ESubset(Enum):
    AUTO = "auto"
    CAM = "cam"
    RASTER = "raster"


@dataclass(slots=True)
class CaseMeta:
    case: str
    element: str
    size: str
    subsample: str
    distort: str
    psf: str
    shader: str


@dataclass(slots=True)
class WilcoxonSummary:
    label: str
    n_pairs: int
    sum_a: float
    sum_b: float
    med_a: float
    med_b: float
    med_speedup: float
    geo_speedup: float
    sum_speedup: float
    pct_change: float
    statistic: float
    p_two_sided: float
    p_faster: float
    verdict: EVerdict
    n_case_faster: int
    n_case_slower: int
    n_case_neutral: int


def is_higher_better(metric: str) -> bool:
    return "[MPx/s]" in metric or "[MElem/s]" in metric


def discover_run_files(bench_dir: Path) -> list[Path]:
    matched: list[tuple[int, Path]] = []
    for path in bench_dir.iterdir():
        if not path.is_file():
            continue
        match = RUN_FILE_RE.match(path.name)
        if match is not None:
            matched.append((int(match.group(1)), path))
    matched.sort(key=lambda item: item[0])
    return [path for _, path in matched]


def parse_case_meta(case: str, element: str) -> CaseMeta:
    ss_m = CASE_SUBSAMPLE_RE.search(case)
    dist_m = CASE_DIST_RE.search(case)
    psf_m = CASE_PSF_RE.search(case)
    size_m = CASE_SIZE_RE.search(case)
    shader_m = CASE_SHADER_RE.search(case)
    return CaseMeta(
        case=case,
        element=element,
        size=size_m.group(1) if size_m is not None else "unknown",
        subsample=ss_m.group(1) if ss_m is not None else "unknown",
        distort=dist_m.group(1) if dist_m is not None else "unknown",
        psf=psf_m.group(1) if psf_m is not None else "unknown",
        shader=shader_m.group(1) if shader_m is not None else "unknown",
    )


def matches_subset(meta: CaseMeta, subset: ESubset) -> bool:
    if subset is ESubset.AUTO:
        return True
    if subset is ESubset.CAM:
        return meta.distort == "dist-on" and meta.psf == "psf-on"
    return meta.distort == "dist-off" and meta.psf == "psf-off"


def load_run_table(
    bench_dir: Path,
    metric: str,
) -> tuple[dict[str, list[float]], dict[str, CaseMeta]]:
    if not bench_dir.is_dir():
        raise FileNotFoundError(f"Benchmark directory not found: {bench_dir}")
    run_files = discover_run_files(bench_dir)
    if not run_files:
        raise FileNotFoundError(
            f"No bench_run*.csv files found in {bench_dir}"
        )

    values: dict[str, list[float]] = {}
    metas: dict[str, CaseMeta] = {}
    for run_path in run_files:
        with run_path.open(newline="", encoding="utf-8") as handle:
            reader = csv.DictReader(handle)
            if reader.fieldnames is None or metric not in reader.fieldnames:
                raise KeyError(
                    f"Metric '{metric}' not found in {run_path}"
                )
            for row in reader:
                case = row["Case"]
                val = float(row[metric])
                values.setdefault(case, []).append(val)
                if case not in metas:
                    metas[case] = parse_case_meta(case, row.get("Element", ""))
    return values, metas


def run_wilcoxon_pair(
    arr_a: np.ndarray,
    arr_b: np.ndarray,
    higher_better: bool,
    alpha: float,
) -> tuple[float, float, float, EVerdict]:
    # Improvement is positive when B beats A.
    diff = (arr_b - arr_a) if higher_better else (arr_a - arr_b)
    if np.all(diff == 0.0):
        return 0.0, 1.0, 1.0, EVerdict.NEUTRAL

    res_two = stats.wilcoxon(
        diff,
        zero_method="wilcox",
        alternative="two-sided",
    )
    res_gt = stats.wilcoxon(
        diff,
        zero_method="wilcox",
        alternative="greater",
    )
    stat_val = float(res_two.statistic)
    p_two = float(res_two.pvalue)
    p_faster = float(res_gt.pvalue)

    med_diff = float(np.median(diff))
    if p_two < alpha:
        verdict = EVerdict.FASTER if med_diff > 0.0 else EVerdict.SLOWER
    else:
        verdict = EVerdict.NEUTRAL
    return stat_val, p_two, p_faster, verdict


def compute_speedup_ratios(
    arr_a: np.ndarray,
    arr_b: np.ndarray,
    higher_better: bool,
) -> np.ndarray:
    if higher_better:
        return arr_b / arr_a
    return arr_a / arr_b


PerCaseRow = tuple[str, float, float, float, float, EVerdict]


def evaluate_group(
    label: str,
    cases: list[str],
    runs_a: dict[str, list[float]],
    runs_b: dict[str, list[float]],
    higher_better: bool,
    alpha: float,
) -> tuple[WilcoxonSummary, list[PerCaseRow]]:
    meds_a = np.array([float(np.median(runs_a[c])) for c in cases])
    meds_b = np.array([float(np.median(runs_b[c])) for c in cases])

    stat_val, p_two, p_faster, verdict = run_wilcoxon_pair(
        meds_a,
        meds_b,
        higher_better,
        alpha,
    )
    ratios = compute_speedup_ratios(meds_a, meds_b, higher_better)
    sum_a = float(np.sum(meds_a))
    sum_b = float(np.sum(meds_b))
    sum_speedup = (sum_b / sum_a) if higher_better else (sum_a / sum_b)
    pct_change = 100.0 * (sum_b - sum_a) / sum_a

    per_case_rows: list[
        tuple[str, float, float, float, float, EVerdict]
    ] = []
    n_faster = 0
    n_slower = 0
    n_neutral = 0
    for idx, case in enumerate(cases):
        va = np.array(runs_a[case], dtype=np.float64)
        vb = np.array(runs_b[case], dtype=np.float64)
        n_min = min(len(va), len(vb))
        _, cp_two, _, c_verdict = run_wilcoxon_pair(
            va[:n_min],
            vb[:n_min],
            higher_better,
            alpha,
        )
        if c_verdict is EVerdict.FASTER:
            n_faster += 1
        elif c_verdict is EVerdict.SLOWER:
            n_slower += 1
        else:
            n_neutral += 1
        per_case_rows.append(
            (
                case,
                float(meds_a[idx]),
                float(meds_b[idx]),
                float(ratios[idx]),
                cp_two,
                c_verdict,
            )
        )

    geo_speedup = float(math.exp(float(np.mean(np.log(ratios)))))
    summary = WilcoxonSummary(
        label=label,
        n_pairs=len(cases),
        sum_a=sum_a,
        sum_b=sum_b,
        med_a=float(np.median(meds_a)),
        med_b=float(np.median(meds_b)),
        med_speedup=float(np.median(ratios)),
        geo_speedup=geo_speedup,
        sum_speedup=sum_speedup,
        pct_change=pct_change,
        statistic=stat_val,
        p_two_sided=p_two,
        p_faster=p_faster,
        verdict=verdict,
        n_case_faster=n_faster,
        n_case_slower=n_slower,
        n_case_neutral=n_neutral,
    )
    return summary, per_case_rows


def group_key(meta: CaseMeta, mode: EGroupBy) -> str:
    if mode is EGroupBy.ALL:
        return "ALL"
    if mode is EGroupBy.SUBSAMPLE:
        return meta.subsample
    if mode is EGroupBy.ELEMENT:
        return meta.element
    if mode is EGroupBy.SIZE:
        return meta.size
    if mode is EGroupBy.DISTORT:
        return meta.distort
    if mode is EGroupBy.PSF:
        return meta.psf
    return meta.shader


def format_p(pval: float) -> str:
    if pval < 1.0e-4:
        return f"{pval:.2e}"
    return f"{pval:.4f}"


def print_summary_table(
    title: str,
    summaries: list[WilcoxonSummary],
) -> None:
    print(f"\n=== {title} ===")
    header = (
        f"{'Group':<15} {'N':>4} {'Sum A':>10} {'Sum B':>10} "
        f"{'SumSpd':>7} {'MedSpd':>7} {'GeoSpd':>7} {'Delta%':>8} "
        f"{'p(2s)':>9} {'F/N/S':>11} {'Verdict':>7}"
    )
    print(header)
    print("-" * len(header))
    for item in summaries:
        fns = (
            f"{item.n_case_faster}/{item.n_case_neutral}/"
            f"{item.n_case_slower}"
        )
        print(
            f"{item.label:<15} {item.n_pairs:>4d} "
            f"{item.sum_a:>10.2f} {item.sum_b:>10.2f} "
            f"{item.sum_speedup:>6.3f}x {item.med_speedup:>6.3f}x "
            f"{item.geo_speedup:>6.3f}x {item.pct_change:>+7.2f}% "
            f"{format_p(item.p_two_sided):>9} {fns:>11} "
            f"{item.verdict.value:>7}"
        )


def print_extremes_summary(
    metric: str,
    rows: list[PerCaseRow],
    top_k: int = 3,
) -> None:
    n_total = len(rows)
    n_faster = sum(1 for row in rows if row[3] > 1.0)
    n_slower = sum(1 for row in rows if row[3] < 1.0)
    n_equal = n_total - n_faster - n_slower
    ranked = sorted(rows, key=lambda row: row[3])
    worst = ranked[:top_k]
    best = list(reversed(ranked[-top_k:]))

    status = (
        "PURE NET WIN (all cases faster)"
        if n_slower == 0 and n_faster > 0
        else f"TRADEOFF ({n_slower}/{n_total} cases slower)"
    )
    print(f"\n=== Tradeoff / Extremes ({metric}) ===")
    print(
        f"Raw median direction: {n_faster} faster / {n_equal} equal / "
        f"{n_slower} slower (of {n_total}) -> {status}"
    )
    print(f"Best {top_k} cases:")
    for case, med_a, med_b, spd, _, _ in best:
        pct = 100.0 * (med_b - med_a) / med_a
        print(
            f"  + {case:<50} {med_a:>8.2f} -> {med_b:>8.2f} "
            f"({spd:.3f}x, {pct:+.2f}%)"
        )
    print(f"Worst {top_k} cases:")
    for case, med_a, med_b, spd, _, _ in worst:
        pct = 100.0 * (med_b - med_a) / med_a
        print(
            f"  - {case:<50} {med_a:>8.2f} -> {med_b:>8.2f} "
            f"({spd:.3f}x, {pct:+.2f}%)"
        )


def write_per_case_csv(
    out_path: Path,
    metric: str,
    rows: list[tuple[str, float, float, float, float, EVerdict]],
) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "Case",
                "Metric",
                "Median_A",
                "Median_B",
                "Speedup",
                "Wilcoxon_p_two_sided",
                "Verdict",
            ]
        )
        for case, med_a, med_b, speedup, p_two, verdict in rows:
            writer.writerow(
                [
                    case,
                    metric,
                    f"{med_a:.6f}",
                    f"{med_b:.6f}",
                    f"{speedup:.6f}",
                    f"{p_two:.6e}",
                    verdict.value,
                ]
            )


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Run paired Wilcoxon signed-rank A/B tests comparing two "
            "Riley benchmark output directories (A = baseline, B = candidate)."
        )
    )
    parser.add_argument("dir_a", type=Path, help="Baseline output directory A")
    parser.add_argument("dir_b", type=Path, help="Candidate output directory B")
    parser.add_argument(
        "--metric",
        action="append",
        dest="metrics",
        help=(
            "CSV metric column to test (repeatable). Defaults to core "
            "timing stages."
        ),
    )
    parser.add_argument(
        "--alpha",
        type=float,
        default=0.05,
        help="Significance level alpha for two-sided Wilcoxon test (0.05).",
    )
    parser.add_argument(
        "--subset",
        choices=[s.value for s in ESubset],
        default=ESubset.AUTO.value,
        help=(
            "Restrict comparison to a subset: auto (all matched cases, "
            "supports full vs cam/raster), cam (dist-on + psf-on), or "
            "raster (dist-off + psf-off)."
        ),
    )
    parser.add_argument(
        "--group-by",
        choices=[mode.value for mode in EGroupBy],
        default=None,
        help="Optional grouping for detailed breakdown of primary metric.",
    )
    parser.add_argument(
        "--per-case",
        action="store_true",
        help="Print per-case paired-run Wilcoxon table for primary metric.",
    )
    parser.add_argument(
        "--csv",
        type=Path,
        default=None,
        help="Optional path to write per-case CSV for primary metric.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    metrics = args.metrics if args.metrics else list(DEFAULT_METRICS)
    subset = ESubset(args.subset)

    print(f"Baseline A : {args.dir_a}")
    print(f"Candidate B: {args.dir_b}")
    print(f"Subset     : {subset.value}")
    print(f"Alpha      : {args.alpha}")

    stage_summaries: list[WilcoxonSummary] = []
    primary_cases: list[str] = []
    primary_runs_a: dict[str, list[float]] = {}
    primary_runs_b: dict[str, list[float]] = {}
    primary_metas: dict[str, CaseMeta] = {}
    primary_per_case: list[
        tuple[str, float, float, float, float, EVerdict]
    ] = []

    for idx, metric in enumerate(metrics):
        runs_a, metas_a = load_run_table(args.dir_a, metric)
        runs_b, _ = load_run_table(args.dir_b, metric)
        common_cases = [
            c
            for c in runs_a
            if c in runs_b and matches_subset(metas_a[c], subset)
        ]
        if not common_cases:
            raise ValueError(
                f"No overlapping cases between {args.dir_a} and "
                f"{args.dir_b} (subset={subset.value})"
            )
        if idx == 0:
            print(
                f"Matched    : {len(common_cases)} cases "
                f"(A={len(runs_a)}, B={len(runs_b)})"
            )
        higher = is_higher_better(metric)
        summary, per_case = evaluate_group(
            metric.replace(" [ms]", ""),
            common_cases,
            runs_a,
            runs_b,
            higher,
            args.alpha,
        )
        stage_summaries.append(summary)
        if idx == 0:
            primary_cases = common_cases
            primary_runs_a = runs_a
            primary_runs_b = runs_b
            primary_metas = metas_a
            primary_per_case = per_case

    print_summary_table("Stage Summary (All Matched Cases)", stage_summaries)

    primary_metric = metrics[0]
    higher = is_higher_better(primary_metric)
    group_modes = (
        [EGroupBy(args.group_by)]
        if args.group_by is not None
        else [
            EGroupBy.SUBSAMPLE,
            EGroupBy.SHADER,
            EGroupBy.ELEMENT,
            EGroupBy.DISTORT,
            EGroupBy.PSF,
        ]
    )
    for mode in group_modes:
        buckets: dict[str, list[str]] = {}
        for case in primary_cases:
            key = group_key(primary_metas[case], mode)
            buckets.setdefault(key, []).append(case)
        group_summaries: list[WilcoxonSummary] = []
        for key, cases in buckets.items():
            summary, _ = evaluate_group(
                key,
                cases,
                primary_runs_a,
                primary_runs_b,
                higher,
                args.alpha,
            )
            group_summaries.append(summary)
        print_summary_table(
            f"{primary_metric} by {mode.value}",
            group_summaries,
        )

    print_extremes_summary(primary_metric, primary_per_case)

    if args.per_case:
        print(f"\n=== Per-Case Paired-Run Wilcoxon ({primary_metric}) ===")
        print(
            f"{'Case':<52} {'Med A':>9} {'Med B':>9} "
            f"{'Spd':>7} {'p(2s)':>9} {'Verdict':>7}"
        )
        for case, med_a, med_b, speedup, p_two, verdict in primary_per_case:
            print(
                f"{case:<52} {med_a:>9.3f} {med_b:>9.3f} "
                f"{speedup:>6.3f}x {format_p(p_two):>9} {verdict.value:>7}"
            )

    if args.csv is not None:
        write_per_case_csv(args.csv, primary_metric, primary_per_case)
        print(f"\nWrote per-case CSV to {args.csv}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

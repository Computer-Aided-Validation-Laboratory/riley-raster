#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Benchmark 5b: Plate-with-hole (quad8) sub-tessellation accuracy (coords, disp, strain) & speed."""
from __future__ import annotations

import argparse
import csv
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
from typing import Any

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from numpy.lib.stride_tricks import sliding_window_view

from bench_common import native_exe, repo_root
from benchmark_catalog import binary_name

ROOT = repo_root()

# --------------------------------------------------------------------------------------
# Benchmark configuration CONSTANTS
# --------------------------------------------------------------------------------------
SUBSAMPLE_LEVELS: tuple[int, ...] = (1, 4)
# Edge subdivision counts passed to Riley's Zig MeshInput.subtess_divs (2*d^2 tri3 per quad8):
# 2->8x (~84k tri3), 4->32x (~335k tri3), 8->128x (~1.34M tri3), 16->512x (~5.36M tri3, ~1.3 GB RAM).
SUBTESS_DIVS: tuple[int, ...] = (2, 4, 8, 16)
SUBSET_CROP_PX: int = 6
SAVE_RENDER_SUBSAMPLE: int = 1

THREADS: int = 1
REND_WARMUP: int = 1
REND_REPS: int = 5
PRECISION: str = "f64"
SIMD: str = "on"

# Face-on camera from the bench_dicuq stereo pair (cam0).
FOV_SCALE: float = 0.65
CAM_PITCH_DEG: float = 0.0

DATA_DIR: pathlib.Path = ROOT / "data" / "FE" / "platewithhole_bench" / "platehole3d_6mr_1f"
TEXTURE_PATH: pathlib.Path = ROOT / "texture" / "speckle_mono.bmp"
OUT_ROOT: pathlib.Path = ROOT / "out" / "bench5_platehole_tess"
BIN_DIR: pathlib.Path = ROOT / "bin"

COORD_DISP_FIELDS: tuple[str, ...] = ("x_def", "y_def", "z_def", "disp_x", "disp_y", "disp_z")
STRAIN_FIELDS: tuple[str, ...] = ("strain_xx", "strain_yy", "strain_xy")
FRAME_LABELS: tuple[str, ...] = ("undeformed", "deformed")


def erode_mask_square(mask: np.ndarray, radius_px: int) -> np.ndarray:
    if radius_px <= 0:
        return mask.copy()
    w = 2 * radius_px + 1
    padded = np.pad(mask, radius_px, mode="constant", constant_values=False)
    horiz = np.all(sliding_window_view(padded, w, axis=1), axis=-1)
    return np.all(sliding_window_view(horiz, w, axis=0), axis=-1)


def tess_label(divs: int | None) -> str:
    if divs is None:
        return "quad8"
    return f"div{divs}_{2 * divs * divs}x"


def ensure_binaries(compile_flag: bool) -> tuple[pathlib.Path, pathlib.Path]:
    acc_bin = native_exe(BIN_DIR / binary_name("cylinder_tess_acc", PRECISION, SIMD))
    rend_bin = native_exe(BIN_DIR / binary_name("cylinder_tess_rend", PRECISION, SIMD))
    if compile_flag or not acc_bin.is_file() or not rend_bin.is_file():
        cmd = [
            sys.executable,
            str(ROOT / "scripts" / "compile_benchmarks.py"),
            "cylinder_tess_acc",
            "cylinder_tess_rend",
            "--jobs",
            "1",
            "--precision",
            PRECISION,
            "--simd",
            SIMD,
        ]
        subprocess.run(cmd, cwd=ROOT, check=True)
    return acc_bin, rend_bin


def load_raw_fields(run_dir: pathlib.Path, frame_idx: int, meta: dict[str, Any]) -> np.ndarray:
    path = run_dir / f"frame{frame_idx}_fields.f64"
    shape = (int(meta["num_fields"]), int(meta["height"]), int(meta["width"]))
    arr = np.fromfile(path, dtype=np.float64)
    if arr.size != int(np.prod(shape)):
        raise RuntimeError(f"Unexpected raw size in {path}: {arr.size} != {np.prod(shape)}")
    return arr.reshape(shape)


def plot_strain_diff(
    diff_ue: np.ndarray,
    both_full: np.ndarray,
    out_path: pathlib.Path,
    title: str,
    stats_ue: list[tuple[float, float]],
) -> None:
    fig, axes = plt.subplots(1, 3, figsize=(15, 4.6), constrained_layout=True)
    cmap = plt.get_cmap("coolwarm").copy()
    cmap.set_bad(color="#d9d9d9")

    for idx, ax in enumerate(axes):
        vals = np.where(both_full, diff_ue[idx], np.nan)
        rmse_ue, max_ue = stats_ue[idx]
        valid = np.abs(diff_ue[idx][both_full])
        p999 = float(np.percentile(valid, 99.9)) if valid.size > 0 else 1e-6
        clim = p999 if (p999 > 0.0 and max_ue > 5.0 * p999) else (max_ue or 1e-6)
        im = ax.imshow(vals, cmap=cmap, vmin=-clim, vmax=clim, interpolation="nearest")
        ax.set_title(
            f"{STRAIN_FIELDS[idx]}\nRMSE={rmse_ue:.3g} uε | max={max_ue:.3g} uε",
            fontsize=10,
        )
        ax.set_xticks([])
        ax.set_yticks([])
        cbar = fig.colorbar(im, ax=ax, fraction=0.046, pad=0.02)
        cbar.set_label("Error [uε]", fontsize=8)

    fig.suptitle(title, fontsize=12)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=150)
    plt.close(fig)


def plot_six_field_diff(
    diff_px: np.ndarray,
    both_full: np.ndarray,
    out_path: pathlib.Path,
    title: str,
    stats_px: list[tuple[float, float]],
) -> None:
    fig, axes = plt.subplots(2, 3, figsize=(15, 9), constrained_layout=True)
    cmap = plt.get_cmap("coolwarm").copy()
    cmap.set_bad(color="#d9d9d9")

    for idx, ax in enumerate(axes.flat):
        vals = np.where(both_full, diff_px[idx], np.nan)
        rmse_px, max_px = stats_px[idx]
        valid = np.abs(diff_px[idx][both_full])
        p999 = float(np.percentile(valid, 99.9)) if valid.size > 0 else 1e-6
        clim = p999 if (p999 > 0.0 and max_px > 5.0 * p999) else (max_px or 1e-6)
        im = ax.imshow(vals, cmap=cmap, vmin=-clim, vmax=clim, interpolation="nearest")
        ax.set_title(
            f"{COORD_DISP_FIELDS[idx]}  (RMSE={rmse_px:.3g} px, max={max_px:.3g} px)",
            fontsize=10,
        )
        ax.set_xticks([])
        ax.set_yticks([])
        cbar = fig.colorbar(im, ax=ax, fraction=0.046, pad=0.02)
        cbar.set_label("Error [px eq.]", fontsize=8)

    fig.suptitle(title, fontsize=12)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=150)
    plt.close(fig)


def run_acc_pass(
    acc_bin: pathlib.Path,
    field_mode: str,
    subtess_divs: tuple[int, ...],
    subsample_levels: tuple[int, ...],
    threads: int,
    out_root: pathlib.Path,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    acc_meta_dir = out_root / "acc"
    figs_root = out_root / "figs" / "diff_maps"
    acc_meta_dir.mkdir(parents=True, exist_ok=True)
    rows_full: list[dict[str, Any]] = []
    rows_crop: list[dict[str, Any]] = []

    for ss in subsample_levels:
        print(f"\n[acc:{field_mode}] === Sub-sampling {ss}x{ss} ===", flush=True)
        with tempfile.TemporaryDirectory(prefix=f"riley-ph-{field_mode}-ss{ss}-") as tmp:
            tmp_p = pathlib.Path(tmp)
            ref_dir = tmp_p / "ref"
            cmd_ref = [
                str(acc_bin),
                "--data-dir", str(DATA_DIR),
                "--ref-dir", str(DATA_DIR),
                "--out-dir", str(ref_dir),
                "--mesh-type", "quad8",
                "--field-mode", field_mode,
                "--fov-scale", str(FOV_SCALE),
                "--cam-pitch-deg", str(CAM_PITCH_DEG),
                "--sub-sample", str(ss),
                "--threads", str(threads),
            ]
            subprocess.run(cmd_ref, cwd=ROOT, check=True)
            shutil.copy2(ref_dir / "meta.json", acc_meta_dir / f"meta_{field_mode}_quad8_ss{ss}.json")
            ref_meta = json.loads((ref_dir / "meta.json").read_text())
            pixel_scale_m = float(ref_meta["pixel_scale_m_per_px"])
            pixel_scale_um = pixel_scale_m * 1.0e6
            ref_frames = [load_raw_fields(ref_dir, f_idx, ref_meta) for f_idx in range(2)]
            cov_ch_ref = int(ref_meta["num_fields"]) - 1
            ref_eroded = [
                erode_mask_square(ref_frames[f_idx][cov_ch_ref] >= 1.0 - 1e-9, SUBSET_CROP_PX)
                for f_idx in range(2)
            ]

            for divs in subtess_divs:
                label = tess_label(divs)
                run_dir = tmp_p / label
                cmd = [
                    str(acc_bin),
                    "--data-dir", str(DATA_DIR),
                    "--ref-dir", str(DATA_DIR),
                    "--out-dir", str(run_dir),
                    "--mesh-type", "quad8",
                    "--subtess-divs", str(divs),
                    "--field-mode", field_mode,
                    "--fov-scale", str(FOV_SCALE),
                    "--cam-pitch-deg", str(CAM_PITCH_DEG),
                    "--sub-sample", str(ss),
                    "--threads", str(threads),
                ]
                print(f"[acc:{field_mode}] Running {label} (ss={ss})...", flush=True)
                subprocess.run(cmd, cwd=ROOT, check=True)
                shutil.copy2(
                    run_dir / "meta.json",
                    acc_meta_dir / f"meta_{field_mode}_quad8_{label}_ss{ss}.json",
                )
                meta = json.loads((run_dir / "meta.json").read_text())

                for f_idx, frame_name in enumerate(FRAME_LABELS):
                    ref_arr = ref_frames[f_idx]
                    test_arr = load_raw_fields(run_dir, f_idx, meta)
                    cov_ch = int(meta["num_fields"]) - 1
                    cov_ref = ref_arr[cov_ch]
                    cov_test = test_arr[cov_ch]

                    cov_err_pct = 100.0 * float(np.sum(np.abs(cov_test - cov_ref))) / float(np.sum(cov_ref))
                    both_full = (cov_ref >= 1.0 - 1e-9) & (cov_test >= 1.0 - 1e-9)
                    both_crop = both_full & ref_eroded[f_idx]

                    if field_mode == "coords_disp":
                        diff_m = test_arr[:6] - ref_arr[:6]
                        diff_px = diff_m / pixel_scale_m
                        for dst_rows, mask in ((rows_full, both_full), (rows_crop, both_crop)):
                            covered_px = int(np.sum(mask))
                            stats_px: list[tuple[float, float]] = []
                            for i, name in enumerate(COORD_DISP_FIELDS):
                                d_m = diff_m[i][mask]
                                rmse_m = float(np.sqrt(np.mean(d_m * d_m)))
                                max_m = float(np.max(np.abs(d_m)))
                                stats_px.append((rmse_m / pixel_scale_m, max_m / pixel_scale_m))
                                dst_rows.append({
                                    "sub_sample": ss,
                                    "frame_label": frame_name,
                                    "subtess_divs": divs,
                                    "tess_label": label,
                                    "eff_elems": int(meta["eff_elems"]),
                                    "field": name,
                                    "covered_px": covered_px,
                                    "coverage_error_pct": cov_err_pct,
                                    "pixel_scale_um_per_px": pixel_scale_um,
                                    "rmse_um": rmse_m * 1e6,
                                    "max_um": max_m * 1e6,
                                    "rmse_px": rmse_m / pixel_scale_m,
                                    "max_px": max_m / pixel_scale_m,
                                })
                            for vec_name, sl in (("pos_3d_mag", slice(0, 3)), ("disp_3d_mag", slice(3, 6))):
                                dv = diff_m[sl]
                                mag = np.sqrt(dv[0] * dv[0] + dv[1] * dv[1] + dv[2] * dv[2])[mask]
                                rmse_m = float(np.sqrt(np.mean(mag * mag)))
                                max_m = float(np.max(mag))
                                dst_rows.append({
                                    "sub_sample": ss,
                                    "frame_label": frame_name,
                                    "subtess_divs": divs,
                                    "tess_label": label,
                                    "eff_elems": int(meta["eff_elems"]),
                                    "field": vec_name,
                                    "covered_px": covered_px,
                                    "coverage_error_pct": cov_err_pct,
                                    "pixel_scale_um_per_px": pixel_scale_um,
                                    "rmse_um": rmse_m * 1e6,
                                    "max_um": max_m * 1e6,
                                    "rmse_px": rmse_m / pixel_scale_m,
                                    "max_px": max_m / pixel_scale_m,
                                })
                        if f_idx == 1:
                            plot_six_field_diff(
                                diff_px,
                                both_crop,
                                figs_root / f"diff_fields_quad8_{label}_ss{ss}_{frame_name}_6pxcrop.png",
                                f"platehole quad8 -> {label} ({frame_name}, r_px={ss}x{ss}, 6px crop, {pixel_scale_um:.2f} um/px)",
                                stats_px,
                            )
                    else:
                        diff_e = test_arr[:3] - ref_arr[:3]
                        diff_ue = diff_e * 1.0e6
                        for dst_rows, mask in ((rows_full, both_full), (rows_crop, both_crop)):
                            covered_px = int(np.sum(mask))
                            stats_ue: list[tuple[float, float]] = []
                            for i, name in enumerate(STRAIN_FIELDS):
                                d_ue = diff_ue[i][mask]
                                rmse_ue = float(np.sqrt(np.mean(d_ue * d_ue)))
                                max_ue = float(np.max(np.abs(d_ue)))
                                stats_ue.append((rmse_ue, max_ue))
                                dst_rows.append({
                                    "sub_sample": ss,
                                    "frame_label": frame_name,
                                    "subtess_divs": divs,
                                    "tess_label": label,
                                    "eff_elems": int(meta["eff_elems"]),
                                    "field": name,
                                    "covered_px": covered_px,
                                    "coverage_error_pct": cov_err_pct,
                                    "rmse_microstrain": rmse_ue,
                                    "max_microstrain": max_ue,
                                })
                        if f_idx == 1:
                            plot_strain_diff(
                                diff_ue,
                                both_crop,
                                figs_root / f"diff_strain_quad8_{label}_ss{ss}_{frame_name}_6pxcrop.png",
                                f"platehole quad8 -> {label} strain error ({frame_name}, r_px={ss}x{ss}, 6px crop)",
                                stats_ue,
                            )

                shutil.rmtree(run_dir, ignore_errors=True)

    return rows_full, rows_crop


def run_rend(
    rend_bin: pathlib.Path,
    subtess_divs: tuple[int, ...],
    subsample_levels: tuple[int, ...],
    threads: int,
    warmup: int,
    reps: int,
    out_root: pathlib.Path,
) -> list[dict[str, Any]]:
    rend_dir = out_root / "rend"
    renders_dir = out_root / "renders"
    rend_dir.mkdir(parents=True, exist_ok=True)
    renders_dir.mkdir(parents=True, exist_ok=True)
    rows: list[dict[str, Any]] = []

    for ss in subsample_levels:
        print(f"\n[rend:platehole] === Sub-sampling {ss}x{ss} (threads={threads}) ===", flush=True)
        parent_total_ms: float | None = None
        parent_disp_ms: float | None = None

        for divs in (None, *subtess_divs):
            label = tess_label(divs)
            save_this = ss == SAVE_RENDER_SUBSAMPLE
            with tempfile.TemporaryDirectory(prefix=f"riley-ph-rend-{label}-ss{ss}-") as tmp:
                run_dir = pathlib.Path(tmp)
                cmd = [
                    str(rend_bin),
                    "--data-dir", str(DATA_DIR),
                    "--ref-dir", str(DATA_DIR),
                    "--texture-path", str(TEXTURE_PATH),
                    "--out-dir", str(run_dir),
                    "--mesh-type", "quad8",
                    "--fov-scale", str(FOV_SCALE),
                    "--cam-pitch-deg", str(CAM_PITCH_DEG),
                    "--sub-sample", str(ss),
                    "--threads", str(threads),
                    "--warmup", str(warmup),
                    "--reps", str(reps),
                ]
                if divs is not None:
                    cmd.extend(("--subtess-divs", str(divs)))
                if save_this:
                    cmd.append("--save-images")

                print(f"[rend:platehole] Running {label} (ss={ss}, reps={reps})...", flush=True)
                subprocess.run(cmd, cwd=ROOT, check=True)
                shutil.copy2(run_dir / "timing.json", rend_dir / f"timing_quad8_{label}_ss{ss}.json")
                if save_this:
                    for f_idx, fname in enumerate(FRAME_LABELS):
                        src_bmp = run_dir / f"cam0_frame{f_idx}_field0.bmp"
                        if src_bmp.is_file():
                            shutil.copy2(
                                src_bmp,
                                renders_dir / f"render_platehole_quad8_{label}_ss{ss}_{fname}.bmp",
                            )
                t = json.loads((run_dir / "timing.json").read_text())

            med_total = float(t["median_total_ms"])
            med_disp = float(t["median_dispatch_ms"])
            if divs is None:
                parent_total_ms = med_total
                parent_disp_ms = med_disp

            rows.append({
                "sub_sample": ss,
                "subtess_divs": divs or 0,
                "tess_label": label,
                "eff_elems": int(t["eff_elems"]),
                "threads": int(t["threads"]),
                "median_subtess_ms": float(t["median_subtess_ms"]),
                "median_setup_ms": float(t["median_setup_ms"]),
                "median_dispatch_ms": med_disp,
                "median_total_ms": med_total,
                "median_frame_ms": float(t["median_frame_ms"]),
                "median_mpx_per_s": float(t["median_mpx_per_s"]),
                "subtess_pct_of_total": float(t["subtess_pct_of_total"]),
                "ratio_e2e_vs_quad8": med_total / parent_total_ms if parent_total_ms else 1.0,
                "ratio_dispatch_vs_quad8": med_disp / parent_disp_ms if parent_disp_ms else 1.0,
            })
            print(
                f"       -> total={med_total:.2f} ms (subtess={t['median_subtess_ms']:.2f} ms "
                f"[{t['subtess_pct_of_total']:.1f}%], dispatch={med_disp:.2f} ms) | "
                f"e2e={rows[-1]['ratio_e2e_vs_quad8']:.2f}x, disp={rows[-1]['ratio_dispatch_vs_quad8']:.2f}x quad8",
                flush=True,
            )

    return rows


def write_csv(path: pathlib.Path, rows: list[dict[str, Any]]) -> None:
    if not rows:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    print(f"[out] Saved {path}", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sub-samples", type=int, nargs="+", default=list(SUBSAMPLE_LEVELS))
    parser.add_argument("--subtess-divs", type=int, nargs="+", default=list(SUBTESS_DIVS))
    parser.add_argument("--threads", type=int, default=THREADS)
    parser.add_argument("--warmup", type=int, default=REND_WARMUP)
    parser.add_argument("--reps", type=int, default=REND_REPS)
    parser.add_argument("--compile", action="store_true")
    args = parser.parse_args()

    acc_bin, rend_bin = ensure_binaries(args.compile)
    ss_levels = tuple(args.sub_samples)
    divs = tuple(args.subtess_divs)

    tables_dir = OUT_ROOT / "tables"
    cd_full, cd_crop = run_acc_pass(acc_bin, "coords_disp", divs, ss_levels, args.threads, OUT_ROOT)
    write_csv(tables_dir / "accuracy_coords_disp.csv", cd_full)
    write_csv(tables_dir / "accuracy_coords_disp_6pxsubsetcrop.csv", cd_crop)

    st_full, st_crop = run_acc_pass(acc_bin, "strain", divs, ss_levels, args.threads, OUT_ROOT)
    write_csv(tables_dir / "accuracy_strain.csv", st_full)
    write_csv(tables_dir / "accuracy_strain_6pxsubsetcrop.csv", st_crop)

    rend_rows = run_rend(rend_bin, divs, ss_levels, args.threads, args.warmup, args.reps, OUT_ROOT)
    write_csv(tables_dir / "render_timings.csv", rend_rows)


if __name__ == "__main__":
    main()

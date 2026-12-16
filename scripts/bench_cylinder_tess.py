#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Orchestrate Benchmark 5: Cylinder non-tri3 vs. Zig in-core sub-tessellation accuracy & speed."""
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
ELEMENT_TYPES: tuple[str, ...] = ("tri6", "quad4", "quad8", "quad9")
SUBSAMPLE_LEVELS: tuple[int, ...] = (1, 4)
# Edge subdivision counts per element type chosen to cross 1e-4 px displacement RMSE
# while staying safely within 30 GB workstation RAM (~1-7 GB peak, run sequentially):
SUBTESS_DIVS_BY_ELEM: dict[str, tuple[int, ...]] = {
    "tri6": (2, 4, 8, 16, 32, 64, 80),
    "quad4": (2, 4, 8, 16, 32, 44),
    "quad8": (2, 4, 8, 16, 32, 64, 104),
    "quad9": (2, 4, 8, 16, 32, 64, 112),
}
SUBSET_CROP_PX: int = 6
SAVE_RENDER_SUBSAMPLE: int = 1

# Camera view presets: name -> (cam_pitch_deg, fov_scale, out_dir_name)
VIEW_PRESETS: dict[str, tuple[float, float, str]] = {
    "tilted": (-18.0, 1.05, "bench5_cylinder_tess"),
    "faceon": (0.0, 1.12, "bench5_cylinder_tess_faceon"),
}

THREADS: int = 4
REND_WARMUP: int = 1
REND_REPS: int = 25
PRECISION: str = "f64"
SIMD: str = "on"

CYL_FE_DIR: pathlib.Path = ROOT / "data" / "FE" / "cylinder"
ELEM_DATA_DIRS: dict[str, pathlib.Path] = {
    "tri6": CYL_FE_DIR / "cylinder_comp_out",
    "quad4": CYL_FE_DIR / "cylinder_quad4_out",
    "quad8": CYL_FE_DIR / "cylinder_quad8_out",
    "quad9": CYL_FE_DIR / "cylinder_quad9_out",
}

CANONICAL_REF_DIR: pathlib.Path = ELEM_DATA_DIRS["tri6"]
TEXTURE_PATH: pathlib.Path = ROOT / "texture" / "speckle_mono.bmp"
OUT_ROOT: pathlib.Path = ROOT / "out" / "bench5_cylinder_tess"
BIN_DIR: pathlib.Path = ROOT / "bin"

FIELD_NAMES: tuple[str, ...] = (
    "x_def",
    "y_def",
    "z_def",
    "disp_x",
    "disp_y",
    "disp_z",
)
FRAME_LABELS: tuple[str, ...] = ("undeformed", "deformed")


def erode_mask_square(mask: np.ndarray, radius_px: int) -> np.ndarray:
    """Erode a 2D boolean mask by a (2*radius_px + 1) square half-subset margin."""
    if radius_px <= 0:
        return mask.copy()
    w = 2 * radius_px + 1
    padded = np.pad(mask, radius_px, mode="constant", constant_values=False)
    horiz = np.all(sliding_window_view(padded, w, axis=1), axis=-1)
    return np.all(sliding_window_view(horiz, w, axis=0), axis=-1)


def tris_per_parent(parent_elem: str, divs: int | None) -> int:
    if divs is None:
        return 1
    if parent_elem == "tri6":
        return divs * divs
    return 2 * divs * divs


def tess_label(parent_elem: str, divs: int | None) -> str:
    if divs is None:
        return parent_elem
    return f"div{divs}_{tris_per_parent(parent_elem, divs)}x"


def ensure_binaries(compile_flag: bool, bin_dir: pathlib.Path = BIN_DIR) -> tuple[pathlib.Path, pathlib.Path]:
    acc_bin = native_exe(bin_dir / binary_name("cylinder_tess_acc", PRECISION, SIMD))
    rend_bin = native_exe(bin_dir / binary_name("cylinder_tess_rend", PRECISION, SIMD))
    if compile_flag or not acc_bin.is_file() or not rend_bin.is_file():
        cmd = [
            sys.executable,
            str(ROOT / "scripts" / "compile_benchmarks.py"),
            "cylinder_tess_acc",
            "cylinder_tess_rend",
            "--bin-dir",
            str(bin_dir),
            "--jobs",
            "1",
            "--precision",
            PRECISION,
            "--simd",
            SIMD,
        ]
        print(f"[build] {' '.join(cmd)}", flush=True)
        subprocess.run(cmd, cwd=ROOT, check=True)
    return acc_bin, rend_bin


def load_raw_fields(run_dir: pathlib.Path, frame_idx: int, meta: dict[str, Any]) -> np.ndarray:
    path = run_dir / f"frame{frame_idx}_fields.f64"
    shape = (int(meta["num_fields"]), int(meta["height"]), int(meta["width"]))
    arr = np.fromfile(path, dtype=np.float64)
    if arr.size != int(np.prod(shape)):
        raise RuntimeError(
            f"Unexpected raw size in {path}: got {arr.size}, expected {np.prod(shape)}"
        )
    return arr.reshape(shape)


def plot_six_field_diff(
    diff_px: np.ndarray,
    mask: np.ndarray,
    out_path: pathlib.Path,
    title: str,
    stats_per_field: list[tuple[float, float]],
) -> None:
    fig, axes = plt.subplots(2, 3, figsize=(15, 9), constrained_layout=True)
    cmap = plt.get_cmap("coolwarm").copy()
    cmap.set_bad(color="#d9d9d9")

    for idx, ax in enumerate(axes.flat):
        vals = np.where(mask, diff_px[idx], np.nan)
        rmse_px, max_px = stats_per_field[idx]
        vmax = max_px if max_px > 0.0 else 1e-6
        valid = np.abs(diff_px[idx][mask])
        p999 = float(np.percentile(valid, 99.9)) if valid.size > 0 else vmax
        clim = p999 if (p999 > 0.0 and vmax > 5.0 * p999) else vmax
        im = ax.imshow(vals, cmap=cmap, vmin=-clim, vmax=clim, interpolation="nearest")
        ax.set_title(
            f"{FIELD_NAMES[idx]}  (RMSE={rmse_px:.4g} px, max={max_px:.4g} px)",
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


def plot_magnitude_comparison(
    mag_maps_px: list[tuple[str, np.ndarray, np.ndarray, float, float, float]],
    out_path: pathlib.Path,
    title: str,
) -> None:
    ncols = len(mag_maps_px)
    if ncols == 0:
        return
    fig, axes = plt.subplots(1, ncols, figsize=(3.6 * ncols, 4.4), constrained_layout=True)
    if ncols == 1:
        axes = [axes]
    cmap = plt.get_cmap("inferno").copy()
    cmap.set_bad(color="#d9d9d9")

    first_valid = mag_maps_px[0][1][mag_maps_px[0][2]]
    vmax = float(np.percentile(first_valid, 99.9)) if first_valid.size > 0 else 1e-6
    if vmax <= 0.0:
        vmax = max((m[4] for m in mag_maps_px), default=1e-6) or 1e-6

    im = None
    for ax, (label, mag, mask, rmse_px, max_px, cov_err_pct) in zip(axes, mag_maps_px):
        vals = np.where(mask, mag, np.nan)
        im = ax.imshow(vals, cmap=cmap, vmin=0.0, vmax=vmax, interpolation="nearest")
        ax.set_title(
            f"{label}\nRMSE={rmse_px:.3g} px\nmax={max_px:.3g} px | cov={cov_err_pct:.3g}%",
            fontsize=8.5,
        )
        ax.set_xticks([])
        ax.set_yticks([])

    if im is not None:
        cbar = fig.colorbar(im, ax=axes, fraction=0.015, pad=0.02)
        cbar.set_label("3D Position Error ||Δx|| [px eq.]", fontsize=9)
    fig.suptitle(title, fontsize=12)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=150)
    plt.close(fig)


def compute_field_rows(
    parent_elem: str,
    ss: int,
    f_idx: int,
    frame_name: str,
    divs: int,
    label: str,
    tris_factor: int,
    eff_elems: int,
    diff_m: np.ndarray,
    mask: np.ndarray,
    cov_err_pct: float,
    cov_mismatch_px: int,
    cov_mismatch_px_pct: float,
    pixel_scale_m: float,
) -> tuple[list[dict[str, Any]], list[tuple[float, float]], tuple[np.ndarray, float, float]]:
    pixel_scale_um = pixel_scale_m * 1.0e6
    covered_px = int(np.sum(mask))
    rows: list[dict[str, Any]] = []
    field_stats_px: list[tuple[float, float]] = []

    for fld_i, fld_name in enumerate(FIELD_NAMES):
        d_m = diff_m[fld_i][mask]
        rmse_m = float(np.sqrt(np.mean(d_m * d_m)))
        max_m = float(np.max(np.abs(d_m)))
        rmse_px = rmse_m / pixel_scale_m
        max_px = max_m / pixel_scale_m
        field_stats_px.append((rmse_px, max_px))
        rows.append({
            "parent_elem": parent_elem,
            "sub_sample": ss,
            "frame_idx": f_idx,
            "frame_label": frame_name,
            "subtess_divs": divs,
            "tess_label": label,
            "tris_per_parent": tris_factor,
            "eff_elems": eff_elems,
            "field": fld_name,
            "covered_px": covered_px,
            "coverage_error_pct": cov_err_pct,
            "coverage_mismatch_px": cov_mismatch_px,
            "coverage_mismatch_px_pct": cov_mismatch_px_pct,
            "pixel_scale_um_per_px": pixel_scale_um,
            "rmse_um": rmse_m * 1.0e6,
            "max_um": max_m * 1.0e6,
            "rmse_px": rmse_px,
            "max_px": max_px,
        })

    pos_mag_px_info: tuple[np.ndarray, float, float] | None = None
    for vec_name, sl in (("pos_3d_mag", slice(0, 3)), ("disp_3d_mag", slice(3, 6))):
        d_vec_m = diff_m[sl]
        mag_m = np.sqrt(
            d_vec_m[0] * d_vec_m[0]
            + d_vec_m[1] * d_vec_m[1]
            + d_vec_m[2] * d_vec_m[2]
        )
        mag_cov_m = mag_m[mask]
        rmse_m = float(np.sqrt(np.mean(mag_cov_m * mag_cov_m)))
        max_m = float(np.max(mag_cov_m))
        rmse_px = rmse_m / pixel_scale_m
        max_px = max_m / pixel_scale_m
        rows.append({
            "parent_elem": parent_elem,
            "sub_sample": ss,
            "frame_idx": f_idx,
            "frame_label": frame_name,
            "subtess_divs": divs,
            "tess_label": label,
            "tris_per_parent": tris_factor,
            "eff_elems": eff_elems,
            "field": vec_name,
            "covered_px": covered_px,
            "coverage_error_pct": cov_err_pct,
            "coverage_mismatch_px": cov_mismatch_px,
            "coverage_mismatch_px_pct": cov_mismatch_px_pct,
            "pixel_scale_um_per_px": pixel_scale_um,
            "rmse_um": rmse_m * 1.0e6,
            "max_um": max_m * 1.0e6,
            "rmse_px": rmse_px,
            "max_px": max_px,
        })
        if vec_name == "pos_3d_mag":
            pos_mag_px_info = (mag_m / pixel_scale_m, rmse_px, max_px)

    assert pos_mag_px_info is not None
    return rows, field_stats_px, pos_mag_px_info


def run_accuracy_for_element(
    parent_elem: str,
    acc_bin: pathlib.Path,
    subtess_divs: tuple[int, ...],
    subsample_levels: tuple[int, ...],
    threads: int,
    out_root: pathlib.Path,
    cam_pitch_deg: float,
    fov_scale: float,
    view_tag: str,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    acc_meta_dir = out_root / "acc"
    figs_root = out_root / "figs" / "diff_maps"
    acc_meta_dir.mkdir(parents=True, exist_ok=True)
    data_dir = ELEM_DATA_DIRS[parent_elem]
    rows_full: list[dict[str, Any]] = []
    rows_crop: list[dict[str, Any]] = []

    for ss in subsample_levels:
        print(f"\n[acc:{view_tag}:{parent_elem}] === Sub-sampling {ss}x{ss} ===", flush=True)
        with tempfile.TemporaryDirectory(prefix=f"riley-cyl-acc-{parent_elem}-ss{ss}-") as tmp:
            tmp_p = pathlib.Path(tmp)
            ref_dir = tmp_p / "ref"
            cmd_ref = [
                str(acc_bin),
                "--data-dir", str(data_dir),
                "--ref-dir", str(CANONICAL_REF_DIR),
                "--out-dir", str(ref_dir),
                "--mesh-type", parent_elem,
                "--cam-pitch-deg", str(cam_pitch_deg),
                "--fov-scale", str(fov_scale),
                "--sub-sample", str(ss),
                "--threads", str(threads),
            ]
            print(f"[acc:{view_tag}:{parent_elem}] Running native {parent_elem} (ss={ss})...", flush=True)
            subprocess.run(cmd_ref, cwd=ROOT, check=True)
            shutil.copy2(ref_dir / "meta.json", acc_meta_dir / f"meta_{view_tag}_{parent_elem}_ss{ss}.json")
            ref_meta = json.loads((ref_dir / "meta.json").read_text())
            pixel_scale_m = float(ref_meta["pixel_scale_m_per_px"])
            pixel_scale_um = pixel_scale_m * 1.0e6

            ref_frames = [load_raw_fields(ref_dir, f_idx, ref_meta) for f_idx in range(2)]
            ref_eroded_masks = [
                erode_mask_square(ref_frames[f_idx][6] >= 1.0 - 1e-9, SUBSET_CROP_PX)
                for f_idx in range(2)
            ]
            mag_by_frame: dict[int, list[tuple[str, np.ndarray, np.ndarray, float, float, float]]] = {
                0: [],
                1: [],
            }

            for divs in subtess_divs:
                label = tess_label(parent_elem, divs)
                tris_factor = tris_per_parent(parent_elem, divs)
                run_dir = tmp_p / label
                cmd = [
                    str(acc_bin),
                    "--data-dir", str(data_dir),
                    "--ref-dir", str(CANONICAL_REF_DIR),
                    "--out-dir", str(run_dir),
                    "--mesh-type", parent_elem,
                    "--subtess-divs", str(divs),
                    "--cam-pitch-deg", str(cam_pitch_deg),
                    "--fov-scale", str(fov_scale),
                    "--sub-sample", str(ss),
                    "--threads", str(threads),
                ]
                print(f"[acc:{view_tag}:{parent_elem}] Running {label} (ss={ss})...", flush=True)
                subprocess.run(cmd, cwd=ROOT, check=True)
                shutil.copy2(
                    run_dir / "meta.json",
                    acc_meta_dir / f"meta_{view_tag}_{parent_elem}_{label}_ss{ss}.json",
                )
                meta = json.loads((run_dir / "meta.json").read_text())
                eff_elems = int(meta["eff_elems"])

                for f_idx, frame_name in enumerate(FRAME_LABELS):
                    ref_arr = ref_frames[f_idx]
                    test_arr = load_raw_fields(run_dir, f_idx, meta)

                    cov_ref = ref_arr[6]
                    cov_test = test_arr[6]
                    ref_cov_sum = float(np.sum(cov_ref))
                    cov_err_pct = 100.0 * float(np.sum(np.abs(cov_test - cov_ref))) / ref_cov_sum
                    ref_any = cov_ref > 0.0
                    cov_mismatch_px = int(np.sum(np.abs(cov_test - cov_ref) > 1e-9))
                    cov_mismatch_px_pct = 100.0 * cov_mismatch_px / float(np.sum(ref_any))

                    both_full = (cov_ref >= 1.0 - 1e-9) & (cov_test >= 1.0 - 1e-9)
                    both_crop = both_full & ref_eroded_masks[f_idx]

                    diff_m = test_arr[:6] - ref_arr[:6]
                    diff_px = diff_m / pixel_scale_m

                    r_full, stats_full, (mag_px, rmse_px, max_px) = compute_field_rows(
                        parent_elem, ss, f_idx, frame_name, divs, label, tris_factor, eff_elems,
                        diff_m, both_full, cov_err_pct, cov_mismatch_px, cov_mismatch_px_pct,
                        pixel_scale_m,
                    )
                    rows_full.extend(r_full)

                    r_crop, stats_crop, _ = compute_field_rows(
                        parent_elem, ss, f_idx, frame_name, divs, label, tris_factor, eff_elems,
                        diff_m, both_crop, cov_err_pct, cov_mismatch_px, cov_mismatch_px_pct,
                        pixel_scale_m,
                    )
                    rows_crop.extend(r_crop)

                    mag_by_frame[f_idx].append(
                        (label, mag_px, both_full, rmse_px, max_px, cov_err_pct)
                    )

                    if f_idx == 1:
                        if parent_elem == "tri6" and ss == 4:
                            np.savez_compressed(
                                acc_meta_dir / f"diff_{view_tag}_{parent_elem}_{label}_ss{ss}_{frame_name}.npz",
                                disp_x_px=np.where(both_crop, diff_px[3], np.nan).astype(np.float32),
                                disp_y_px=np.where(both_crop, diff_px[4], np.nan).astype(np.float32),
                                disp_z_px=np.where(both_crop, diff_px[5], np.nan).astype(np.float32),
                                both_full=both_full,
                                both_crop=both_crop,
                            )
                        plot_six_field_diff(
                            diff_px,
                            both_crop,
                            figs_root / f"diff_fields_{parent_elem}_{label}_ss{ss}_{frame_name}_6pxcrop.png",
                            (
                                f"{parent_elem} -> {label} — {frame_name} (r_px={ss}x{ss}, "
                                f"6px crop, scale={pixel_scale_um:.2f} um/px, cov_err={cov_err_pct:.4f}%)"
                            ),
                            stats_crop,
                        )

                shutil.rmtree(run_dir, ignore_errors=True)

            for f_idx, frame_name in enumerate(FRAME_LABELS):
                if f_idx == 1:
                    plot_magnitude_comparison(
                        mag_by_frame[f_idx],
                        figs_root / f"diff_pos3d_{parent_elem}_ss{ss}_{frame_name}.png",
                        (
                            f"{parent_elem}: 3D Position Error vs. Native — {frame_name} "
                            f"(r_px={ss}x{ss}, scale={pixel_scale_um:.2f} um/px)"
                        ),
                    )

    return rows_full, rows_crop


def run_render_for_element(
    parent_elem: str,
    rend_bin: pathlib.Path,
    subtess_divs: tuple[int, ...],
    subsample_levels: tuple[int, ...],
    threads: int,
    warmup: int,
    reps: int,
    out_root: pathlib.Path,
    save_images: bool,
    cam_pitch_deg: float,
    fov_scale: float,
    view_tag: str,
) -> list[dict[str, Any]]:
    rend_dir = out_root / "rend"
    renders_dir = out_root / "renders"
    rend_dir.mkdir(parents=True, exist_ok=True)
    renders_dir.mkdir(parents=True, exist_ok=True)
    data_dir = ELEM_DATA_DIRS[parent_elem]
    rows: list[dict[str, Any]] = []

    for ss in subsample_levels:
        print(f"\n[rend:{view_tag}:{parent_elem}] === Sub-sampling {ss}x{ss} (threads={threads}) ===", flush=True)
        parent_total_ms: float | None = None
        parent_dispatch_ms: float | None = None

        div_list: tuple[int | None, ...] = (None, *subtess_divs)
        for divs in div_list:
            label = tess_label(parent_elem, divs)
            tris_factor = tris_per_parent(parent_elem, divs)
            save_this = save_images or (ss == SAVE_RENDER_SUBSAMPLE)
            with tempfile.TemporaryDirectory(prefix=f"riley-cyl-rend-{parent_elem}-{label}-") as tmp:
                run_dir = pathlib.Path(tmp)
                cmd = [
                    str(rend_bin),
                    "--data-dir", str(data_dir),
                    "--ref-dir", str(CANONICAL_REF_DIR),
                    "--texture-path", str(TEXTURE_PATH),
                    "--out-dir", str(run_dir),
                    "--mesh-type", parent_elem,
                    "--cam-pitch-deg", str(cam_pitch_deg),
                    "--fov-scale", str(fov_scale),
                    "--sub-sample", str(ss),
                    "--threads", str(threads),
                    "--warmup", str(warmup),
                    "--reps", str(reps),
                ]
                if divs is not None:
                    cmd.extend(("--subtess-divs", str(divs)))
                if save_this:
                    cmd.append("--save-images")

                print(f"[rend:{view_tag}:{parent_elem}] Running {label} (ss={ss}, reps={reps})...", flush=True)
                subprocess.run(cmd, cwd=ROOT, check=True)
                shutil.copy2(run_dir / "timing.json", rend_dir / f"timing_{view_tag}_{parent_elem}_{label}_ss{ss}.json")
                if save_this:
                    for f_idx, fname in enumerate(FRAME_LABELS):
                        src_bmp = run_dir / f"cam0_frame{f_idx}_field0.bmp"
                        if src_bmp.is_file():
                            shutil.copy2(
                                src_bmp,
                                renders_dir / f"render_cyl_{view_tag}_{parent_elem}_{label}_ss{ss}_{fname}.bmp",
                            )
                timing = json.loads((run_dir / "timing.json").read_text())

            med_total = float(timing["median_total_ms"])
            med_subtess = float(timing["median_subtess_ms"])
            med_setup = float(timing["median_setup_ms"])
            med_dispatch = float(timing["median_dispatch_ms"])
            if divs is None:
                parent_total_ms = med_total
                parent_dispatch_ms = med_dispatch

            ratio_e2e = (med_total / parent_total_ms) if parent_total_ms else 1.0
            ratio_disp = (med_dispatch / parent_dispatch_ms) if parent_dispatch_ms else 1.0

            rows.append({
                "parent_elem": parent_elem,
                "sub_sample": ss,
                "subtess_divs": divs or 0,
                "tess_label": label,
                "tris_per_parent": tris_factor,
                "eff_elems": int(timing["eff_elems"]),
                "threads": int(timing["threads"]),
                "warmup": int(timing["warmup"]),
                "reps": int(timing["reps"]),
                "median_subtess_ms": med_subtess,
                "median_setup_ms": med_setup,
                "median_dispatch_ms": med_dispatch,
                "median_total_ms": med_total,
                "mean_total_ms": float(timing["mean_total_ms"]),
                "std_total_ms": float(timing["std_total_ms"]),
                "median_frame_ms": float(timing["median_frame_ms"]),
                "median_dispatch_frame_ms": float(timing["median_dispatch_frame_ms"]),
                "median_mpx_per_s": float(timing["median_mpx_per_s"]),
                "subtess_pct_of_total": float(timing["subtess_pct_of_total"]),
                "ratio_e2e_vs_parent": ratio_e2e,
                "ratio_dispatch_vs_parent": ratio_disp,
            })
            print(
                f"       -> total={med_total:.2f} ms (subtess={med_subtess:.2f} ms "
                f"[{timing['subtess_pct_of_total']:.1f}%], dispatch={med_dispatch:.2f} ms) | "
                f"e2e={ratio_e2e:.2f}x, dispatch={ratio_disp:.2f}x {parent_elem}",
                flush=True,
            )

    return rows


def plot_error_vs_speed_summary(
    acc_rows: list[dict[str, Any]],
    rend_rows: list[dict[str, Any]],
    element_types: tuple[str, ...],
    subsample_levels: tuple[int, ...],
    out_path: pathlib.Path,
    field_key: str = "disp_3d_mag",
    ylabel: str = "Deformed 3D Displacement RMSE [px eq.] (6px crop)",
) -> None:
    if not acc_rows or not rend_rows:
        return

    rend_map = {
        (r["parent_elem"], r["sub_sample"], r["tess_label"]): r
        for r in rend_rows
    }
    acc_map = {
        (r["parent_elem"], r["sub_sample"], r["tess_label"]): r
        for r in acc_rows
        if r["frame_label"] == "deformed" and r["field"] == field_key
    }

    ncols = len(element_types)
    fig, axes = plt.subplots(1, ncols, figsize=(4.8 * ncols, 4.8), constrained_layout=True)
    if ncols == 1:
        axes = [axes]

    colors = plt.get_cmap("tab10")
    for ax, elem in zip(axes, element_types):
        for s_idx, ss in enumerate(subsample_levels):
            parent_r = rend_map.get((elem, ss, elem))
            if parent_r is None:
                continue
            pts_e2e: list[float] = []
            pts_disp: list[float] = []
            pts_y: list[float] = []
            pts_lbl: list[str] = []
            for r in rend_rows:
                if r["parent_elem"] != elem or r["sub_sample"] != ss or r["subtess_divs"] == 0:
                    continue
                acc_r = acc_map.get((elem, ss, r["tess_label"]))
                if acc_r is None:
                    continue
                pts_e2e.append(float(r["median_total_ms"]))
                pts_disp.append(float(r["median_dispatch_ms"]))
                pts_y.append(float(acc_r["rmse_px"]))
                pts_lbl.append(f"d{r['subtess_divs']}")
            if not pts_e2e:
                continue
            c = colors(s_idx)
            ax.plot(pts_e2e, pts_y, "-o", color=c, label=f"r_px={ss}x{ss} (E2E)")
            ax.plot(pts_disp, pts_y, ":s", color=c, alpha=0.65, markersize=4)
            ax.axvline(
                float(parent_r["median_total_ms"]),
                color=c,
                linestyle="--",
                alpha=0.5,
                linewidth=1.2,
            )
            for x_v, y_v, lbl in zip(pts_e2e, pts_y, pts_lbl):
                ax.annotate(lbl, (x_v, y_v), textcoords="offset points", xytext=(3, 3), fontsize=7)

        ax.axhline(1e-4, color="k", linestyle="-.", alpha=0.5, linewidth=1.0)
        ax.set_xscale("log")
        ax.set_yscale("log")
        ax.set_title(f"{elem} (dashed = native, dotted = no subtess)", fontsize=9.5)
        ax.set_xlabel("Median 2-Frame Time [ms]")
        ax.grid(True, which="both", alpha=0.25)
        ax.legend(fontsize=7.5)

    axes[0].set_ylabel(ylabel)
    fig.suptitle(
        "Zig In-Core Sub-tessellation Error vs. Render Time (1 Thread; dash-dot = 1e-4 px)",
        fontsize=11.5,
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=180)
    plt.close(fig)
    print(f"[out] Saved {out_path}", flush=True)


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
    parser.add_argument(
        "--view",
        choices=tuple(VIEW_PRESETS.keys()),
        default="faceon",
        help="Camera view preset ('faceon' = 0 deg pitch [default], 'tilted' = -18 deg pitch).",
    )
    parser.add_argument(
        "--elements",
        nargs="+",
        choices=ELEMENT_TYPES,
        default=list(ELEMENT_TYPES),
        help="Parent non-tri3 element types to benchmark (default: ELEMENT_TYPES constant).",
    )
    parser.add_argument(
        "--only",
        choices=("all", "acc", "rend"),
        default="all",
        help="Run both accuracy and render benchmarks (default) or only one.",
    )
    parser.add_argument(
        "--sub-samples",
        type=int,
        nargs="+",
        default=list(SUBSAMPLE_LEVELS),
        help="Pixel sub-sampling levels (default: SUBSAMPLE_LEVELS constant).",
    )
    parser.add_argument(
        "--subtess-divs",
        type=int,
        nargs="+",
        default=None,
        help="Override edge subdivision counts for all selected elements.",
    )
    parser.add_argument("--threads", type=int, default=THREADS)
    parser.add_argument("--smoke", action="store_true", help="Run the native and div2 Tri6 cases once")
    parser.add_argument("--out-dir", type=pathlib.Path)
    parser.add_argument("--bin-dir", type=pathlib.Path, default=BIN_DIR)
    parser.add_argument("--warmup", type=int, default=REND_WARMUP)
    parser.add_argument("--reps", type=int, default=REND_REPS)
    parser.add_argument("--compile", action="store_true", help="Force recompile benchmark binaries.")
    parser.add_argument("--save-images", action="store_true", help="Save BMP renders for all sub-samples.")
    args = parser.parse_args()
    if args.smoke:
        args.elements = ["tri6"]
        args.subtess_divs = [2]
        args.sub_samples = [1, 4]
        args.warmup = 0
        args.reps = 1

    cam_pitch_deg, fov_scale, out_dir_name = VIEW_PRESETS[args.view]
    out_root = args.out_dir.expanduser().resolve() if args.out_dir else ROOT / "out" / out_dir_name
    element_types = tuple(args.elements)
    subsample_levels = tuple(args.sub_samples)

    acc_bin, rend_bin = ensure_binaries(args.compile, args.bin_dir.expanduser().resolve())

    all_acc_full: list[dict[str, Any]] = []
    all_acc_crop: list[dict[str, Any]] = []
    all_rend_rows: list[dict[str, Any]] = []

    for elem in element_types:
        divs = (
            tuple(args.subtess_divs)
            if args.subtess_divs is not None
            else SUBTESS_DIVS_BY_ELEM[elem]
        )
        if args.only in ("all", "acc"):
            r_full, r_crop = run_accuracy_for_element(
                elem,
                acc_bin,
                divs,
                subsample_levels,
                args.threads,
                out_root,
                cam_pitch_deg=cam_pitch_deg,
                fov_scale=fov_scale,
                view_tag=args.view,
            )
            all_acc_full.extend(r_full)
            all_acc_crop.extend(r_crop)
        if args.only in ("all", "rend"):
            all_rend_rows.extend(
                run_render_for_element(
                    elem,
                    rend_bin,
                    divs,
                    subsample_levels,
                    args.threads,
                    args.warmup,
                    args.reps,
                    out_root,
                    save_images=args.save_images,
                    cam_pitch_deg=cam_pitch_deg,
                    fov_scale=fov_scale,
                    view_tag=args.view,
                )
            )

    tables_dir = out_root / "tables"
    if all_acc_full:
        write_csv(tables_dir / "accuracy_errors.csv", all_acc_full)
    if all_acc_crop:
        write_csv(tables_dir / "accuracy_errors_6pxsubsetcrop.csv", all_acc_crop)
    if all_rend_rows:
        write_csv(tables_dir / "render_timings.csv", all_rend_rows)
    if all_acc_crop and all_rend_rows:
        plot_error_vs_speed_summary(
            all_acc_crop,
            all_rend_rows,
            element_types,
            subsample_levels,
            out_root / "figs" / "summary_error_vs_speed_disp_6pxcrop.png",
            field_key="disp_3d_mag",
            ylabel="Deformed 3D Displacement RMSE [px eq.] (6px crop)",
        )
        plot_error_vs_speed_summary(
            all_acc_crop,
            all_rend_rows,
            element_types,
            subsample_levels,
            out_root / "figs" / "summary_error_vs_speed_pos_6pxcrop.png",
            field_key="pos_3d_mag",
            ylabel="Deformed 3D Position RMSE [px eq.] (6px crop)",
        )
        (out_root / "profile.txt").write_text("smoke\n" if args.smoke else "paper\n")


if __name__ == "__main__":
    main()

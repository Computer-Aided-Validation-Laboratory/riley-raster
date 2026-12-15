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

import argparse
import csv
import importlib.metadata
import os
import shutil
import subprocess
import sys
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.colors as mcolors
import matplotlib.pyplot as plt
import numpy as np
import pyvista as pv
from PIL import Image
from scipy.ndimage import binary_closing, distance_transform_edt
from scipy.spatial.transform import Rotation
from scipy.interpolate import LinearNDInterpolator
from scipy.spatial import Delaunay

from paper_const import PLOT_RESOLUTION_DPI, apply_paper_plot_style
from paper_run_common import ROOT, dicuq_dataset, new_run, write_version

apply_paper_plot_style(plt)

FIGS_TEX_NAME = "figs_cap_demo.tex"
TAB_GPG_TEX_NAME = "tab_dic_gpg.tex"
SUBFIGURE_WIDTH = "0.245\\textwidth"
SUBFIGURE_GAP = "0.01\\textwidth"
PNG_DPI = int(PLOT_RESOLUTION_DPI)
PANEL_COLORBAR_LABEL_SIZE = 30
PANEL_COLORBAR_TICK_SIZE = 24
PANEL_IMAGE_FIGSIZE = (7.6, 6.0)
PANEL_AX_RECT = [0.055, 0.08, 0.69, 0.84]
PANEL_CBAR_RECT = [0.76, 0.14, 0.03, 0.72]

CMAP = "coolwarm"
PANEL_FACE_COLOR = "white"
EDGE_COLOR = "#2f2f2f"
EDGE_WIDTH = 0.45

CAL_CAM0_PNG = "fig_cap_demo_cal_cam0.png"
CAL_CAM1_PNG = "fig_cap_demo_cal_cam1.png"
RENDER_CAM0_PNG = "fig_cap_demo_render_cam0.png"
RENDER_CAM1_PNG = "fig_cap_demo_render_cam1.png"
FE_UX_PNG = "fig_cap_demo_fe_ux.png"
FE_UY_PNG = "fig_cap_demo_fe_uy.png"
DIC_UX_PNG = "fig_cap_demo_dic_ux.png"
DIC_UY_PNG = "fig_cap_demo_dic_uy.png"

FIG_CAPTION = (
    "Capability demonstration for the \\texttt{Riley} stereo DIC-UQ workflow. Top row: "
    "synthetic stereo calibration target images for cameras 0 and 1. Second "
    "row: synthetic reference images of the perforated plate specimen for "
    "cameras 0 and 1. Third row: finite-element displacement fields on the "
    "specimen front face at the final frame. Bottom "
    "row: stereo-DIC displacements from the field of view at the final frame."
)


def save_matplotlib_figure(fig: plt.Figure, path: Path) -> None:
    fig.savefig(path, dpi=PNG_DPI, facecolor=PANEL_FACE_COLOR)


def export_bmp_as_png(src_path: Path, dst_path: Path) -> None:
    with Image.open(src_path) as image:
        image.save(dst_path)


def read_camera(path: Path) -> dict[str, float]:
    with path.open(newline="") as stream:
        rows = dict(csv.reader(stream))
    required_keys = (
        "pixels_x", "pixels_y", "pixel_size_x_m", "focal_length_m",
        "fx_px", "fy_px", "cx_px", "cy_px", "pos_x_m", "pos_y_m", "pos_z_m",
        "rot_alpha_z_deg", "rot_beta_y_deg", "rot_gamma_x_deg",
    )
    optional_keys = ("k1", "k2", "k3", "p1", "p2")
    out = {key: float(rows[key]) for key in required_keys}
    for key in optional_keys:
        if key in rows:
            out[key] = float(rows[key])
    return out


def run_stereo_dic(render_dir: Path, results_dir: Path, smoke: bool) -> tuple[Path, Path]:
    from pyvale import calib, dic

    reference = [render_dir / f"cam{camera}_frame0_field0.bmp" for camera in range(2)]
    deformed = [
        sorted(
            render_dir.glob(f"cam{camera}_frame*_field0.bmp"),
            key=lambda image: int(image.stem.split("_")[1].removeprefix("frame")),
        )[1:]
        for camera in range(2)
    ]
    if not deformed[0] or len(deformed[0]) != len(deformed[1]):
        raise ValueError(f"Missing synchronized deformed stereo frames in {render_dir}")

    cameras = [read_camera(render_dir / f"cam{camera}_data_opencv.csv") for camera in range(2)]
    rotations = [Rotation.from_euler("ZYX", [camera[f"rot_{name}_deg"] for name in
                                            ("alpha_z", "beta_y", "gamma_x")], degrees=True)
                 for camera in cameras]
    translations = [np.array([camera[f"pos_{axis}_m"] for axis in "xyz"]) * 1000.0
                    for camera in cameras]
    relative_rotation = rotations[1] * rotations[0].inv()
    relative_translation = translations[1] - relative_rotation.apply(translations[0])
    intrinsics = [
        calib.CamIntrinsics(
            fx=camera["fx_px"],
            fy=camera["fy_px"],
            fs=0.0,
            cx=camera["cx_px"],
            cy=camera["cy_px"],
            distortion=np.array(
                [
                    camera.get("k1", 0.0),
                    camera.get("k2", 0.0),
                    camera.get("p1", 0.0),
                    camera.get("p2", 0.0),
                    camera.get("k3", 0.0),
                ],
                dtype=np.float64,
            ),
        )
        for camera in cameras
    ]
    angles = relative_rotation.as_euler("ZYX", degrees=True)[::-1]
    calibration = calib.Calib(*intrinsics, translation=relative_translation, rotation=angles)
    results_dir.mkdir()
    calib.savetxt(calibration, results_dir / "calibration.csv")

    with Image.open(reference[0]) as image:
        values = np.asarray(image.convert("L"))
    subset_size = 21 if smoke else 51
    specimen = binary_closing(values != 128, iterations=3)
    clearance = distance_transform_edt(specimen)
    y, x = np.unravel_index(clearance.argmax(), clearance.shape)
    roi_mask = clearance > subset_size // 2
    dic.calculate_3d(
        reference=reference, deformed=deformed, calibration=calibration,
        roi_mask=roi_mask, seed=[(int(x), int(y))],
        subset_size=subset_size, subset_step=10, shape_function="QUAD",
        num_threads=4, output_basepath=results_dir, print_level=1,
    )
    return tuple(results_dir / f"dic_results_{image.stem}.csv"
                 for image in (reference[0], deformed[0][-1]))


def load_dic_displacements(
    reference: Path, final: Path,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    columns = ("subset_x", "subset_y", "stereo_x_mm", "stereo_y_mm")
    ref_rows, final_rows = (
        np.genfromtxt(path, delimiter=",", names=True)[list(columns)]
        for path in (reference, final)
    )
    if not (np.array_equal(ref_rows["subset_x"], final_rows["subset_x"])
            and np.array_equal(ref_rows["subset_y"], final_rows["subset_y"])):
        raise ValueError("DIC reference and deformed subset coordinates differ")

    x_ref = ref_rows["stereo_x_mm"]
    y_ref = -ref_rows["stereo_y_mm"]
    disp_x = final_rows["stereo_x_mm"] - x_ref
    disp_y = -final_rows["stereo_y_mm"] - y_ref
    valid = np.isfinite(x_ref) & np.isfinite(y_ref) & np.isfinite(disp_x) & np.isfinite(disp_y)
    return x_ref[valid], y_ref[valid], disp_x[valid], disp_y[valid]


def calc_panel_scale(clim: tuple[float, float]) -> tuple[float, int]:
    max_abs = max(abs(clim[0]), abs(clim[1]))
    if max_abs == 0.0:
        return 1.0, 0
    exponent = int(np.floor(np.log10(max_abs)))
    if abs(exponent) < 2:
        return 1.0, 0
    return 10.0 ** exponent, exponent


def scaled_panel_label(base_label: str, exponent: int) -> str:
    if exponent == 0:
        return base_label
    return f"{base_label} [$\\times 10^{{{exponent}}}$ mm]"


def make_panel_figure(
    aspect_ratio: float,
) -> tuple[plt.Figure, plt.Axes, plt.Axes]:
    h_fig = 5.5
    h_ax = 5.0
    h_bottom = 0.25

    w_left = 0.15
    w_ax = h_ax * aspect_ratio
    w_gap = 0.25
    w_cbar = 0.25
    w_text = 1.3

    w_fig = w_left + w_ax + w_gap + w_cbar + w_text

    ax_rect = [
        w_left / w_fig,
        h_bottom / h_fig,
        w_ax / w_fig,
        h_ax / h_fig,
    ]

    cax_rect = [
        (w_left + w_ax + w_gap) / w_fig,
        0.5 / h_fig,
        w_cbar / w_fig,
        4.5 / h_fig,
    ]

    fig = plt.figure(figsize=(w_fig, h_fig), facecolor=PANEL_FACE_COLOR)
    ax = fig.add_axes(ax_rect)
    cax = fig.add_axes(cax_rect)
    return fig, ax, cax


def save_panel_image_with_colorbar(
    image: np.ndarray,
    clim: tuple[float, float],
    scalar_title: str,
    out_path: Path,
    aspect_ratio: float,
) -> None:
    scale, exponent = calc_panel_scale(clim)
    fig, ax, cax = make_panel_figure(aspect_ratio)
    ax.imshow(image)
    ax.axis("off")

    norm = mcolors.Normalize(vmin=clim[0] / scale, vmax=clim[1] / scale)
    mappable = plt.cm.ScalarMappable(norm=norm, cmap=CMAP)
    mappable.set_array([])
    colorbar = fig.colorbar(mappable, cax=cax)
    colorbar.set_label(
        scaled_panel_label(scalar_title, exponent),
        fontsize=PANEL_COLORBAR_LABEL_SIZE,
    )
    colorbar.ax.tick_params(labelsize=PANEL_COLORBAR_TICK_SIZE)

    save_matplotlib_figure(fig, out_path)
    plt.close(fig)


def load_fe_front_face(dataset: Path) -> pv.PolyData:
    coords_mm = np.loadtxt(dataset / "coords.csv", delimiter=",") * 1000.0
    corners = np.rint(np.loadtxt(dataset / "connect.csv", delimiter=",")[:, :4]).astype(np.int64)
    foot = coords_mm[corners, 2]
    front = corners[np.isclose(foot, coords_mm[:, 2].max()).all(axis=1)]
    if not len(front):
        raise ValueError(f"No front-face quads found in {dataset}")
    faces = np.column_stack((np.full(len(front), 4, dtype=np.int64), front)).ravel()
    mesh = pv.PolyData(coords_mm, faces)
    for axis in "xy":
        displacement = np.loadtxt(dataset / f"field_disp_{axis}.csv", delimiter=",", usecols=-1)
        mesh.point_data[f"disp_{axis}_mm"] = displacement * 1000.0
    return mesh.clean()


def crop_to_content(image: np.ndarray) -> np.ndarray:
    non_white = np.any(image < 255, axis=-1)
    rows = np.any(non_white, axis=1)
    cols = np.any(non_white, axis=0)
    if not np.any(rows) or not np.any(cols):
        return image
    rmin, rmax = np.where(rows)[0][[0, -1]]
    cmin, cmax = np.where(cols)[0][[0, -1]]
    rmin = max(0, rmin - 2)
    rmax = min(image.shape[0] - 1, rmax + 2)
    cmin = max(0, cmin - 2)
    cmax = min(image.shape[1] - 1, cmax + 2)
    return image[rmin : rmax + 1, cmin : cmax + 1]


def render_fe_panel(
    front_face: pv.PolyData,
    scalar_name: str,
    scalar_title: str,
    clim: tuple[float, float],
    out_path: Path,
) -> None:
    plotter = pv.Plotter(off_screen=True, window_size=(2000, 1600))
    plotter.set_background(PANEL_FACE_COLOR)
    plotter.add_mesh(
        front_face,
        scalars=scalar_name,
        cmap=CMAP,
        clim=clim,
        show_edges=True,
        edge_color=EDGE_COLOR,
        line_width=EDGE_WIDTH,
        show_scalar_bar=False,
    )
    plotter.view_xy()
    plotter.enable_parallel_projection()
    plotter.camera.tight(view="xy", padding=0.015)
    screenshot = plotter.screenshot(return_img=True)
    plotter.close()

    cropped = crop_to_content(screenshot)
    fe_aspect_ratio = 25.0 / 35.0
    save_panel_image_with_colorbar(
        cropped,
        clim,
        scalar_title,
        out_path,
        fe_aspect_ratio,
    )


def build_dic_sample_mesh(
    x_ref: np.ndarray,
    y_ref: np.ndarray,
    disp_x: np.ndarray,
    disp_y: np.ndarray,
) -> tuple[pv.PolyData, np.ndarray]:
    points_xy = np.column_stack((x_ref, y_ref))
    delaunay = Delaunay(points_xy)
    keep_mask = ~mask_dic_triangles(points_xy, delaunay.simplices)
    simplices = delaunay.simplices[keep_mask]

    faces = np.hstack((
        np.full((simplices.shape[0], 1), 3, dtype=np.int64),
        simplices.astype(np.int64),
    )).ravel()
    points_3d = np.column_stack((x_ref, y_ref, np.zeros_like(x_ref)))

    mesh = pv.PolyData(points_3d, faces)
    mesh.point_data["disp_x_mm"] = disp_x
    mesh.point_data["disp_y_mm"] = disp_y
    return mesh.clean(), simplices


def sample_dic_to_regular_grid(
    dic_mesh: pv.PolyData,
    simplices: np.ndarray,
    x_ref: np.ndarray,
    y_ref: np.ndarray,
    values: np.ndarray,
    scalar_name: str,
    grid_cols: int = 700,
) -> tuple[np.ndarray, tuple[float, float]]:
    bounds = dic_mesh.bounds
    x_min, x_max, y_min, y_max = bounds[0], bounds[1], bounds[2], bounds[3]
    x_span = x_max - x_min
    y_span = y_max - y_min
    grid_rows = max(2, int(round(grid_cols * (y_span / x_span))))

    x_vec = np.linspace(x_min, x_max, grid_cols)
    y_vec = np.linspace(y_min, y_max, grid_rows)
    x_grid, y_grid = np.meshgrid(x_vec, y_vec, indexing="xy")
    z_grid = np.zeros_like(x_grid)

    sample_grid = pv.StructuredGrid(x_grid, y_grid, z_grid)
    sample_points = np.column_stack((
        x_grid.ravel(order="C"),
        y_grid.ravel(order="C"),
        z_grid.ravel(order="C"),
    ))
    containing_cells = np.asarray(dic_mesh.find_containing_cell(sample_points))
    valid_mask = (containing_cells >= 0).reshape(y_grid.shape)

    interpolator = LinearNDInterpolator(
        np.column_stack((x_ref, y_ref)),
        values,
        fill_value=np.nan,
    )
    sampled_vals = interpolator(x_grid, y_grid)
    sampled_vals[~valid_mask] = np.nan

    return sampled_vals, (x_min, x_max, y_min, y_max)


def render_dic_panel(
    dic_mesh: pv.PolyData,
    simplices: np.ndarray,
    x_ref: np.ndarray,
    y_ref: np.ndarray,
    values: np.ndarray,
    scalar_name: str,
    clim: tuple[float, float],
    scalar_title: str,
    out_path: Path,
) -> None:
    sampled_vals, extent = sample_dic_to_regular_grid(
        dic_mesh,
        simplices,
        x_ref,
        y_ref,
        values,
        scalar_name,
    )

    scale, exponent = calc_panel_scale(clim)
    aspect_ratio = (extent[1] - extent[0]) / (extent[3] - extent[2])
    fig, ax, cax = make_panel_figure(aspect_ratio)
    image = ax.imshow(
        sampled_vals / scale,
        origin="lower",
        extent=extent,
        cmap=CMAP,
        vmin=clim[0] / scale,
        vmax=clim[1] / scale,
        interpolation="nearest",
    )
    colorbar = fig.colorbar(image, cax=cax)
    colorbar.set_label(
        scaled_panel_label(scalar_title, exponent),
        fontsize=PANEL_COLORBAR_LABEL_SIZE,
    )
    colorbar.ax.tick_params(labelsize=PANEL_COLORBAR_TICK_SIZE)
    ax.set_aspect("equal")
    ax.axis("off")
    save_matplotlib_figure(fig, out_path)
    plt.close(fig)


def mask_dic_triangles(
    points_xy: np.ndarray,
    simplices: np.ndarray,
) -> np.ndarray:
    xs = points_xy[simplices, 0]
    ys = points_xy[simplices, 1]

    x_min = float(np.min(points_xy[:, 0]))
    x_max = float(np.max(points_xy[:, 0]))
    y_min = float(np.min(points_xy[:, 1]))
    y_max = float(np.max(points_xy[:, 1]))
    hole_radius = float(np.min(np.sqrt(points_xy[:, 0] * points_xy[:, 0] + points_xy[:, 1] * points_xy[:, 1])))
    hole_radius *= 0.995

    centroids_x = xs.mean(axis=1)
    centroids_y = ys.mean(axis=1)
    mid01_x = (xs[:, 0] + xs[:, 1]) * 0.5
    mid01_y = (ys[:, 0] + ys[:, 1]) * 0.5
    mid12_x = (xs[:, 1] + xs[:, 2]) * 0.5
    mid12_y = (ys[:, 1] + ys[:, 2]) * 0.5
    mid20_x = (xs[:, 2] + xs[:, 0]) * 0.5
    mid20_y = (ys[:, 2] + ys[:, 0]) * 0.5

    def outside_specimen(px: np.ndarray, py: np.ndarray) -> np.ndarray:
        outside_bounds = (px < x_min) | (px > x_max) | (py < y_min) | (py > y_max)
        inside_hole = (px * px + py * py) < (hole_radius * hole_radius)
        return outside_bounds | inside_hole

    return (
        outside_specimen(centroids_x, centroids_y) |
        outside_specimen(mid01_x, mid01_y) |
        outside_specimen(mid12_x, mid12_y) |
        outside_specimen(mid20_x, mid20_y)
    )


def combined_clim(fe_vals: np.ndarray, dic_vals: np.ndarray) -> tuple[float, float]:
    lower = float(min(np.nanmin(fe_vals), np.nanmin(dic_vals)))
    upper = float(max(np.nanmax(fe_vals), np.nanmax(dic_vals)))
    return (lower, upper)


def subfigure_block(file_name: str, caption: str, label: str) -> str:
    return (
        "\\begin{subfigure}[t]{" + SUBFIGURE_WIDTH + "}\n"
        "\\centering\n"
        f"\\includegraphics[width=\\linewidth]{{{file_name}}}\n"
        f"\\caption{{{caption}}}\n"
        f"\\label{{{label}}}\n"
        "\\end{subfigure}"
    )


def build_figs_tex() -> str:
    rows = [
        (
            subfigure_block(CAL_CAM0_PNG, "Cal target C0.", "fig:cap_demo_cal_cam0"),
            subfigure_block(CAL_CAM1_PNG, "Cal target C1.", "fig:cap_demo_cal_cam1"),
        ),
        (
            subfigure_block(RENDER_CAM0_PNG, "Specimen C0.", "fig:cap_demo_render_cam0"),
            subfigure_block(RENDER_CAM1_PNG, "Specimen C1.", "fig:cap_demo_render_cam1"),
        ),
        (
            subfigure_block(FE_UX_PNG, "FE $u_x$.", "fig:cap_demo_fe_ux"),
            subfigure_block(FE_UY_PNG, "FE $u_y$.", "fig:cap_demo_fe_uy"),
        ),
        (
            subfigure_block(DIC_UX_PNG, "Stereo DIC $u_x$.", "fig:cap_demo_dic_ux"),
            subfigure_block(DIC_UY_PNG, "Stereo DIC $u_y$.", "fig:cap_demo_dic_uy"),
        ),
    ]

    row_blocks = []
    for left_block, right_block in rows:
        row_blocks.append(
            "\\makebox[\\textwidth][c]{%\n"
            + left_block
            + "\n\\hspace{"
            + SUBFIGURE_GAP
            + "}\n"
            + right_block
            + "\n}"
        )

    body = "\n\\par\\medskip\n".join(row_blocks)
    return (
        "\\begin{figure}[htbp]\n"
        "\\centering\n"
        f"{body}\n"
        f"\\caption{{{FIG_CAPTION}}}\n"
        "\\label{fig:capability_demo}\n"
        "\\end{figure}\n"
    )


def build_gpg_table_tex(render_dir: Path, subset_size: int) -> str:
    pyvale_ver = importlib.metadata.version("pyvale")
    cameras = [read_camera(render_dir / f"cam{c}_data_opencv.csv") for c in range(2)]
    rotations = [
        Rotation.from_euler(
            "ZYX",
            [cam[f"rot_{name}_deg"] for name in ("alpha_z", "beta_y", "gamma_x")],
            degrees=True,
        )
        for cam in cameras
    ]
    translations = [
        np.array([cam[f"pos_{axis}_m"] for axis in "xyz"]) * 1000.0
        for cam in cameras
    ]
    rel_rot = rotations[1] * rotations[0].inv()
    rel_t = translations[1] - rel_rot.apply(translations[0])
    rel_t = np.where(np.abs(rel_t) < 1e-12, 0.0, rel_t)
    angles = rel_rot.as_euler("ZYX", degrees=True)[::-1]
    angles = np.where(np.abs(angles) < 1e-12, 0.0, angles)
    baseline = float(np.linalg.norm(rel_t))
    c0 = cameras[0]
    k1 = c0.get("k1", 0.0)
    dist_str = (
        f"$k_1 = {k1:g},\\; k_2 = k_3 = p_1 = p_2 = 0$"
        if abs(k1) > 0.0
        else "$k_1 = k_2 = k_3 = p_1 = p_2 = 0$"
    )
    return (
        "\\begin{table}[htbp]\n"
        "\\centering\n"
        "\\caption{Stereo DIC parameters used for the \\texttt{Riley} capability demonstration, "
        "following reporting guidelines of the International Digital Image Correlation Society "
        "(iDICs) Good Practice Guide \\cite{international_digital_image_correlation_society_good_2025}.}\n"
        "\\label{tab:dic_gpg_parameters}\n"
        "\\begin{tabular}{ll}\n"
        "\\toprule\n"
        "Parameter & Value / Details \\\\\n"
        "\\midrule\n"
        "\\multicolumn{2}{l}{\\textbf{Hardware \\& Imaging}} \\\\\n"
        "Camera & $2 \\times$ Simulated cameras (stereo pair) \\\\\n"
        f"Sensor resolution & ${int(round(c0['pixels_x']))} \\times {int(round(c0['pixels_y']))}$ pixels ($\\sim 5$ MPx) \\\\\n"
        f"Pixel size & ${c0['pixel_size_x_m'] * 1e6:.2f}~\\mu\\mathrm{{m}}$ \\\\\n"
        "Image format & 8-bit BMP \\\\\n"
        "\\midrule\n"
        "\\multicolumn{2}{l}{\\textbf{Intrinsics}} \\\\\n"
        f"Focal length $f_x, f_y$ & ${c0['focal_length_m'] * 1e3:.1f}$~mm (${c0['fx_px']:,.2f}$~px) \\\\\n"
        f"Principal point $(c_x, c_y)$ & $({c0['cx_px']:.1f}, {c0['cy_px']:.1f})$~px \\\\\n"
        "Skew $s$ & $0.0$~px \\\\\n"
        f"Distortion coefficients & {dist_str} \\\\\n"
        "\\midrule\n"
        "\\multicolumn{2}{l}{\\textbf{Extrinsics}} \\\\\n"
        "Standoff distance & $\\sim 500.0$~mm \\\\\n"
        f"Stereo baseline & ${baseline:.3f}$~mm \\\\\n"
        "Stereo angle & $20.0^\\circ$ \\\\\n"
        f"Relative translation $T_x, T_y, T_z$ & $[{rel_t[0]:.3f}, {rel_t[1]:.1f}, {rel_t[2]:.3f}]$~mm \\\\\n"
        f"Relative rotation $\\theta, \\phi, \\psi$ & $[{angles[0]:.1f}^\\circ, {angles[1]:.1f}^\\circ, {angles[2]:.1f}^\\circ]$ \\\\\n"
        "\\midrule\n"
        "\\multicolumn{2}{l}{\\textbf{Analysis}} \\\\\n"
        f"DIC Software & \\texttt{{pyvale}} v{pyvale_ver} \\cite{{hirst_pyvale_2026}} \\\\\n"
        "Match criterion & Zero-Normalized Sum of Squared Differences (ZNSSD) \\\\\n"
        "Shape function & Second-order (quadratic) \\\\\n"
        "Interpolation method & Bicubic b-spline \\\\\n"
        f"Subset size & ${subset_size} \\times {subset_size}$ pixels \\\\\n"
        "Step size & $10$ pixels \\\\\n"
        "\\bottomrule\n"
        "\\end{tabular}\n"
        "\\end{table}\n"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Render, reconstruct and plot the paper capability demonstration.")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--out-dir", type=Path, help="New directory for this run")
    parser.add_argument("--reuse-renders", type=Path, help="Reuse existing Zig renders in this run directory and re-run stereo DIC + plots")
    parser.add_argument("--reuse-run", type=Path, help="Reuse existing renders and stereo-dic results in this directory")
    parser.add_argument("--paper-dir", type=Path, help="Optional manuscript asset export")
    parser.add_argument("--dicuq-data", type=Path, help="Riley surface CSV dataset for the specimen")
    args = parser.parse_args()
    try:
        dataset = dicuq_dataset(args.dicuq_data, args.smoke)
    except FileNotFoundError as error:
        parser.error(str(error))

    if args.reuse_run is not None:
        run = args.reuse_run.resolve()
        cal_dir = run / "out" / "demo04_stereocal"
        render_dir = run / "out" / "demo03_dicuq"
        results_dir = run / "stereo-dic"
        cam0_frames = sorted(
            render_dir.glob("cam0_frame*_field0.bmp"),
            key=lambda image: int(image.stem.split("_")[1].removeprefix("frame")),
        )
        reference = results_dir / f"dic_results_{cam0_frames[0].stem}.csv"
        final = results_dir / f"dic_results_{cam0_frames[-1].stem}.csv"
        if not reference.is_file() or not final.is_file():
            raise FileNotFoundError(f"Expected DIC result files {reference.name} and {final.name} in {results_dir}")
    elif args.reuse_renders is not None:
        run = args.reuse_renders.resolve()
        cal_dir = run / "out" / "demo04_stereocal"
        render_dir = run / "out" / "demo03_dicuq"
        results_dir = run / "stereo-dic"
        if results_dir.exists():
            shutil.rmtree(results_dir)
        reference, final = run_stereo_dic(render_dir, results_dir, args.smoke)
        write_version(results_dir)
    else:
        optimize = "Debug" if args.smoke else "ReleaseFast"
        run = new_run(args.out_dir, "capability", args.smoke)
        for name in ("data", "texture"):
            (run / name).symlink_to(ROOT / name, target_is_directory=True)
        command = [
            "zig", "build", "paper-capability-renders", "-Dprecision=f64",
            "-Dsimd=on", f"-Doptimize={optimize}", f"-Dpaper-work-dir={run}",
        ]
        if args.smoke:
            command.append("-Dpaper-smoke=true")
        with (run / "build.log").open("w") as log:
            try:
                subprocess.run(
                    command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True,
                    env=dict(os.environ, RILEY_PAPER_FE_DIR=str(dataset)),
                )
            except subprocess.CalledProcessError:
                print(f"Capability renders failed. See {log.name}", file=sys.stderr)
                raise

        cal_dir = run / "out" / "demo04_stereocal"
        render_dir = run / "out" / "demo03_dicuq"
        results_dir = run / "stereo-dic"
        write_version(cal_dir)
        write_version(render_dir)
        reference, final = run_stereo_dic(render_dir, results_dir, args.smoke)
        write_version(results_dir)

    assets = run / "paper"
    assets.mkdir(exist_ok=True)
    for source, names in ((cal_dir, (CAL_CAM0_PNG, CAL_CAM1_PNG)),
                          (render_dir, (RENDER_CAM0_PNG, RENDER_CAM1_PNG))):
        for camera, name in enumerate(names):
            export_bmp_as_png(source / f"cam{camera}_frame0_field0.bmp", assets / name)
    x_ref, y_ref, dic_ux, dic_uy = load_dic_displacements(reference, final)
    dic_mesh, dic_simplices = build_dic_sample_mesh(x_ref, y_ref, dic_ux, dic_uy)

    print("Loading FE final-frame front face...")
    fe_front_face = load_fe_front_face(dataset)
    fe_ux = np.asarray(fe_front_face["disp_x_mm"])
    fe_uy = np.asarray(fe_front_face["disp_y_mm"])

    ux_clim = combined_clim(fe_ux, dic_ux)
    uy_clim = combined_clim(fe_uy, dic_uy)

    print("Rendering FE panels...")
    render_fe_panel(fe_front_face, "disp_x_mm", r"$u_x$", ux_clim, assets / FE_UX_PNG)
    render_fe_panel(fe_front_face, "disp_y_mm", r"$u_y$", uy_clim, assets / FE_UY_PNG)

    print("Rendering DIC panels...")
    render_dic_panel(
        dic_mesh,
        dic_simplices,
        x_ref,
        y_ref,
        dic_ux,
        "disp_x_mm",
        ux_clim,
        r"$u_x$",
        assets / DIC_UX_PNG,
    )
    render_dic_panel(
        dic_mesh,
        dic_simplices,
        x_ref,
        y_ref,
        dic_uy,
        "disp_y_mm",
        uy_clim,
        r"$u_y$",
        assets / DIC_UY_PNG,
    )

    (assets / FIGS_TEX_NAME).write_text(build_figs_tex())
    (assets / TAB_GPG_TEX_NAME).write_text(
        build_gpg_table_tex(render_dir, 21 if args.smoke else 51)
    )
    write_version(assets)
    if args.paper_dir:
        shutil.copytree(assets, args.paper_dir, dirs_exist_ok=True)
    print(f"Capability demonstration complete. Paper assets: {assets}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

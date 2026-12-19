#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate paper-ready table and convergence column figure for Benchmark 5 (face-on cylinder sub-tessellation)."""
from __future__ import annotations

import argparse
import csv
import os
import pathlib
import shutil
import subprocess
import sys

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import FormatStrFormatter, MaxNLocator
import numpy as np
from PIL import Image

from bench_common import repo_root
from paper_const import PAPER_DIR, PLOT_RESOLUTION_DPI, apply_paper_plot_style
from paper_run_common import PAPER_CYLINDER_RUN_DIR

apply_paper_plot_style(plt)

ROOT = repo_root()

# --------------------------------------------------------------------------------------
# Configuration CONSTANTS
# --------------------------------------------------------------------------------------
DATA_ROOT: pathlib.Path = ROOT / "out" / "bench5_cylinder_tess_faceon"

ELEMENT_ORDER: tuple[str, ...] = ("tri6", "quad4", "quad8", "quad9")
DISP_RMSE_TARGET_PX: float = 1.0e-4

# Curated subset of edge divisions per element type to show accuracy/performance trends cleanly
# (0 denotes the native higher-order parent element).
TABLE_DIVS_BY_ELEM: dict[str, tuple[int, ...]] = {
    "tri6": (0, 2, 64, 80),
    "quad4": (0, 2, 32, 44),
    "quad8": (0, 2, 64, 104),
    "quad9": (0, 2, 64, 112),
}

# Column figure (modelled on paper_verif_3.py SSAA convergence figure):
# Top: deformed tri6 reference render
# Middle: signed disp_y difference maps [px] in descending refinement order
# Bottom: deformed tri3 render at div2
FIG_ELEM: str = "tri6"
FIG_DIFF_DIVS_DESC: tuple[int, ...] = (80, 32, 2)
FIG_DIFF_SUBSAMPLE: int = 4
FIG_DIFF_FIELD_KEY: str = "disp_y_px"
FIG_CROP_MARGIN_PX: int = 60

FIG_TILE_WIDTH: str = "0.27\\textwidth"
DIFF_FIG_SIZE: tuple[float, float] = (3.2, 2.2)
DIFF_CBAR_TICK_SIZE: float = 17.0
PLOT_DPI: float = float(PLOT_RESOLUTION_DPI)

TABLE_CAPTION_TEMPLATE: str = (
    "Higher-order native Newton solver versus \\texttt{{tri3}} sub-tessellation accuracy "
    "(6-pixel cropped deformed RMSE) and end-to-end render performance ({threads_desc}, "
    "median of {reps} repetitions) across increasing edge subdivisions $d$ targeting "
    "$10^{{-4}}$~px displacement accuracy. Bold entries mark the first subdivision level "
    "achieving displacement $\\text{{RMSE}} < 10^{{-4}}$~px; Ratio is end-to-end render "
    "time relative to the native parent element."
)
TABLE_LABEL: str = "tab:bench5_cyl_subtess"

FIG_CAPTION: str = (
    "Sub-tessellation convergence for the deformed face-on \\texttt{tri6} cylinder. "
    "The native \\texttt{tri6} speckle "
    "render is shown at the top, followed by signed axial displacement ($u_y$) difference "
    "maps in pixel-equivalent units [px] under a 6-pixel boundary crop ($r_{\\mathrm{px}}=4\\times 4$) "
    "in descending edge-subdivision order ($d=80, 32, 2$), and the coarsest "
    "\\texttt{tri3} sub-tessellated speckle render ($d=2$) at the bottom."
)
FIG_LABEL: str = "fig:bench5_cyl_subtess_conv"


def load_csv_rows(path: pathlib.Path) -> list[dict[str, str]]:
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def tris_per_parent(parent_elem: str, divs: int) -> int:
    if divs == 0:
        return 1
    if parent_elem == "tri6":
        return divs * divs
    return 2 * divs * divs


def tess_label(parent_elem: str, divs: int) -> str:
    if divs == 0:
        return parent_elem
    return f"div{divs}_{tris_per_parent(parent_elem, divs)}x"


def fmt_int_tex(val: int) -> str:
    return f"{val:,}".replace(",", "{,}")


def fmt_sci_tex(val: float) -> str:
    if val == 0.0:
        return "0"
    exp = int(np.floor(np.log10(abs(val))))
    mant = val / (10.0**exp)
    if mant >= 9.995:
        mant /= 10.0
        exp += 1
    return f"{mant:.2f}\\times 10^{{{exp}}}"


def ensure_faceon_data(
    data_root: pathlib.Path, force_run: bool, diff_divs: tuple[int, ...], smoke: bool,
) -> None:
    acc_crop_csv = data_root / "tables" / "accuracy_errors_6pxsubsetcrop.csv"
    tim_csv = data_root / "tables" / "render_timings.csv"
    sample_npz = [
        data_root
        / "acc"
        / f"diff_faceon_{FIG_ELEM}_{tess_label(FIG_ELEM, d)}_ss{FIG_DIFF_SUBSAMPLE}_deformed.npz"
        for d in diff_divs
    ]
    if not force_run and all(path.is_file() for path in (acc_crop_csv, tim_csv, *sample_npz)):
        return
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "bench_cylinder_tess.py"),
        "--view",
        "faceon",
        "--out-dir",
        str(data_root),
    ]
    if smoke:
        cmd.append("--smoke")
    print(f"[bench5] Running face-on benchmark: {' '.join(cmd)}", flush=True)
    subprocess.run(cmd, cwd=ROOT, check=True)


def build_table_tex(
    acc_crop_rows: list[dict[str, str]],
    timing_rows: list[dict[str, str]],
    *,
    smoke: bool = False,
) -> str:
    acc_map: dict[tuple[str, int, int, str, str], dict[str, str]] = {
        (
            r["parent_elem"],
            int(r["subtess_divs"]),
            int(r["sub_sample"]),
            r["frame_label"],
            r["field"],
        ): r
        for r in acc_crop_rows
    }
    tim_map: dict[tuple[str, int, int], dict[str, str]] = {
        (
            r["parent_elem"],
            int(r["subtess_divs"]),
            int(r["sub_sample"]),
        ): r
        for r in timing_rows
    }

    body_lines: list[str] = []
    elements = (FIG_ELEM,) if smoke else ELEMENT_ORDER
    for elem_idx, elem in enumerate(elements):
        divs_list = (0, 2) if smoke else TABLE_DIVS_BY_ELEM[elem]
        first_disp_hit: int | None = None
        first_coord_hit: int | None = None
        for d in divs_list:
            if d == 0:
                continue
            if first_disp_hit is None:
                disp_rmse = float(acc_map[(elem, d, 4, "deformed", "disp_3d_mag")]["rmse_px"])
                if disp_rmse < DISP_RMSE_TARGET_PX:
                    first_disp_hit = d
            if first_coord_hit is None:
                coord_rmse = float(acc_map[(elem, d, 4, "deformed", "pos_3d_mag")]["rmse_px"])
                if coord_rmse < DISP_RMSE_TARGET_PX:
                    first_coord_hit = d

        for row_idx, d in enumerate(divs_list):
            t1 = tim_map[(elem, d, 1)]
            t4 = tim_map[(elem, d, 4)]
            eff_elems = int(t1["eff_elems"])
            mpx1 = float(t1["median_mpx_per_s"])
            rat1 = float(t1["ratio_e2e_vs_parent"])
            mpx4 = float(t4["median_mpx_per_s"])
            rat4 = float(t4["ratio_e2e_vs_parent"])

            elem_cell = f"\\texttt{{{elem}}}" if d == 0 else "\\texttt{tri3}"
            is_disp_hit = d == first_disp_hit and d != 0
            is_coord_hit = d == first_coord_hit and d != 0

            if d == 0:
                d_cell = "native"
                coord_rmse_cell = "0"
                disp_rmse_cell = "0"
                rat1_cell = "1.00$\\times$"
                rat4_cell = "1.00$\\times$"
            else:
                pos_r = acc_map[(elem, d, 4, "deformed", "pos_3d_mag")]
                disp_r = acc_map[(elem, d, 4, "deformed", "disp_3d_mag")]
                coord_rmse_v = fmt_sci_tex(float(pos_r["rmse_px"]))
                disp_rmse_v = fmt_sci_tex(float(disp_r["rmse_px"]))

                coord_rmse_cell = f"${coord_rmse_v}$"
                disp_rmse_cell = f"$\\mathbf{{{disp_rmse_v}}}$" if is_disp_hit else f"${disp_rmse_v}$"

                if is_disp_hit:
                    d_cell = f"\\textbf{{{d}}}"
                    rat1_cell = f"\\textbf{{{rat1:.2f}$\\times$}}"
                    rat4_cell = f"\\textbf{{{rat4:.2f}$\\times$}}"
                else:
                    d_cell = str(d)
                    rat1_cell = f"{rat1:.2f}$\\times$"
                    rat4_cell = f"{rat4:.2f}$\\times$"

            elems_cell = f"\\textbf{{{fmt_int_tex(eff_elems)}}}" if is_disp_hit else fmt_int_tex(eff_elems)
            body_lines.append(
                f"{elem_cell} & {d_cell} & {elems_cell} & "
                f"{coord_rmse_cell} & {disp_rmse_cell} & "
                f"{mpx1:.2f} & {rat1_cell} & {mpx4:.2f} & {rat4_cell} \\\\"
            )

        if elem_idx < len(elements) - 1:
            body_lines.append("\\midrule")

    body = "\n".join(body_lines)
    threads = int(timing_rows[0]["threads"])
    reps = int(timing_rows[0]["reps"])
    threads_desc = "single-threaded" if threads == 1 else f"{threads}-threaded"
    table_caption = TABLE_CAPTION_TEMPLATE.format(threads_desc=threads_desc, reps=reps)
    if smoke:
        table_caption += " Reduced smoke workload."
    return (
        "\\begin{table}[htbp]\n"
        "\\centering\n"
        "\\setlength{\\tabcolsep}{4pt}\n"
        f"\\caption{{{table_caption}}}\n"
        f"\\label{{{TABLE_LABEL}}}\n"
        "\\begin{tabular}{@{}lrrrrrrrr@{}}\n"
        "\\toprule\n"
        " & & & \\multicolumn{2}{c}{\\shortstack{Deformed RMSE\\\\(6-px crop) [px]}} & "
        "\\multicolumn{2}{c}{$r_{\\mathrm{px}}=1\\times 1$} & "
        "\\multicolumn{2}{c}{$r_{\\mathrm{px}}=4\\times 4$} \\\\\n"
        "\\cmidrule(lr){4-5} \\cmidrule(lr){6-7} \\cmidrule(lr){8-9}\n"
        "Elem. & $d$ & Elements & Coord & Disp & "
        "MPx/s & Ratio & MPx/s & Ratio \\\\\n"
        "\\midrule\n"
        f"{body}\n"
        "\\bottomrule\n"
        "\\end{tabular}\n"
        "\\end{table}\n"
    )


def compute_crop_bbox(mask: np.ndarray, margin_px: int) -> tuple[int, int, int, int]:
    ys, xs = np.nonzero(mask)
    if ys.size == 0:
        return 0, mask.shape[0], 0, mask.shape[1]
    h, w = mask.shape
    y0 = max(0, int(ys.min()) - margin_px)
    y1 = min(h, int(ys.max()) + 1 + margin_px)
    x0 = max(0, int(xs.min()) - margin_px)
    x1 = min(w, int(xs.max()) + 1 + margin_px)
    return y0, y1, x0, x1


def save_cropped_render_png(
    src_bmp: pathlib.Path,
    bbox: tuple[int, int, int, int],
    dst_png: pathlib.Path,
) -> None:
    y0, y1, x0, x1 = bbox
    with Image.open(src_bmp) as img:
        arr = np.asarray(img)
    cropped = arr[y0:y1, x0:x1]
    dst_png.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(cropped).save(
        dst_png,
        format="PNG",
        optimize=True,
        dpi=(int(PLOT_DPI), int(PLOT_DPI)),
    )
    fig, ax = plt.subplots(figsize=DIFF_FIG_SIZE, constrained_layout=False)
    ax.imshow(cropped, cmap="gray", vmin=0, vmax=255, aspect="equal")
    ax.set_axis_off()
    fig.subplots_adjust(left=0.0, right=1.0, bottom=0.0, top=1.0)
    fig.savefig(
        dst_png.with_suffix(".svg"),
        bbox_inches="tight",
        pad_inches=0.0,
    )
    plt.close(fig)


def save_diff_panel_png(
    diff_px: np.ndarray,
    bbox: tuple[int, int, int, int],
    dst_png: pathlib.Path,
) -> None:
    y0, y1, x0, x1 = bbox
    cropped = diff_px[y0:y1, x0:x1]
    finite = cropped[np.isfinite(cropped)]
    vmax = float(np.max(np.abs(finite))) if finite.size > 0 else 1.0
    if vmax == 0.0:
        vmax = 1.0

    cmap = plt.get_cmap("RdBu_r").copy()
    cmap.set_bad(color="white")

    dst_png.parent.mkdir(parents=True, exist_ok=True)
    fig, ax = plt.subplots(figsize=DIFF_FIG_SIZE, constrained_layout=False)
    im = ax.imshow(
        cropped,
        origin="upper",
        cmap=cmap,
        vmin=-vmax,
        vmax=vmax,
        interpolation="none",
        aspect="equal",
    )
    ax.set_axis_off()
    cbar = fig.colorbar(im, ax=ax, fraction=0.048, pad=0.025)
    cbar.locator = MaxNLocator(nbins=5)
    if vmax < 1.0e-2:
        cbar.formatter = FormatStrFormatter("%.1e")
    else:
        cbar.formatter = FormatStrFormatter("%.3f")
    cbar.update_ticks()
    cbar.ax.tick_params(labelsize=DIFF_CBAR_TICK_SIZE)
    fig.subplots_adjust(left=0.01, right=0.88, bottom=0.01, top=0.99)
    fig.savefig(
        dst_png,
        dpi=PLOT_DPI,
        bbox_inches="tight",
        pad_inches=0.01,
    )
    fig.savefig(
        dst_png.with_suffix(".svg"),
        bbox_inches="tight",
        pad_inches=0.01,
    )
    plt.close(fig)


def subfigure_block(file_name: str, width_str: str, label: str) -> str:
    return (
        f"\\begin{{subfigure}}[c]{{{width_str}}}\n"
        "\\centering\n"
        f"\\includegraphics[width=\\linewidth]{{{file_name}}}\n"
        "\\caption{}\n"
        f"\\label{{{label}}}\n"
        "\\end{subfigure}"
    )


def render_subfigure_block(file_name: str, width_str: str, label: str) -> str:
    return (
        f"\\begin{{subfigure}}[c]{{{width_str}}}\n"
        "\\centering\n"
        f"\\includegraphics[width=0.78\\linewidth]{{{file_name}}}\n"
        "\\caption{}\n"
        f"\\label{{{label}}}\n"
        "\\end{subfigure}"
    )


def build_column_figure_tex(diff_divs: tuple[int, ...] = FIG_DIFF_DIVS_DESC) -> str:
    low_div = diff_divs[-1]
    row_lines = [
        "\\makecell[c]{Ref.\\\\\\texttt{" + FIG_ELEM + "}} & "
        + render_subfigure_block(
            "fig_bench5_cyl_ref_tri6.png",
            FIG_TILE_WIDTH,
            "fig:bench5_cyl_ref_tri6",
        )
        + " \\\\",
    ]

    for d in diff_divs:
        row_lines.append(
            f"\\makecell[c]{{Diff.\\\\$d={d}$}} & "
            + subfigure_block(
                f"fig_bench5_cyl_diff_div{d}.png",
                FIG_TILE_WIDTH,
                f"fig:bench5_cyl_diff_div{d}",
            )
            + " \\\\"
        )

    row_lines.append(
        f"\\makecell[c]{{Render\\\\\\texttt{{tri3}} ($d={low_div}$)}} & "
        + render_subfigure_block(
            f"fig_bench5_cyl_render_div{low_div}.png",
            FIG_TILE_WIDTH,
            f"fig:bench5_cyl_render_div{low_div}",
        )
        + " \\\\"
    )

    rows_tex = "\n".join(row_lines)
    caption = FIG_CAPTION if diff_divs == FIG_DIFF_DIVS_DESC else (
        r"Deformed face-on \texttt{tri6} cylinder with the reduced $d=2$ smoke workload."
    )
    return (
        "\\begin{figure}[htbp]\n"
        "\\centering\n"
        "\\begin{tabular}{cc}\n"
        f"{rows_tex}\n"
        "\\end{tabular}\n"
        f"\\caption{{{caption}}}\n"
        f"\\label{{{FIG_LABEL}}}\n"
        "\\end{figure}\n"
    )


def export_column_figure_assets(
    data_root: pathlib.Path, out_dir: pathlib.Path, diff_divs: tuple[int, ...] = FIG_DIFF_DIVS_DESC,
) -> list[pathlib.Path]:
    acc_dir = data_root / "acc"
    renders_dir = data_root / "renders"

    first_npz_path = (
        acc_dir
        / f"diff_faceon_{FIG_ELEM}_{tess_label(FIG_ELEM, diff_divs[0])}_ss{FIG_DIFF_SUBSAMPLE}_deformed.npz"
    )
    with np.load(first_npz_path) as data:
        bbox = compute_crop_bbox(data["both_full"], FIG_CROP_MARGIN_PX)

    created: list[pathlib.Path] = []

    ref_bmp = renders_dir / f"render_cyl_faceon_{FIG_ELEM}_{FIG_ELEM}_ss1_deformed.bmp"
    ref_png = out_dir / "fig_bench5_cyl_ref_tri6.png"
    save_cropped_render_png(ref_bmp, bbox, ref_png)
    created.extend([ref_png, ref_png.with_suffix(".svg")])

    low_div = diff_divs[-1]
    low_bmp = renders_dir / f"render_cyl_faceon_{FIG_ELEM}_{tess_label(FIG_ELEM, low_div)}_ss1_deformed.bmp"
    low_png = out_dir / f"fig_bench5_cyl_render_div{low_div}.png"
    save_cropped_render_png(low_bmp, bbox, low_png)
    created.extend([low_png, low_png.with_suffix(".svg")])

    for d in diff_divs:
        npz_path = (
            acc_dir
            / f"diff_faceon_{FIG_ELEM}_{tess_label(FIG_ELEM, d)}_ss{FIG_DIFF_SUBSAMPLE}_deformed.npz"
        )
        with np.load(npz_path) as data:
            diff_arr = data[FIG_DIFF_FIELD_KEY]
        diff_png = out_dir / f"fig_bench5_cyl_diff_div{d}.png"
        save_diff_panel_png(diff_arr, bbox, diff_png)
        created.extend([diff_png, diff_png.with_suffix(".svg")])

    return created


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    batch_root = os.environ.get("RILEY_PAPER_BENCH_ROOT")
    parser.add_argument(
        "--data-dir",
        type=pathlib.Path,
        default=pathlib.Path(batch_root) / PAPER_CYLINDER_RUN_DIR if batch_root else DATA_ROOT,
        help="Face-on cylinder benchmark output directory.",
    )
    parser.add_argument(
        "--out-dir",
        type=pathlib.Path,
        help="Directory for generated paper .tex tables and figure assets.",
    )
    parser.add_argument(
        "--paper-dir",
        type=pathlib.Path,
        default=PAPER_DIR,
        help=f"Manuscript directory to export .tex and figures into (default: {PAPER_DIR}).",
    )
    parser.add_argument(
        "--no-paper-export",
        action="store_true",
        help="Skip copying generated assets into --paper-dir.",
    )
    parser.add_argument(
        "--run-bench",
        action="store_true",
        help="Force re-running bench_cylinder_tess.py --view faceon before exporting.",
    )
    args = parser.parse_args()

    data_root = args.data_dir.resolve()
    out_dir = args.out_dir.resolve() if args.out_dir else data_root / "paper"
    out_dir.mkdir(parents=True, exist_ok=True)

    profile = data_root / "profile.txt"
    smoke = profile.is_file() and profile.read_text().strip() == "smoke"
    diff_divs = (2,) if smoke else FIG_DIFF_DIVS_DESC
    ensure_faceon_data(data_root, args.run_bench, diff_divs, smoke)

    acc_crop_rows = load_csv_rows(data_root / "tables" / "accuracy_errors_6pxsubsetcrop.csv")
    timing_rows = load_csv_rows(data_root / "tables" / "render_timings.csv")

    tab_tex = build_table_tex(acc_crop_rows, timing_rows, smoke=smoke)
    tab_path = out_dir / "tabs_bench5.tex"
    tab_path.write_text(tab_tex)
    print(f"[out] Wrote {tab_path}", flush=True)

    fig_assets = export_column_figure_assets(data_root, out_dir, diff_divs)
    figs_tex = build_column_figure_tex(diff_divs)
    figs_path = out_dir / "figs_bench5.tex"
    figs_path.write_text(figs_tex)
    print(f"[out] Wrote {figs_path}", flush=True)
    for asset in fig_assets:
        print(f"[out] Wrote {asset}", flush=True)

    if not args.no_paper_export and args.paper_dir is not None:
        paper_dir = args.paper_dir.expanduser().resolve()
        paper_dir.mkdir(parents=True, exist_ok=True)
        for src in [tab_path, figs_path, *fig_assets]:
            shutil.copy2(src, paper_dir / src.name)
        print(f"[out] Copied {len(fig_assets) + 2} paper assets to {paper_dir}", flush=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

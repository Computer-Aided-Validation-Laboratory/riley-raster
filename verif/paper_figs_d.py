#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Render the Case D rabbit sub-sampling panels and RMSE convergence plots."""

from pathlib import Path
from tempfile import TemporaryDirectory

import matplotlib
matplotlib.use("Agg")
from matplotlib.style import context
import matplotlib.pyplot as plt
import numpy as np
from PIL import Image

from common import Case, camera, mesh, preflight
import paper_captions as cap
from paper_figs_common import finalize_bundle, parse_args
from rabbits import load, place
import verif_params as p


LOWRES_MESH = "tri6"
FIG6_DIFF_SS = (16, 4, 1)
FIG_TILE_WIDTH = r"0.245\textwidth"
LINE_PLOT_WIDTH = r"0.48\textwidth"
PLOT_SIZE = (4.2, 3.0)
PLOT_DPI = 300
FONT_LABEL = 15
FONT_TICK = 14
FONT_LEGEND = 13
DIFF_FIG_SIZE = (3.2, 2.0)
DIFF_CBAR_TICK_SIZE = 15
CHECKER_CELLS_ACROSS = 12.0
CHECKER_ANGLE_DEG = 30.0
CHECKER_LEVELS = (0.0, 1.0)
CHECKER_BACKGROUND = 0.5
MPL_STYLE = Path(__file__).with_name("paper.mplstyle")


def add_shader(item, xyz, shader_kind):
    if shader_kind != "checker":
        return item
    span = float(np.ptp(xyz[:, 0]))
    scale = CHECKER_CELLS_ACROSS / span
    xy = xyz[:, :2] - 0.5 * (xyz[:, :2].min(axis=0) + xyz[:, :2].max(axis=0))
    theta = np.deg2rad(CHECKER_ANGLE_DEG)
    c, s = np.cos(theta), np.sin(theta)
    rot = np.array([[c, -s], [s, c]])
    uvs = (xy @ rot.T) * scale
    return dict(
        item,
        shader_kind="checker",
        checker_scale=[1.0, 1.0],
        checker_levels=list(CHECKER_LEVELS),
        uvs=uvs.tolist(),
    )


def save_render_png(image, dst_path):
    arr = np.clip(np.rint(image * 255.0), 0, 255).astype(np.uint8)
    Image.fromarray(arr, mode="L").save(dst_path, format="PNG", optimize=True)


@context(MPL_STYLE)
def save_diff_png(diff_gl, dst_path):
    finite = diff_gl[np.isfinite(diff_gl)]
    vmax = float(np.max(np.abs(finite))) if finite.size else 1.0
    if vmax == 0.0:
        vmax = 1.0
    fig, ax = plt.subplots(figsize=DIFF_FIG_SIZE, constrained_layout=False)
    im = ax.imshow(
        diff_gl,
        origin="upper",
        cmap="RdBu_r",
        vmin=-vmax,
        vmax=vmax,
        interpolation="none",
        aspect="equal",
    )
    ax.set_axis_off()
    cbar = fig.colorbar(im, ax=ax, fraction=0.05, pad=0.02)
    cbar.ax.tick_params(labelsize=DIFF_CBAR_TICK_SIZE)
    fig.subplots_adjust(left=0.01, right=0.90, bottom=0.01, top=0.99)
    fig.savefig(dst_path, dpi=PLOT_DPI, bbox_inches="tight", pad_inches=0.02)
    plt.close(fig)


@context(MPL_STYLE)
def save_rmse_plot(rmse_data, dst_path):
    fig, ax = plt.subplots(figsize=PLOT_SIZE, constrained_layout=False)
    x_ticks = sorted({ss for entries in rmse_data.values() for ss, _ in entries})
    x_pos = {ss: idx for idx, ss in enumerate(x_ticks)}
    for element in p.ELEMENTS:
        entries = rmse_data[element]
        ax.plot(
            [x_pos[ss] for ss, _ in entries],
            [rmse for _, rmse in entries],
            marker="o",
            linewidth=1.8,
            markersize=4.5,
            label=rf"\texttt{{{element}}}",
        )
    ax.set_xticks(range(len(x_ticks)), [str(ss) for ss in x_ticks])
    ax.set_xlabel(r"Pixel sub-sampling, $r_{\mathrm{px}}$", fontsize=FONT_LABEL)
    ax.set_ylabel("RMSE [GL]", fontsize=FONT_LABEL)
    ax.tick_params(labelsize=FONT_TICK)
    ax.grid(True, which="both", alpha=0.3)
    ax.legend(fontsize=FONT_LEGEND, frameon=True)
    fig.subplots_adjust(left=0.18, right=0.98, bottom=0.18, top=0.94)
    fig.savefig(dst_path, dpi=PLOT_DPI, bbox_inches="tight", pad_inches=0.02)
    plt.close(fig)


def subfigure_block(file_name, width_str, label, *, inner_width=r"\linewidth"):
    return (
        rf"\begin{{subfigure}}[c]{{{width_str}}}" "\n"
        r"\centering" "\n"
        rf"\includegraphics[width={inner_width}]{{{file_name}}}" "\n"
        r"\caption{}" "\n"
        rf"\label{{{label}}}" "\n"
        r"\end{subfigure}"
    )


def figure_tex(ss_levels):
    descending = sorted(ss_levels, reverse=True)
    highest, lowest = descending[0], descending[-1]
    selected_diffs = [ss for ss in FIG6_DIFF_SS if ss in ss_levels and ss != highest]
    rows = [
        rf"\makecell[c]{{Ref.\\$r_{{\mathrm{{px}}}}={highest}$}} & "
        + subfigure_block("verif_d_fig_ssaa_high.png", FIG_TILE_WIDTH, "fig:verifd_ssaa_high", inner_width=r"0.8\linewidth")
        + r" \\"
    ]
    for ss in selected_diffs:
        rows.append(
            rf"\makecell[c]{{Diff.\\$r_{{\mathrm{{px}}}}={ss}$}} & "
            + subfigure_block(f"verif_d_fig_ssaa{ss}_diff.png", FIG_TILE_WIDTH, f"fig:verifd_ssaa{ss}_diff")
            + r" \\"
        )
    rows.append(
        rf"\makecell[c]{{Render.\\$r_{{\mathrm{{px}}}}={lowest}$}} & "
        + subfigure_block("verif_d_fig_ssaa_low.png", FIG_TILE_WIDTH, "fig:verifd_ssaa_low", inner_width=r"0.8\linewidth")
        + r" \\"
    )
    lowres_fig = "\n".join([
        r"\begin{figure}[!htbp]",
        r"\centering",
        r"\begin{tabular}{cc}",
        *rows,
        r"\end{tabular}",
        rf"\caption{{{cap.D_FIG_SUBSAMPLING}}}",
        r"\label{fig:verification_case_d_lowres}",
        r"\end{figure}",
    ])
    rmse_fig = "\n".join([
        r"\begin{figure}[!htbp]",
        r"\centering",
        rf"\includegraphics[width={LINE_PLOT_WIDTH}]{{verif_d_fig_rmse_line_plot_highres.png}}",
        rf"\caption{{{cap.D_FIG_RMSE}}}",
        r"\label{fig:verification_case_d_rmse}",
        r"\end{figure}",
    ])
    return lowres_fig + "\n\n" + rmse_fig + "\n"


def parse_d_args():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    from paper_figs_common import OUTPUT, PAPER_DIR
    parser.add_argument("--paper-dir", type=Path, default=PAPER_DIR)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--no-sync-paper", action="store_false", dest="sync_paper")
    parser.add_argument("--shader", choices=("constant", "checker"), default="checker")
    parser.add_argument("--max-ss", type=int, default=max(p.D_SS))
    return parser.parse_args()


def main():
    args = parse_d_args()
    preflight(("D",))
    ss_levels = tuple(2**k for k in range(int(np.log2(args.max_ss)) + 1))
    highest = max(ss_levels)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    # Remove any stale diff panels from previous SS selections.
    for old in output.glob("verif_d_fig_ssaa*_diff.png"):
        old.unlink()
    rmse_by_size = {size: {} for size in p.D_SIZES}

    bg = CHECKER_BACKGROUND if args.shader == "checker" else 0.0
    with TemporaryDirectory(prefix="riley-paper-d-") as work:
        case = Case("D", False, Path(work))
        for element in p.ELEMENTS:
            xyz, connect = load("riley", element)
            for size in p.D_SIZES:
                base_mesh = add_shader(mesh(element, xyz, connect), xyz, args.shader)
                meshes, _ = place([base_mesh], size, p.D_FOV_SCALE)
                ref_cam = dict(camera(size=size, ss=highest), background_value=bg)
                ref = case.image(meshes, ref_cam)[0]
                entries = []
                for ss in ss_levels[:-1]:
                    cam = dict(camera(size=size, ss=ss), background_value=bg)
                    img = case.image(meshes, cam)[0]
                    diff_gl = (img - ref) * 255.0
                    entries.append((ss, float(np.sqrt(np.mean(diff_gl * diff_gl)))))
                    if element == LOWRES_MESH and size == p.D_SIZES[0]:
                        if ss in FIG6_DIFF_SS:
                            save_diff_png(diff_gl, output / f"verif_d_fig_ssaa{ss}_diff.png")
                        if ss == min(ss_levels):
                            save_render_png(img, output / "verif_d_fig_ssaa_low.png")
                if element == LOWRES_MESH and size == p.D_SIZES[0]:
                    save_render_png(ref, output / "verif_d_fig_ssaa_high.png")
                rmse_by_size[size][element] = entries

    save_rmse_plot(rmse_by_size[p.D_SIZES[1]], output / "verif_d_fig_rmse_line_plot_highres.png")
    (output / "verif_d_fig_rmse_line_plot_lowres.png").unlink(missing_ok=True)
    (output / "verif_d_fig_pixel_integration.tex").write_text(figure_tex(ss_levels), encoding="utf-8")
    finalize_bundle(args)
    print(f"D: rendered {args.shader} shader (SS up to {highest}) panels and RMSE plot in {output}")


if __name__ == "__main__":
    main()

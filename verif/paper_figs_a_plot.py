# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Render and arrange the reprojection maps shared by Cases A1 and A2."""

from pathlib import Path

import matplotlib
matplotlib.use("Agg")
from matplotlib.colors import ListedColormap
from matplotlib.style import context
import matplotlib.pyplot as plt
from mpl_toolkits.axes_grid1 import make_axes_locatable
import numpy as np

import paper_figs_a_params as style


@context(Path(__file__).with_name("paper.mplstyle"))
def plot_panel(
    image, path, *, extent, origin, xlim, ylim, xticks, yticks, xlabel, ylabel,
    symbol=r"\epsilon_{\mathrm{er}}",
):
    maximum = float(np.nanmax(image))
    exponent = int(np.floor(np.log10(maximum))) if maximum > 0 else 0
    scale = 10.0**exponent
    fig, axis = plt.subplots(figsize=style.PLOT_SIZE_IN)
    cmap = plt.get_cmap("viridis")
    if maximum == 0:
        cmap = ListedColormap([cmap(0)])
    plot = axis.imshow(
        np.ma.masked_invalid(image / scale), extent=extent, origin=origin,
        cmap=cmap, interpolation="nearest", vmin=0,
        vmax=maximum / scale if maximum > 0 else 1,
    )
    axis.set_box_aspect(1)
    axis.set(xticks=xticks, yticks=yticks, xlim=xlim, ylim=ylim)
    axis.set_xlabel(xlabel, fontsize=style.AXIS_FONT_SIZE)
    axis.set_ylabel(ylabel, fontsize=style.AXIS_FONT_SIZE)
    axis.tick_params(labelsize=style.AXIS_TICK_FONT_SIZE)
    axis.tick_params(axis="x", pad=style.X_TICK_PAD_PT)
    title = rf"${symbol}$ [px]"
    if exponent != 0:
        title += rf" $(\times 10^{{{exponent}}})$"
    axis.set_title(title, fontsize=style.TITLE_FONT_SIZE, pad=style.TITLE_PAD_PT)
    divider = make_axes_locatable(axis)
    color_axis = divider.append_axes("right", size=style.COLORBAR_WIDTH, pad=style.COLORBAR_PAD_IN)
    scaled_maximum = maximum / scale
    ticks = [0, scaled_maximum / 2, scaled_maximum] if maximum > 0 else [0.5]
    labels = ["0", f"{scaled_maximum / 2:.2g}", f"{scaled_maximum:.3g}"] if maximum > 0 else ["0"]
    colorbar = fig.colorbar(plot, cax=color_axis, ticks=ticks)
    colorbar.set_ticklabels(labels)
    colorbar.ax.tick_params(labelsize=style.COLORBAR_TICK_FONT_SIZE, pad=style.COLORBAR_TICK_PAD_PT)
    fig.subplots_adjust(**style.PLOT_MARGINS)
    fig.savefig(path, dpi=style.PLOT_DPI)
    plt.close(fig)


def subfigure(filename, caption="", *, alignment="c"):
    return (
        rf"\begin{{subfigure}}[{alignment}]{{{style.PANEL_WIDTH}}}" "\n"
        r"\centering" "\n"
        rf"\includegraphics[width=\linewidth]{{{filename}}}" "\n"
        r"\captionsetup{justification=centering}" "\n"
        rf"\caption{{{caption}}}" "\n"
        rf"\label{{fig:{Path(filename).stem.removeprefix('fig_')}}}" "\n"
        r"\end{subfigure}"
    )

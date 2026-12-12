#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the paper's B1 deformation overview from the baseline pinhole renders."""

from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

from boundary import converged_mask, configurations, nodes_for
from common import Case, camera, preflight
import paper_captions as cap
from paper_figs_b_inputs import CASE_NAMES
from paper_figs_common import finalize_bundle, parse_args
from reference import lens_condition, scene_mesh
import verif_params as p


BARREL_SETTINGS = (1000, 0, p.CENTRE, p.B_SHEARS[0], p.B_BULGES[1])


def render_panels(case):
    panels = {}
    cam = camera(lens=p.CONTROL_LENS)
    for element in p.ELEMENTS:
        for lens, family, settings in configurations(element, smoke=True):
            if lens != p.CONTROL_LENS or family not in CASE_NAMES:
                continue
            nodes = nodes_for(element, family, settings, cam)
            image = case.image([scene_mesh(element, nodes)], cam)[0]
            if not np.all((image == 0) | (image == 1)) or not image.any():
                raise ValueError(f"Expected a non-empty binary B1 silhouette for {element} {family}")
            panels[element, family] = image.astype(bool)
    return panels


def render_barrel_panels(case):
    cam = camera(lens="strong_barrel")
    pinhole_cam = camera(lens=p.CONTROL_LENS)
    panels = {}
    for element in p.ELEMENTS:
        nodes = nodes_for(element, "A", BARREL_SETTINGS, pinhole_cam)
        if lens_condition(cam) <= 0:
            raise ValueError(f"Barrel lens failed the sampled injectivity check for {element}")
        image = case.image([scene_mesh(element, nodes)], cam)[0]
        if image[[0, -1], :].any() or image[:, [0, -1]].any():
            raise ValueError(f"Barrel silhouette reaches the sensor edge for {element}")
        expected, _, _, _, stable = converged_mask(element, nodes, cam)
        if not stable or not expected.any() or not np.array_equal(image, expected):
            raise ValueError(f"Barrel silhouette disagrees with the independent mask for {element}")
        panels[element, "barrel"] = image.astype(bool)
    return panels


def save_barrel_panels(output, panels):
    for (element, family), image in panels.items():
        Image.fromarray(image.astype(np.uint8) * 255).save(output / panel_name(element, family))


def save_panels(output, panels):
    # Use one square crop for the whole grid so relative size and placement are comparable.
    mask = np.logical_or.reduce(list(panels.values()))
    occupied_y, occupied_x = np.nonzero(mask)
    height, width = mask.shape
    half_size = max(
        width // 2 - occupied_x.min(), occupied_x.max() + 1 - width // 2,
        height // 2 - occupied_y.min(), occupied_y.max() + 1 - height // 2,
    )
    half_size = min(half_size + 16, min(height, width) // 2)
    crop = (slice(height // 2 - half_size, height // 2 + half_size),
            slice(width // 2 - half_size, width // 2 + half_size))
    for (element, family), image in panels.items():
        Image.fromarray(image[crop].astype(np.uint8) * 255).save(output / panel_name(element, family))


def panel_name(element, family):
    case_tag = CASE_NAMES.get(family, family).lower().replace(" ", "_")
    return f"verif_b1_fig_{element}_{case_tag}.png"


def panel_cell(element, family):
    filename = panel_name(element, family)
    return (
        r"\begin{subfigure}[c]{0.155\linewidth}\centering" "\n"
        rf"\includegraphics[width=\linewidth]{{{filename}}}" "\n"
        rf"\caption{{}}\label{{fig:b1_{element}_{family.lower()}}}" "\n"
        r"\end{subfigure}"
    )


def figure_tex(panels):
    headings = [rf"\texttt{{{element}}}" for element in p.ELEMENTS]
    lines = [" & ".join(["Case", *headings]) + r" \\[2pt]"]
    for family, name in CASE_NAMES.items():
        cells = [name]
        cells.extend(
            panel_cell(element, family) if (element, family) in panels else r"\textemdash"
            for element in p.ELEMENTS
        )
        lines.append(" & ".join(cells) + r" \\")
    return r"""\begin{figure*}[htbp]
\centering
\setlength{\tabcolsep}{3pt}
\begin{tabular}{@{}lccccc@{}}
""" + "\n".join(lines) + r"""
\end{tabular}
\caption{""" + cap.B1_FIG_OVERVIEW + r"""}
\label{fig:verification_silhouette_overview}
\end{figure*}
"""


def barrel_figure_tex():
    headings = " & ".join(rf"\texttt{{{element}}}" for element in p.ELEMENTS)
    panels = " & ".join(panel_cell(element, "barrel") for element in p.ELEMENTS)
    return r"""\begin{figure*}[htbp]
\centering
\setlength{\tabcolsep}{3pt}
\begin{tabular}{@{}ccccc@{}}
""" + headings + r" \\[2pt]" + "\n" + panels + r""" \\
\end{tabular}
\caption{""" + cap.B1_FIG_BARREL + r"""}
\label{fig:verification_silhouette_barrel}
\end{figure*}
"""


def main():
    args = parse_args(__doc__)
    preflight(("B1",))
    with TemporaryDirectory(prefix="riley-paper-b1-") as work:
        case = Case("B1", False, Path(work))
        panels = render_panels(case)
        barrel = render_barrel_panels(case)
    output = args.output.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    save_panels(output, panels)
    save_barrel_panels(output, barrel)
    (output / "verif_b1_fig_silhouettes.tex").write_text(figure_tex(panels) + "\n" + barrel_figure_tex(), encoding="utf-8")
    finalize_bundle(args)
    print(f"B1: generated {len(panels)} overview and {len(barrel)} barrel-distortion panels in {output}")


if __name__ == "__main__":
    main()

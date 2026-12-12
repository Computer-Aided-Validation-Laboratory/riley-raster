#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Render and export the Case E rabbit visibility figure panels and fragment."""

from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

from common import Case, camera, mesh, preflight
import paper_captions as cap
from paper_figs_common import finalize_bundle, parse_args
from rabbits import compose_visibility, load, place
import verif_params as p


PANELS = ("riley", "feebs", "combined")
OBSOLETE_PANELS = ("both", "frontonly", "diff")
PANEL_WIDTH = r"0.32\textwidth"


def save_gray_png(image, dst_path):
    arr = np.clip(np.rint(image * 255.0), 0, 255).astype(np.uint8)
    Image.fromarray(arr, mode="L").save(dst_path, format="PNG", optimize=True)


def figure_tex():
    blocks = []
    for tag in PANELS:
        blocks.append(
            rf"\begin{{subfigure}}[c]{{{PANEL_WIDTH}}}" "\n"
            r"\centering" "\n"
            rf"\includegraphics[width=\linewidth]{{verif_e_fig_{tag}.png}}" "\n"
            r"\caption{}" "\n"
            rf"\label{{fig:verife_{tag}}}" "\n"
            r"\end{subfigure}"
        )
    body = "\n\\hfill\n".join(blocks)
    return (
        r"\begin{figure}[htbp]" "\n"
        r"\centering" "\n"
        f"{body}\n"
        rf"\caption{{{cap.E_FIG_VISIBILITY}}}" "\n"
        r"\label{fig:verification_case_e_tri6}" "\n"
        r"\end{figure}" "\n"
    )


def main():
    args = parse_args(__doc__)
    preflight(("E",))
    output = args.output.expanduser()
    paper = args.paper_dir.expanduser()
    output.mkdir(parents=True, exist_ok=True)

    left, right = p.E_PAIRS[0]
    rel_gap = p.E_REL_GAPS[-1]
    cam = camera(size=p.E_SIZE)
    ax, ac = load("riley", left)
    bx, bc = load("feebs", right)
    shift = 0.5 * np.ptp(ax[:, :2], axis=0) * (1 - np.asarray(p.E_OVERLAP)) * (1, -1)
    move = np.r_[shift, 0]
    (a, b), depth = place(
        [mesh(left, ax + move, ac), mesh(right, bx - move, bc, 0.5)],
        cam["size"],
        p.E_FOV_SCALE,
    )
    gap = rel_gap * depth
    rear = dict(b, xyz=b["xyz"] - (0, 0, gap))

    with TemporaryDirectory(prefix="riley-paper-e-") as work:
        case = Case("E", False, Path(work))
        img_riley = case.image([a], cam)[0]
        img_feebs = case.image([rear], cam)[0]
        combined, _ = compose_visibility(img_riley, img_feebs, gap)
        actual = case.image([a, rear], cam)[0]
        if not np.array_equal(actual, combined):
            mismatches = int(np.count_nonzero(actual != combined))
            raise RuntimeError(f"Case E figure render differed from analytic combination ({mismatches} pixels)")

    save_gray_png(img_riley, output / "verif_e_fig_riley.png")
    save_gray_png(img_feebs, output / "verif_e_fig_feebs.png")
    save_gray_png(combined, output / "verif_e_fig_combined.png")
    for obsolete in OBSOLETE_PANELS:
        (output / f"verif_e_fig_{obsolete}.png").unlink(missing_ok=True)
        if args.sync_paper:
            (paper / f"verif_e_fig_{obsolete}.png").unlink(missing_ok=True)
    (output / "verif_e_fig_visibility.tex").write_text(figure_tex(), encoding="utf-8")
    finalize_bundle(args)
    print(f"E: rendered {left}/{right} (rel_gap={rel_gap:.0e}) panels and wrote verif_e_fig_visibility.tex in {output}")


if __name__ == "__main__":
    main()

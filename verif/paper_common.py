# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Export original manuscript figures into the new verification figure bundle."""

import argparse
import os
from pathlib import Path
import re
import shutil

import verif_params as p

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "out" / "paper_new_figs"
PAPER_DIR = Path(os.environ.get("RILEY_PAPER_DIR", "~/paper-riley-raster"))
PAPER_ASSET_SUFFIXES = (".tex", ".png", ".pdf")

OVERVIEW_CAMERA_PROSE = (
    rf"Unless an individual case specifies otherwise, the verification suite uses "
    rf"a standard ${p.SIZE[0]}\times {p.SIZE[1]}\,\mathrm{{px}}$ sensor with "
    rf"${p.PITCH * 1e6:g}\,\mu\mathrm{{m}}$ pixel pitch, {p.FOCAL * 1000:g}\,mm "
    rf"focal length, principal point at $({p.SIZE[0] / 2:g}, {p.SIZE[1] / 2:g})\,\mathrm{{px}}$, "
    rf"and 1 sample per pixel."
)

OVERVIEW_RMSE_PROSE = r"""Where verification tables and plots report root mean square error (RMSE) over
$N$ valid samples with error magnitudes $\epsilon_i$ (Euclidean distance in pixels or
absolute difference in 8-bit grey levels), it is defined as
\begin{equation}
  \mathrm{RMSE} = \sqrt{\frac{1}{N}\sum_{i=1}^{N} \epsilon_i^{2}},
\end{equation}
with corresponding maximum error $\max_{i} \epsilon_i$."""

OVERVIEW_DISTORTION_PROSE = (
    r"Raster coordinates increase rightward and downward, with the centre of the "
    r"first pixel at \((0.5,0.5)\). All distortion coefficients are zero for Control, "
    r"which gives pinhole projection."
)


def _b_prose():
    elements = ", ".join(rf"\texttt{{{name}}}" for name in p.ELEMENTS)
    higher = ", ".join(rf"\texttt{{{name}}}" for name in p.HIGH_ORDER)
    widths = ", ".join(map(str, p.B_WIDTHS))
    bracket = scientific(p.B2_TOL).strip("$")
    pre = rf"""B1 compares rendered silhouettes against independent reference masks.
B2 tests coverage on either side of projected edges. Both use the geometry
families in Table~\ref{{tab:verification_case_b_families}}. The five element types
are {elements}. The higher-order subset is {higher}.

The Regular triangles are equilateral and the Regular quadrilaterals are
square. Affine shears about the element centroid. The listed shear is
the horizontal displacement across the full undeformed height.
Bulge Out and Bulge In move each midside node normal to its original edge by
the listed distance. Oblique tilts about the local
\(y\) axis before in-plane rotation.

The baseline uses nominal \(L={p.B_DEFAULT_WIDTH}\) px, an in-plane rotation
of \({p.B_DEFAULT_ANGLE}^\circ\), and the ideal raster anchor \({p.CENTRE}\)
on a \({p.SIZE[0]}\times{p.SIZE[1]}\) sensor. Nominal \(L\) is the edge length
of the undeformed, face-on element in a pinhole view before scaling to fit.
The corner anchor is \({p.CORNER}\). The families in the table sweep nominal
\(L\) over {widths} px. The additional runs use nominal \(L={p.B_DEFAULT_WIDTH}\) px
and change one setting at a time from the baseline.
Both cases repeat these configurations with the six Brown--Conrady presets
listed in the verification overview. The table counts the shared
sweep configurations for each verification case, including all elements and lenses.
When needed, the geometry is
scaled down to keep the sampled projected boundary at least
{p.B_FRAME_MARGIN_PX} px from the sensor edge."""
    post = rf"""B1 also aligns a near-edge interior point in the Oblique case with a pixel centre.
These targeted runs cover all five elements and all six distortion cases.
The separate barrel figure shows the Regular geometry at sensor-aligned
(\(0^\circ\)), \(1000\,\mathrm{{px}}\) settings with the Strong barrel preset.

B2 samples {p.B2_POINTS} points on each edge, moving the first and last
samples {p.B2_MARGIN:g} inward in the edge parameter. At each eligible point,
it aligns the edge with a pixel centre, then shifts the principal point by
\(\pm {bracket}\) px along each raster axis whose absolute unit-normal
component is at least {p.B2_MIN_NORMAL:g}."""
    return pre, post


def scientific(value):
    if value == 0:
        return "$0$"
    mantissa, exponent = f"{value:.2e}".split("e")
    return rf"${mantissa}\times10^{{{int(exponent)}}}$"


F_SPHERE_PROSE = r"""On the latitude--longitude production sphere meshes (classified via
\texttt{verif\_f\_ident\_sphere\_folds.py}), folded elements occur
exclusively along the projected silhouette limb. On \texttt{sphere200},
44 of 450 \texttt{tri6} elements (9.8\%) and 26 of 225 \texttt{quad8}/\texttt{quad9}
elements (11.6\%) are folded: predominantly edge-aligned folds (30 \texttt{tri6},
23 \texttt{quad8}, 23 \texttt{quad9}), together with a small number of corner folds
(3 \texttt{quad8}, 2 \texttt{quad9}) and polar/limb multi-component folds
(14 \texttt{tri6}, 1 \texttt{quad9}). Refining to \texttt{sphere2000} narrows
the folded limb band to 135 of 4,050 \texttt{tri6} elements (3.3\%: 90 edge-aligned,
45 multi-component), 66 of 2,025 \texttt{quad8} elements (3.3\%: 64 edge-aligned,
2 corner), and 79 of 2,025 \texttt{quad9} elements (3.9\%: all 79 edge-aligned).
Neither sphere mesh exhibits cusp or closed interior folds."""

B_PROSE_PRE, B_PROSE_POST = _b_prose()

C_MIDSIDE_RULES = rf"""C1 recovers material coordinates with an undistorted
camera. C2 probes material-point recovery under the six shared distortion
presets.

For each higher-order edge, we enforce the same element-specific midside-node
deformation limits identified in Case A1 (stored in
\texttt{{midside\_bulge\_limits.json}}): the three-dimensional chord-midpoint
offset relative to the undeformed edge length must be at most 20\% for all
higher-order elements, and the inward normal bulge component must be at most
10\% for \texttt{{tri6}} and 15\% for \texttt{{quad8}} and \texttt{{quad9}}.

C1 uses a narrower \(\delta\) range for the in-plane triangular warp
(T6-B), from \(-{max(p.C_TRI6_IN_PLANE_LEVELS):g}\) to
\(+{max(p.C_TRI6_IN_PLANE_LEVELS):g}\), compared with the usual range of
\(-{max(p.C_LEVELS):g}\) to \(+{max(p.C_LEVELS):g}\).
For the parabolic depth warp (T6-C), depth warp with taper (Q8-C), and depth
and transverse warp (Q9-C), the generator checks the peak prescribed
deformation for the current geometry and placement
(\(|\delta|={max(map(abs, p.C_LEVELS)):g}\) in C1 and
\(|\delta|={abs(p.C_BASE_LEVEL):g}\) in C2). If the peak exceeds the limit,
it applies a common scale factor to the prescribed \(\delta\) values
for that geometry and placement. For C1, the baseline geometry also sets
an upper limit on the deformation magnitude for all other placements.
C1 pairs positive and negative values at each placement for these three
geometries.
The other geometries use their prescribed values. Any configuration that
still exceeds the limit is skipped.
"""

ASSEMBLY = r"""\documentclass[11pt,a4paper]{article}
\usepackage[margin=20mm]{geometry}
\usepackage{lmodern}
\usepackage{amsmath,graphicx,makecell,subcaption,tabulary}
\newcommand{\verifcase}[2]{%
  \clearpage
  \section*{Verif. #1}%
  \suppressfloats[t]%
  #2%
}
\newcommand{\verifmaterial}{\verifcase{C}{%
""" + C_MIDSIDE_RULES + r"""
\IfFileExists{verif_c1_tab_results.tex}{%
  \subsection*{C1}%
  \InputIfFileExists{verif_c1_tab_inputs.tex}{}{}\input{verif_c1_tab_results}%
  \IfFileExists{verif_c2_tab_results.tex}{\clearpage}{}%
}{}
\IfFileExists{verif_c2_tab_results.tex}{%
  \subsection*{C2}\suppressfloats[t]\input{verif_c2_tab_results}%
}{}
}}
\begin{document}
\IfFileExists{verif_0_tab_distortion.tex}{\verifcase{Overview}{%
  """ + OVERVIEW_CAMERA_PROSE + "\n\n  " + OVERVIEW_RMSE_PROSE + r"""

  \InputIfFileExists{verif_0_tab_cases.tex}{}{}\input{verif_0_tab_distortion}

  """ + OVERVIEW_DISTORTION_PROSE + r"""}}{}
\IfFileExists{verif_a1_fig_reprojection.tex}{\verifcase{A1}{%
  \input{verif_a1_fig_reprojection}\InputIfFileExists{verif_a1_tab_results.tex}{}{}}}{}
\IfFileExists{verif_a2_fig_reprojection.tex}{\verifcase{A2}{%
  \input{verif_a2_fig_reprojection}%
  \InputIfFileExists{verif_a2_tab_results.tex}{}{}}}{}
\IfFileExists{verif_b1_fig_silhouettes.tex}{\verifcase{B1 and B2}{%
  """ + B_PROSE_PRE + r"""

  \InputIfFileExists{verif_b1_tab_configurations.tex}{}{}

  """ + B_PROSE_POST + r"""

  \input{verif_b1_fig_silhouettes}}}{%
  \IfFileExists{verif_b1_tab_configurations.tex}{\verifcase{B1 and B2}{%
  """ + B_PROSE_PRE + r"""

  \input{verif_b1_tab_configurations}

  """ + B_PROSE_POST + r"""}}{}}
\IfFileExists{verif_c1_tab_results.tex}{\verifmaterial}{%
  \IfFileExists{verif_c2_tab_results.tex}{\verifmaterial}{}}
\IfFileExists{verif_d_fig_pixel_integration.tex}{\verifcase{D}{\input{verif_d_fig_pixel_integration}}}{}
\IfFileExists{verif_e_fig_visibility.tex}{\verifcase{E}{\input{verif_e_fig_visibility}}}{}
\IfFileExists{verif_f_tab_inputs.tex}{\verifcase{F}{%
  \input{verif_f_tab_inputs}%
  \InputIfFileExists{verif_f_tab_classifier.tex}{}{}%
  \InputIfFileExists{verif_f_tab_sample_success.tex}{}{}%
  """ + F_SPHERE_PROSE + r"""

  \InputIfFileExists{verif_f_tab_sphere.tex}{}{}}}{}
\end{document}
"""


def parse_args(description, *, results_dir=None):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument(
        "--paper-dir", type=Path,
        default=PAPER_DIR,
        help="paper checkout directory for reading originals and exporting verif_* assets (default: %(default)s)",
    )
    parser.add_argument("--output", type=Path, default=OUTPUT, help="figure bundle directory")
    parser.add_argument(
        "--no-sync-paper", action="store_false", dest="sync_paper",
        help="skip copying verif_* .tex and image assets into --paper-dir",
    )
    if results_dir is not None:
        parser.add_argument("--results", type=Path, default=results_dir,
                            help="verification case directory (default: %(default)s)")
    return parser.parse_args()


def sync_to_paper(output, paper_dir):
    src_dir = Path(output).expanduser()
    dst_dir = Path(paper_dir).expanduser()
    if src_dir.resolve() == dst_dir.resolve():
        return 0
    dst_dir.mkdir(parents=True, exist_ok=True)
    review_dir = dst_dir / "review"
    copied = 0
    for path in sorted(src_dir.iterdir()):
        if path.is_file() and path.name.startswith("verif_") and path.suffix in PAPER_ASSET_SUFFIXES:
            if path.name.startswith("verif_f_"):
                review_dir.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, review_dir / path.name)
                (dst_dir / path.name).unlink(missing_ok=True)
            else:
                shutil.copy2(path, dst_dir / path.name)
            copied += 1
    return copied


def finalize_bundle(args):
    output = args.output.expanduser()
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")
    if args.sync_paper:
        sync_to_paper(output, args.paper_dir)


def export_case(args, case, fragments, captions, *, panel_prefix, replacements=()):
    paper = args.paper_dir.expanduser()
    output = args.output.expanduser()

    # Resolve every input before writing so a missing panel cannot leave a broken fragment.
    tex_files = {}
    panels = {}
    replaced_captions = set()
    include_graphics = re.compile(r"(\\includegraphics(?:\[[^\]]*\])?\{)([^{}]+)\}")
    caption_with_label = re.compile(r"^\\caption\{[^\n]+\}(\n\\label\{([^{}]+)\})", re.MULTILINE)

    def rename_panel(match):
        source = match[2]
        if not source.startswith(panel_prefix):
            raise ValueError(f"Expected a panel starting with {panel_prefix}: {source}")
        destination = f"verif_{case.lower()}_fig_{source.removeprefix(panel_prefix)}"
        panels[source] = destination
        return match[1] + destination + "}"

    def replace_caption(match):
        label = match[2]
        if label not in captions:
            return match[0]
        replaced_captions.add(label)
        return rf"\caption{{{captions[label]}}}" + match[1]

    for source, destination in fragments.items():
        tex = (paper / source).read_text(encoding="utf-8")
        tex = include_graphics.sub(rename_panel, tex)
        tex = caption_with_label.sub(replace_caption, tex)
        for original, replacement in replacements:
            tex = tex.replace(original, replacement)
        tex_files[destination] = "% Exported from the original Riley manuscript.\n" + tex
    if missing := captions.keys() - replaced_captions:
        raise ValueError(f"Missing figure captions for {', '.join(sorted(missing))}")
    for name in sorted(panels):
        if not (paper / name).is_file():
            raise FileNotFoundError(paper / name)

    output.mkdir(parents=True, exist_ok=True)
    for source, destination in sorted(panels.items()):
        shutil.copyfile(paper / source, output / destination)
    for name, tex in tex_files.items():
        (output / name).write_text(tex, encoding="utf-8")
    finalize_bundle(args)
    print(f"{case}: exported {len(panels)} panels and {len(tex_files)} TeX fragments to {output}")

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

C_MIDSIDE_RULES = rf"""C1 recovers material coordinates with an undistorted
camera. C2 probes material-point recovery under the six shared distortion
presets.

For each higher-order edge, the limit uses the three-dimensional distance
from the midside node to the midpoint of the chord joining the two deformed
corner nodes. The distance includes both motion along the chord and motion
perpendicular to it. Each distance is divided by the length of its undeformed
edge, and the largest ratio across the element must be at most
{100 * p.C_MAX_MIDSIDE_OFFSET_FRACTION:g}\%.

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
\usepackage{graphicx,makecell,subcaption,tabulary}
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
  """ + OVERVIEW_CAMERA_PROSE + r"""

  \input{verif_0_tab_distortion}}}{}
\IfFileExists{verif_a1_fig_reprojection.tex}{\verifcase{A1}{%
  \input{verif_a1_fig_reprojection}\InputIfFileExists{verif_a1_tab_results.tex}{}{}}}{}
\IfFileExists{verif_a2_fig_reprojection.tex}{\verifcase{A2}{%
  \input{verif_a2_fig_reprojection}%
  \InputIfFileExists{verif_a2_tab_results.tex}{}{}}}{}
\IfFileExists{verif_b1_fig_silhouettes.tex}{\verifcase{B1 and B2}{%
  \InputIfFileExists{verif_b1_tab_configurations.tex}{}{}\input{verif_b1_fig_silhouettes}}}{%
  \IfFileExists{verif_b1_tab_configurations.tex}{\verifcase{B1 and B2}{\input{verif_b1_tab_configurations}}}{}}
\IfFileExists{verif_c1_tab_results.tex}{\verifmaterial}{%
  \IfFileExists{verif_c2_tab_results.tex}{\verifmaterial}{}}
\IfFileExists{verif_e_fig_pixel_integration.tex}{\verifcase{E}{\input{verif_e_fig_pixel_integration}}}{}
\IfFileExists{verif_f_fig_visibility.tex}{\verifcase{F}{\input{verif_f_fig_visibility}}}{}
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
    copied = 0
    for path in sorted(src_dir.iterdir()):
        if path.is_file() and path.name.startswith("verif_") and path.suffix in PAPER_ASSET_SUFFIXES:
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

def scientific(value):
    if value == 0:
        return "$0$"
    mantissa, exponent = f"{value:.2e}".split("e")
    return rf"${mantissa}\times10^{{{int(exponent)}}}$"

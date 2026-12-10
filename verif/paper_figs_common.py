"""Export original manuscript figures into the new verification figure bundle."""

import argparse
import os
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "out" / "paper_new_figs"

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
\begin{document}
\IfFileExists{verif_0_tab_camera.tex}{\verifcase{Overview}{%
  \input{verif_0_tab_camera}\InputIfFileExists{verif_0_tab_distortion.tex}{}{}}}{}
\IfFileExists{verif_a1_fig_reprojection.tex}{\verifcase{A1}{%
  \input{verif_a1_fig_reprojection}\InputIfFileExists{verif_a1_tab_results.tex}{}{}}}{}
\IfFileExists{verif_a2_fig_reprojection.tex}{\verifcase{A2}{%
  \input{verif_a2_fig_reprojection}%
  \InputIfFileExists{verif_a2_tab_lenses.tex}{}{}%
  \InputIfFileExists{verif_a2_tab_results.tex}{}{}}}{}
\IfFileExists{verif_b1_fig_silhouettes.tex}{\verifcase{B1 and B2}{%
  \InputIfFileExists{verif_b1_tab_configurations.tex}{}{}\input{verif_b1_fig_silhouettes}}}{%
  \IfFileExists{verif_b1_tab_configurations.tex}{\verifcase{B1 and B2}{\input{verif_b1_tab_configurations}}}{}}
\IfFileExists{verif_c1_tab_results.tex}{\verifcase{C1}{%
  \InputIfFileExists{verif_c1_tab_inputs.tex}{}{}\input{verif_c1_tab_results}}}{}
\IfFileExists{verif_c2_tab_results.tex}{\verifcase{C2}{\input{verif_c2_tab_results}}}{}
\IfFileExists{verif_e_fig_pixel_integration.tex}{\verifcase{E}{\input{verif_e_fig_pixel_integration}}}{}
\IfFileExists{verif_f_fig_visibility.tex}{\verifcase{F}{\input{verif_f_fig_visibility}}}{}
\end{document}
"""


def parse_args(description, *, results_dir=None):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument(
        "--paper-dir", type=Path,
        default=os.environ.get("RILEY_PAPER_DIR", "~/paper-riley-raster"),
        help="original paper checkout (default: %(default)s)",
    )
    parser.add_argument("--output", type=Path, default=OUTPUT, help="figure bundle directory")
    if results_dir is not None:
        parser.add_argument("--results", type=Path, default=results_dir,
                            help="verification case directory (default: %(default)s)")
    return parser.parse_args()


def export_case(args, case, fragments, captions, *, panel_prefix):
    paper = args.paper_dir.expanduser()
    output = args.output.expanduser()

    # Resolve every input before writing so a missing panel cannot leave a broken fragment.
    tex_files = {}
    panels = {}
    include_graphics = re.compile(r"(\\includegraphics(?:\[[^\]]*\])?\{)([^{}]+)\}")

    def rename_panel(match):
        source = match[2]
        if not source.startswith(panel_prefix):
            raise ValueError(f"Expected a panel starting with {panel_prefix}: {source}")
        destination = f"verif_{case.lower()}_fig_{source.removeprefix(panel_prefix)}"
        panels[source] = destination
        return match[1] + destination + "}"

    for source, destination in fragments.items():
        tex = (paper / source).read_text(encoding="utf-8")
        tex = include_graphics.sub(rename_panel, tex)
        for original, caption in captions.items():
            tex = tex.replace(original, caption)
        tex_files[destination] = "% Exported from the original Riley manuscript.\n" + tex
    for name in sorted(panels):
        if not (paper / name).is_file():
            raise FileNotFoundError(paper / name)

    output.mkdir(parents=True, exist_ok=True)
    for source, destination in sorted(panels.items()):
        shutil.copyfile(paper / source, output / destination)
    for name, tex in tex_files.items():
        (output / name).write_text(tex, encoding="utf-8")
    (output / "paper_new.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"{case}: exported {len(panels)} panels and {len(tex_files)} TeX fragments to {output}")

def scientific(value):
    if value == 0:
        return "$0$"
    mantissa, exponent = f"{value:.2e}".split("e")
    return rf"${mantissa}\times10^{{{int(exponent)}}}$"

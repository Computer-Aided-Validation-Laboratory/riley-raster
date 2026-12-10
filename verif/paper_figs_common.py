"""Export original manuscript figures into the new verification figure bundle."""

import argparse
import os
from pathlib import Path
import re
import shutil

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "out" / "paper_new_figs"

ASSEMBLY = r"""\documentclass[11pt,a4paper]{article}
\usepackage[margin=24mm]{geometry}
\usepackage{graphicx,makecell,subcaption}
\begin{document}
\section*{Riley verification figures}
\IfFileExists{figs_a1.tex}{\input{figs_a1}}{}
\IfFileExists{tabs_a1.tex}{\input{tabs_a1}}{}
\IfFileExists{figs_a2.tex}{\input{figs_a2}}{}
\IfFileExists{tabs_a2.tex}{\input{tabs_a2}\clearpage}{}
\IfFileExists{tabs_b_inputs.tex}{\input{tabs_b_inputs}}{}
\IfFileExists{figs_b1.tex}{\input{figs_b1}}{}
\IfFileExists{tabs_c1_inputs.tex}{\input{tabs_c1_inputs}}{}
\IfFileExists{tabs_c1.tex}{\input{tabs_c1}}{}
\IfFileExists{tabs_c2.tex}{\input{tabs_c2}}{}
\IfFileExists{figs_e.tex}{\input{figs_e}}{}
\IfFileExists{figs_f.tex}{\input{figs_f}}{}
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


def export_case(args, case, fragments, captions):
    paper = args.paper_dir.expanduser()
    output = args.output.expanduser()

    # Resolve every input before writing so a missing panel cannot leave a broken fragment.
    tex_files = {}
    panels = set()
    for source, destination in fragments.items():
        tex = (paper / source).read_text(encoding="utf-8")
        panels.update(re.findall(r"\\includegraphics(?:\[[^\]]*\])?\{([^{}]+)\}", tex))
        for original, caption in captions.items():
            tex = tex.replace(original, caption)
        tex_files[destination] = "% Exported from the original Riley manuscript.\n" + tex
    for name in sorted(panels):
        if not (paper / name).is_file():
            raise FileNotFoundError(paper / name)

    output.mkdir(parents=True, exist_ok=True)
    for name in sorted(panels):
        shutil.copyfile(paper / name, output / name)
    for name, tex in tex_files.items():
        (output / name).write_text(tex, encoding="utf-8")
    (output / "figures.tex").write_text(ASSEMBLY, encoding="utf-8")
    print(f"{case}: exported {len(panels)} panels and {len(tex_files)} TeX fragments to {output}")

def scientific(value):
    if value == 0:
        return "$0$"
    mantissa, exponent = f"{value:.2e}".split("e")
    return rf"${mantissa}\times10^{{{int(exponent)}}}$"

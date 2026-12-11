#!/usr/bin/env python3
"""Generate the rabbit visibility figure fragment for Case E."""

import shutil

import paper_captions as cap
from paper_figs_common import finalize_bundle, parse_args


PANELS = ("both", "frontonly", "diff")
PANEL_WIDTH = r"0.32\textwidth"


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
    output = args.output.expanduser()
    paper = args.paper_dir.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    for tag in PANELS:
        dst = output / f"verif_e_fig_{tag}.png"
        if not dst.is_file():
            for candidate in (paper / f"verif_e_fig_{tag}.png", paper / f"fig_verifd_{tag}.png"):
                if candidate.is_file():
                    shutil.copyfile(candidate, dst)
                    break
            else:
                raise FileNotFoundError(dst)
    (output / "verif_e_fig_visibility.tex").write_text(figure_tex(), encoding="utf-8")
    finalize_bundle(args)
    print(f"E: wrote verif_e_fig_visibility.tex and verified {len(PANELS)} panels in {output}")


if __name__ == "__main__":
    main()

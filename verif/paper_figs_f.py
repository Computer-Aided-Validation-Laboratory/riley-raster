#!/usr/bin/env python3
"""Export the original rabbit visibility illustration for F."""

from paper_figs_common import export_case, parse_args


if __name__ == "__main__":
    export_case(
        parse_args(__doc__), "F",
        {"figs_verif_4.tex": "verif_f_fig_visibility.tex"},
        {
            r"Visibility test images for the \texttt{tri6} rabbit meshes in verification case 4:":
                r"Rabbit visibility illustration from the original depth-buffer study, "
                r"using the \texttt{tri6} example that preceded Case F.",
            "(a) both meshes, (b) front mesh only, and (c) the difference image.":
                "Panels show (a) both meshes, (b) the front mesh only, and (c) the difference image.",
        },
        panel_prefix="fig_verifd_",
    )

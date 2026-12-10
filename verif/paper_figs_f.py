#!/usr/bin/env python3
"""Export the original rabbit visibility illustration for F."""

from paper_figs_common import export_case, parse_args


VISIBILITY_CAPTION = (
    r"Rabbit visibility illustration from the original depth-buffer study, "
    r"using the \texttt{tri6} example that preceded Case F. Panels show (a) "
    r"both meshes, (b) the front mesh only, and (c) the difference image."
)


if __name__ == "__main__":
    export_case(
        parse_args(__doc__), "F",
        {"figs_verif_4.tex": "verif_f_fig_visibility.tex"},
        {"fig:verification_case_d_tri6": VISIBILITY_CAPTION},
        panel_prefix="fig_verifd_",
    )

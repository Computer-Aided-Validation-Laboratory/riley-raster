#!/usr/bin/env python3
"""Export the rabbit sub-sampling panels and convergence curves for E."""

from paper_figs_common import export_case, parse_args


SUBSAMPLING_CAPTION = (
    r"Anti-aliasing convergence for the \texttt{tri6} rabbit mesh with a "
    r"constant analytic function shader at low resolution from the original "
    r"refinement study (Case E setup). $SS$ denotes pixel sub-sampling. The "
    r"reference render is shown at the top, followed by the difference maps "
    r"in descending $SS$ order, and the lowest-SS render at the bottom. "
    r"The difference images are plotted in 8-bit grey levels denoted by GL."
)
RMSE_CAPTION = (
    r"Convergence of the root mean square error (RMSE) for the low-resolution "
    r"(a) and high-resolution (b) difference images from the original refinement "
    r"study (Case E setup). $SS$ is the number of samples per pixel axis and GL "
    r"denotes 8-bit grey levels."
)


if __name__ == "__main__":
    export_case(
        parse_args(__doc__), "E",
        {"figs_verif_3.tex": "verif_e_fig_pixel_integration.tex"},
        {
            "fig:verification_case_c_lowres": SUBSAMPLING_CAPTION,
            "fig:verification_case_c_rmse": RMSE_CAPTION,
        },
        panel_prefix="fig_verifc_",
        replacements=(
            (r"\begin{figure}[htbp]", r"\begin{figure}[!htbp]"),
            (r"{0.27\textwidth}", r"{0.245\textwidth}"),
        ),
    )

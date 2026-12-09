#!/usr/bin/env python3
"""Export the rabbit sub-sampling panels and convergence curves for E."""

from paper_figs_common import export_case, parse_args


if __name__ == "__main__":
    export_case(
        parse_args(__doc__), "E",
        {"figs_verif_3.tex": "figs_e.tex"},
        {
            "for verification case 3.": "from the original refinement study (Case E setup).",
            "$SS$ denotes pixel sub-sample and GL denotes 8-bit grey levels.":
                "$SS$ is the number of samples per pixel axis and GL denotes 8-bit grey levels.",
            "grey levels  denoted": "grey levels denoted",
        },
    )

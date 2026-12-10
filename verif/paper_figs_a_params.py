"""Shared sizing and captions for the A1 and A2 paper figures."""

PLOT_SIZE_IN = (4.52, 3.84)
PLOT_MARGINS = {"left": 0.30, "right": 0.77, "bottom": 0.17, "top": 0.89}
PLOT_DPI = 300
AXIS_FONT_SIZE = 25
AXIS_TICK_FONT_SIZE = 24
COLORBAR_TICK_FONT_SIZE = 25
TITLE_FONT_SIZE = 26
TITLE_PAD_PT = 16
COLORBAR_WIDTH = "4.5%"
COLORBAR_PAD_IN = 0.05
X_TICK_PAD_PT = 12
COLORBAR_TICK_PAD_PT = 7
PANEL_WIDTH = r"0.21\textwidth"
TABLE_STYLE = r"\small\setlength{\tabcolsep}{5pt}"

A1_SHEAR_CAPTION = (
    r"Newton inverse solver reprojection error maps for the shear test in Case A1 "
    r"using the standard $1024\times1024$ sensor. Axes are in element parent "
    r"coordinates. Each panel has its own error scale."
)
A1_BULGE_CAPTION = (
    r"Newton inverse solver reprojection error maps for the bulge tests in Case A1 "
    r"using the standard $1024\times1024$ sensor. Axes are in element parent "
    r"coordinates. Each panel has its own error scale."
)
A1_RESULTS_CAPTION = (
    r"Newton inverse solver reprojection accuracy for the original stable geometries "
    r"evaluated on the current A1 parent grid using the standard $1024\times1024$ sensor."
)
A2_MAP_CAPTION = (
    r"Case A2 lens-inversion reprojection error on a $1024\times1024$ sensor. "
    r"Each panel shows a $101\times101$ probe grid with its own linear error "
    r"scale marked with its maximum error. Raster coordinates run right and down. "
    r"The zero-coefficient Brown--Conrady control has zero error."
)
A2_LENSES_CAPTION = (
    r"Dimensionless lens coefficients for the Case A2 configurations shown in the figure. "
    r"The control uses zero coefficients. The Mild barrel pair differs only in $k_3$. "
    r"Coefficients omitted from the table are zero."
)
A2_RESULTS_CAPTION = (
    r"Case A2 lens-inversion reprojection errors and Newton updates on a "
    r"$101\times101$ grid for the $1024\times1024$ sensor. A zero count indicates "
    r"that the initial estimate already satisfies the residual tolerance."
)

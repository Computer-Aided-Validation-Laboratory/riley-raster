# Riley verification figures for the paper

The paper review bundle is a selection from the main verification suite.
Use the paper figure generators to select and summarise results. Keep the
underlying verification configurations and checks available through the
verification entry points.

## Distortion models

- A2, B1, B2 and C2 use the same six Brown–Conrady presets defined in
  `verif_params.py`: Control, Mild barrel, Mild pincushion, Strong barrel,
  Mixed asymmetric and Mild barrel + $k_3$. Control uses zero coefficients
  and gives pinhole projection. The Mild barrel pair differs only in $k_3$.
- The polynomial, extended and isolated-coefficient lens checks remain part
  of the separate Zig distortion verification. The paper and the A–F
  distortion sweeps use the six shared presets.
- A1, C1, D, E and F use pinhole cameras for their geometry or rendering
  studies.

## Geometry and result selection

| Verification case | Main verification coverage omitted from the current paper bundle |
| --- | --- |
| A1 | The manufactured shear/bulge sweep and the unselected legacy frames and geometries. The paper uses selected stable legacy geometries at the standard sensor size. |
| A2 | The alternate legacy sensor size. The paper panels and tables use the standard sensor and show all six shared distortion cases. |
| B1 and B2 | The Quad9-only centre-node perturbation, internally called family F, stays in both main runs. B1 keeps the corresponding Quad8/Quad9 boundary-equivalence audit. Omit family F from the B1/B2 table, total-case counts and silhouette grid. The B1 grid shows the baseline Control examples, and the separate barrel figure shows the Regular geometry with Strong barrel. The remaining sweep and B2 edge probes are described through methods and case counts, without individual panels. |
| C1 and C2 | Individual configurations and probe results are pooled in the recovery tables. C2 totals cover all six shared distortion cases. |
| D | The current review bundle has no multiroot figure or table. The main multiroot study remains available from its verification driver. |
| E | The current figures use the original Tri6 rabbit refinement example. The main sweep retains all five supported element types. |
| F | The current figure uses the original Tri6 rabbit visibility example. The main study retains all element pairs, signed gaps, and draw-order, winding and seam controls. This case is separate from B1/B2's family F. |

## Review files

Generate the review bundle in `out/paper_new_figs/` and assemble it with
`paper_new.tex`. Name figure assets and TeX inputs
`verif_<case>_<fig|tab>_<tag>.<ext>`, using `verif_0_tab_<tag>.tex` for the
common camera and distortion tables.

Define every figure, panel and table caption as a named uppercase constant
near the top of its generator or shared parameters file. Keep the complete
caption there, including captions for figures imported from the original
manuscript. Use placeholders in caption constants for values computed from
verification results. The LaTeX layout should insert the caption constant
without embedding caption prose.

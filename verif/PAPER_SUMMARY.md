# Riley paper verification summary

The review bundle is in [out/paper_new_figs](../out/paper_new_figs/).
Start with [paper_new.pdf](../out/paper_new_figs/paper_new.pdf) or its
[LaTeX assembly](../out/paper_new_figs/paper_new.tex). The original paper
checkout is `~/paper-riley-raster/`. The review filenames use
`verif_<case>_<fig|tab>_<tag>.<ext>`, with case `0` for the overview.
[Paper figure rules](PAPER_FIG_RULES.md) record the selection and naming
conventions. Captions live in uppercase constants near the top of the
generators or shared parameters files.

## Current review

| Section | Changes and sources |
| --- | --- |
| Overview | Standard camera and the six shared Brown–Conrady presets. See [paper_figs_overview_assets.py](paper_figs_overview_assets.py) and [verif_params.py](verif_params.py). |
| A1 and A2 | Figures 1–3 share Latin Modern Roman styling, larger plot text and individual panel colourbars. A2 has pixel-coordinate labels and includes Mild barrel + $k_3$, paired with Mild barrel. The overview lists the lens coefficients once. Results tables use **RMS Err. [px]** and **Max Err. [px]**. See [shared caption and sizing constants](paper_figs_a_params.py), [plot helper](paper_figs_a_plot_assets.py), [A1 generator](paper_figs_a1_assets.py) and [A2 generator](paper_figs_a2_assets.py). |
| B1 and B2 | One configuration table covers Regular, Affine, Bulge Out, Bulge In and Oblique. It lists baseline and additional settings and per-row counts. Affine shear moves the top relative to the bottom by $0.25L$ or $0.50L$, about the centroid, for triangles and quads. The caption defines $L$ as the undeformed corner-to-corner edge length. The Quad9-only centre-node perturbation stays in the suite. See [boundary.py](boundary.py), [B1/B2 prose and table](paper_figs_b_inputs_assets.py) and [B1 figure generator](paper_figs_b1_assets.py). |
| C1 and C2 | The Verif. C prose describes the 20% midside-offset limit: 3D distance to the midpoint of the deformed chord divided by undeformed edge length. C1 uses a narrower range for the in-plane triangular warp. Its three rescaled families use paired signed deformations at the same settings, capped by the baseline and local limits. Table 6 lists tested baseline values from the CSV to two significant figures. The Tri6 parabolic depth warp uses $0,\pm0.012,\pm0.024,\pm0.042$. Table 7 covers the other sweep settings. See [material.py](material.py), [C1 generator](paper_figs_c1_assets.py), [C2 generator](paper_figs_c2_assets.py) and [assembly and prose](paper_figs_common.py). |
| D, E and F | D has no figure in the current review. E and F show original Tri6 rabbit examples. Their caption constants live in [paper_figs_e_assets.py](paper_figs_e_assets.py) and [paper_figs_f_assets.py](paper_figs_f_assets.py). |

## Verification evidence

- A2, B1, B2 and C2 run the same six distortion presets. A1, C1, D, E and F
  use pinhole cameras. Polynomial and additional lens checks remain in the
  separate Zig distortion verification.
- The shared-preset runs passed 12 A2 configurations, 744 B1 comparisons
  and 47,844 B2 probes. B2 skipped 1,938 inapplicable probes.
- After pairing the C1 deformation samples, all 949 C1 configurations
  passed. C2 passed all 17,790 on-sensor probes and skipped 4,740 off-sensor
  probes. Unscaled C1 results and all C2 probe results matched the previous
  runs exactly. Current [C1 CSV](../out/verif_c1_material_recovery/configurations.csv)
  and [C2 CSV](../out/verif_c2_distorted_material_recovery/configurations.csv)
  record requested and effective deformation.

## Pending Figure 5 work

Figure 5 still uses the 30° Regular setting and the original Strong barrel
coefficients $k_1=-0.15$, $k_2=0.03$. On the standard 1024×1024 camera they
shift a corner pixel centre by about **0.64 px**. On a centred, sensor-aligned
500 px square the edge bows only **0.026 px** relative to the chord between
its distorted endpoints.

The main B1 sweep already includes Regular elements at **0° and 500 px**
under every lens, so an aligned Figure 5 can use that existing configuration.
The figure generator renders its own panels from the selected settings.
Select the 0° case in [paper_figs_b1_assets.py](paper_figs_b1_assets.py), tune Strong barrel
in [verif_params.py](verif_params.py), and rerun all four distortion studies
for the new coefficients. Report maximum displacement across the sensor
and visible edge bow separately. Compare the milder presets on the same
sensor and distinguish synthetic stress settings from measured calibrations.
No lens or Figure 5 changes were applied in this investigation.

## Rerun and rebuild

From the repository root, using the project virtual environment:

```bash
.venv/bin/python verif/compile_verif.py
.venv/bin/python verif/run_verif_all.py --case A2 --case B1 --case B2 --case C2
.venv/bin/python verif/gen_all_paper_figs_assets.py
latexmk -cd -pdf out/paper_new_figs/paper_new.tex
```

The compile step can be skipped when the native binaries are current.
The paper generator also reads C1 results from
`out/verif_c1_material_recovery/`. Add `--case C1` to the run command if
those CSVs need refreshing. Run the verification runner without
`--case` flags to execute all studies. See [verification setup](README.md).

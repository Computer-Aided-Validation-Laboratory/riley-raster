# Verification skip reasons

The counts below come from the full [verification run](results/domain_1e-9/summary.csv) with a Newton parent-domain tolerance of (10^{-9}) and a B2 edge offset of (10^{-5}) px.

| Case | Skipped | Reason |
| --- | ---: | --- |
| A1 · Element reprojection | 27 frames | 15 legacy bulge frames are outside the element-specific stable ranges. Another 12 tangential frames are outside the ±20% displacement sweep. The excluded frame indices are listed in [verif_params.py](verif_params.py). |
| B2 · Edge detection | 958 edge locations | The projected element edge point lies outside the sensor, so its containing pixel is unavailable for the bracket. |
| B2 · Edge detection | 257 axis checks | The horizontal or vertical probe axis is nearly tangent to the projected **element** edge. Its absolute unit-normal component is below `B2_MIN_NORMAL`, so the offset gives too little separation across the edge for a reliable bracket. This can occur anywhere on the sensor. |
| C2 · Distorted material recovery | 3,056 material points | The distorted forward projection lands outside the sensor, so there is no pixel to use for material recovery. |
| D · Multiroot | 106,996 comparisons | Forced-single solves on rays with multiple reference roots are negative controls and are excluded from acceptance scoring. |
| D · Multiroot | 88 rays | Reference roots have nearly tied depths, so the test excludes these rays from nearest-root scoring. |

C1 separately excluded 17 candidate geometries that exceeded the 20% midside displacement limit before evaluation. C2 excluded zero candidates at that geometry filter. These exclusions are recorded in the per-case `excluded_midside_offsets.csv` files and do not contribute to the skip totals.

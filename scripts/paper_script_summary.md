# Riley paper cases

## Verification

| Case | What it tests | Analysis script |
| --- | --- | --- |
| 1. Solver reprojection | Projects known parent coordinates through sheared and bulged elements, recovers them with the Newton solver, and measures raster-space reprojection error and iteration count. | [paper_verif_1.py](paper_verif_1.py) |
| 2. Single-element silhouettes | Renders sheared and bulged elements with a pinhole camera. Compares the rendered masks, areas, and centroids with independently constructed references to check the full rasterisation pipeline. | [paper_verif_2.py](paper_verif_2.py) |
| 3. Sub-sample refinement | Renders rabbit silhouettes at two sensor resolutions and increasing pixel sub-sampling levels. Measures image RMSE against the finest render to check how the silhouette converges. | [paper_verif_3.py](paper_verif_3.py) |
| 4. Depth-buffer visibility | Renders overlapping meshes and compares the foreground pixels with a render of the front mesh alone. Checks that nearer elements remain visible when meshes overlap, including mixed element orders. | [paper_verif_4.py](paper_verif_4.py) |
| 5. Lens distortion round-trip | Applies forward and inverse lens distortion to sampled image points. Measures coordinate recovery error and tracks where the inverse solver converges. | [paper_verif_5.py](paper_verif_5.py) |
| 6. Silhouettes with lens distortion | Renders individual elements through lens distortion. Compares their masks and centroids with references built by independently distorting sampled element boundaries. | [paper_verif_6.py](paper_verif_6.py) |

[run_all_paper_verif.py](run_all_paper_verif.py) generates the data and runs all six analyses. Cases 5 and 6 save their tables and figures alongside their verification data.

## Benchmarks

| Case | What it tests | Analysis script |
| --- | --- | --- |
| 1. Raster loop throughput | Fills the sensor with a minimal mesh and measures single-thread raster throughput across element types. Compares nodal interpolation with direct and lookup-table Catmull–Rom texture sampling. | [paper_bench1_raster_assets.py](paper_bench1_raster_assets.py) |
| 2. Geometry throughput | Renders dense plate meshes and measures geometry preprocessing time, nodes per second, and elements per second across element types. | [paper_bench2_geom_assets.py](paper_bench2_geom_assets.py) |
| 3. Optimisation ablation | Renders sphere meshes with all four combinations of scalar or SIMD execution and padded bounding boxes or adaptive hulls. Measures the separate and combined effects on geometry time, raster time, and end-to-end time. | [paper_bench3_ablation_assets.py](paper_bench3_ablation_assets.py) |
| 4. Stereo DIC UQ thread scaling | Renders a deforming plate with a hole from two cameras. Varies thread count and render-group layout, and compares in-memory output with disk output using raster and end-to-end throughput. | [paper_bench4_threading_assets.py](paper_bench4_threading_assets.py) |

[run_all_paper_bench.py](run_all_paper_bench.py) generates the benchmark data and exports the paper tables and figures.

## Stereo DIC capability demonstration

[paper_cap_demo.py](paper_cap_demo.py) renders a calibration target and the deforming plate, reconstructs the displacement field with PyVale stereo DIC, and plots it alongside the finite-element displacement field. The comparison demonstrates the workflow from synthetic image generation to displacement reconstruction.

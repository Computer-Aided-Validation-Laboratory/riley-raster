# Run the Riley paper cases

Run these commands from the Riley checkout. Use Zig 0.17.1 and a Python environment with NumPy, Matplotlib, and Pillow. Benchmark 5 requires an x86-64 CPU that can run all five targets, including x86-64-v4.

## Prepare input data

Verification cases 1–6 use files included in the checkout and need no data generation.

On a fresh checkout, generate the benchmark meshes once before running the benchmarks. Run the generator from the repository root in a Python environment with Riley installed so it can import `riley.python.meshconv`.

```bash
python data/bench/gen_bench_data.py
```

The generator writes untracked CSVs under `data/bench/`. Benchmarks 1, 2, 3, and 5 use the `*_fullraster`, `*_geom_1e5`, and `*_sphere2000` datasets. The smoke run uses `*_geom_1e2` for Benchmark 2. You can also copy these generated directories from another checkout.

For the full Benchmark 4, use the prepared `platehole3d_6mr_63f` CSV dataset. Place it in `data/FE/platehole3d_6mr_63f/` or use a sibling checkout at `../riley-raster-data-fe/data/platehole3d_6mr_63f/`. For a dataset elsewhere, pass `--dicuq-data /path/to/platehole3d_6mr_63f` to the benchmark runner. The dataset directory must contain `coords.csv`, `connect.csv`, `uvs.csv`, and `field_disp_x.csv`, `field_disp_y.csv`, and `field_disp_z.csv`. Benchmark 4 smoke runs use the bundled `data/FE/platehole3d_2mr_7f/` dataset.

## Compile once

```bash
python scripts/compile_verif.py
python scripts/compile_benchmarks.py
```

These commands install the ReleaseFast executables in `bin/`. The benchmark compiler includes the standard catalog, both `sphere2000` variants, and all five Benchmark 5 CPU targets. Recompile when the Riley source or build settings change.

## Run and analyse

```bash
python scripts/run_all_paper_verif.py
python scripts/run_all_paper_bench.py
```

The first command runs verification cases 1–6. The second runs benchmarks 1–5 with 25 repetitions per configuration by default. Both run the Python analyses automatically and print the results directory.

- Verification writes `verif_1/` through `verif_6/` directly under `out/verif_<timestamp>/`. The run's `paper/` directory holds the manuscript assets for all six cases.
- The benchmark run keeps raw CSVs by benchmark and configuration under `out/paper/benchmark_paper_<timestamp>/`. Its `paper/` directory holds the exported tables and figures. Benchmark 5 keeps its per-target logs and version files in `bench5_simd/` and exports `bench5_summary.csv` and `bench5_tabs.tex` to `paper/`.
- Pass `--paper-dir ~/paper-riley-raster` to either runner to export assets directly into the manuscript checkout.

See [the paper script summary](paper_script_summary.md) for the cases and their individual analysis scripts. Benchmark 5 can also run by itself with `python scripts/paper_bench5_simd.py`.

To regenerate the Benchmark 1 table from existing data, set `run` to the directory printed by the batch runner.

```bash
run="out/paper/benchmark_paper_<timestamp>"
RILEY_PAPER_BENCH_ROOT="$run" RILEY_PAPER_VERIF_ROOT="$run/analysis" \
  RILEY_PAPER_DIR="$run/paper" python scripts/paper_bench1_raster_assets.py
```

## Change the benchmark setup

The `study_*.py` scripts define specialised experiment sweeps and defaults. For Benchmark 4, edit `EXPERIMENT_5_TOTAL_ACTIVE_THREADS` and `EXPERIMENT_5_RENDER_GROUP_COUNTS` in [study_dicuq.py](study_dicuq.py) to change the thread budgets and render-group layouts. The default sweep is 1, 2, 4, 8, 16, 32, and 64 software threads. Smoke runs use at most two.

[run_all_paper_bench.py](run_all_paper_bench.py) sets the paper run count, smoke sizes, Benchmark 3 hull variants, and Benchmark 4's LUT-lerp sampling mode. Benchmark 5's CPU targets are listed in [benchmark_catalog.py](benchmark_catalog.py), and its single-thread workload is set in [paper_bench5_simd.py](paper_bench5_simd.py).

## Smoke runs

```bash
python scripts/compile_verif.py --smoke
python scripts/run_all_paper_verif.py --smoke
python scripts/run_all_paper_bench.py --smoke
```

Verification uses separately installed Debug smoke binaries. The benchmark smoke run uses the prebuilt benchmark binaries with a reduced workload and one repetition.

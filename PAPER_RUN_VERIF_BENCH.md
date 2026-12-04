# Run the Riley paper cases

Run these commands from the Riley checkout. Use Zig 0.17.1 and a Python environment with NumPy, Matplotlib, and Pillow. Benchmark 5 requires an x86-64 CPU that can run all five targets, including x86-64-v4.

## Compile once

```bash
python scripts/compile_verif.py
python scripts/compile_benchmarks.py paper_bench paper_bench5_simd
```

These commands install the ReleaseFast executables in `bin/`. Recompile when the Riley source or build settings change.

## Run and analyse

```bash
python scripts/run_all_paper_verif.py
python scripts/run_all_paper_bench.py
```

The first command runs verification cases 1–6. The second runs benchmarks 1–5 with 25 repetitions per configuration by default. Both run the Python analyses automatically and print the new results directory under `out/paper/`.

- Verification CSVs and images are under `verif/verif_1` through `verif/verif_6` within the run. The manuscript exports for cases 1–4 are in `paper/`. Cases 5 and 6 also write their tables and figures beside their data.
- The benchmark run keeps raw CSVs by benchmark and configuration. Its `paper/` directory holds the exported tables and figures. Benchmark 5 keeps its per-target logs and version files in `bench5_simd/` and exports `bench5_summary.csv` and `bench5_tabs.tex` to `paper/`.
- Pass `--paper-dir ~/paper-riley-raster` to either runner to export assets directly into the manuscript checkout. For benchmark 4, use `--dicuq-data /path/to/platehole3d_6mr_63f` if the dataset is outside the Riley or sibling `riley-raster-data-fe` checkout.

See [the paper script summary](scripts/paper_script_summary.md) for the cases and their individual analysis scripts. Benchmark 5 can also run by itself with `python scripts/paper_bench5_simd.py`.

To regenerate the Benchmark 1 table from existing data, set `run` to the directory printed by the batch runner.

```bash
run="out/paper/benchmark_paper_<timestamp>"
RILEY_PAPER_BENCH_ROOT="$run" RILEY_PAPER_VERIF_ROOT="$run/analysis" \
  RILEY_PAPER_DIR="$run/paper" python scripts/paper_bench1_raster.py
```

## Smoke runs

```bash
python scripts/compile_verif.py --smoke
python scripts/run_all_paper_verif.py --smoke
python scripts/run_all_paper_bench.py --smoke
```

Verification uses separately installed Debug smoke binaries. The benchmark smoke run uses the prebuilt benchmark binaries with a reduced workload and one repetition.

# Riley Paper Benchmarks

Standalone compilation and runner scripts for running the Riley paper
benchmarks on local workstations or HPC/compute clusters.

The compiler uses Zig 0.17.1 from PATH or the virtual environment's
`ziglang` package. Builds use Riley's pinned Luca and Lagomath dependencies
unless explicit overrides are supplied.

## 1. Clone Repositories

Clone `riley-raster` and the Benchmark 4 FE dataset repository
(`riley-raster-data-fe`) side-by-side in the same parent directory so the
Benchmark 4 scripts automatically locate the dataset:

```bash
git clone https://github.com/Computer-Aided-Validation-Laboratory/riley-raster.git
git clone https://github.com/Computer-Aided-Validation-Laboratory/riley-raster-data-fe.git
cd riley-raster
```

## 2. Environment Setup

From the repository root, create a virtual environment and editable-install
Riley with the `dev` extras (Python 3.11+ required):

```bash
# Option A: standard venv + pip
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip
pip install -e ".[dev]"

# Option B: uv (faster, if available on the cluster)
uv venv
source .venv/bin/activate
uv pip install -e ".[dev]"
```

Verify that `ziglang` is available in the venv:

```bash
python -m ziglang version
```

## 3. Compile Benchmark Binaries

Compile all benchmark binaries into `./bin/` (ReleaseFast, f64):

```bash
python bench/compile_benchmarks.py
```

With Luca and Lagomath checked out as siblings, use the same compiler script
with explicit overrides on Linux or macOS:

```bash
RILEY_ZIG_FORKS=../lagomath:../luca-render python bench/compile_benchmarks.py
```

Use a semicolon between paths on Windows. See the
[developer setup](../dev/README.md#editable-dependencies) for checkout details.

Useful options:
- `--jobs N`: concurrent builds for the Benchmark 6 SIMD matrix (default: `2`).
- `--bin-dir PATH`: custom output directory for compiled binaries (default: `./bin`).
- Build a subset of groups: `python bench/compile_benchmarks.py paper_bench cylinder_tess paper_bench6_simd`

## 4. Run Benchmarks

Each script writes timestamped results to `./out/<bench_name>_paper_<timestamp>/`
(or pass `--out-dir PATH` to choose a specific directory). You can run `--smoke`
first on any script for a quick sanity check before submitting a full job.

| Script | Description | Typical Runtime (8-core ref) |
| :--- | :--- | :--- |
| `bench/run_bench1_fullraster.py` | Full-frame rasteriser throughput | ~20 s |
| `bench/run_bench2_geom.py` | Geometry processing throughput | ~25 s |
| `bench/run_bench3_sphere2000.py` | Sphere2000 SIMD & hull ablation | ~1 min |
| `bench/run_bench4_dicuq_pinhole.py` | DIC UQ multi-thread scaling (pinhole) | ~4.5 h (1–8c); ~5–6.5 h (1–64c) |
| `bench/run_bench4_dicuq_distort.py` | DIC UQ multi-thread scaling (distorted) | ~4.5 h (1–8c); ~5–6.5 h (1–64c) |
| `bench/run_bench4_dicuq.py` | DIC UQ multi-thread scaling (both) | ~9 h (1–8c); ~10–13 h (1–64c) |
| `bench/run_bench5_cylinder_tess.py` | Cylinder sub-tessellation accuracy & speed | ~25 min |
| `bench/run_bench6_simd.py` | SIMD CPU-architecture target sweep | ~16 min |

### Quick Smoke Check

```bash
python bench/run_bench1_fullraster.py --smoke
python bench/run_bench2_geom.py --smoke
python bench/run_bench3_sphere2000.py --smoke
python bench/run_bench4_dicuq_pinhole.py --smoke
python bench/run_bench4_dicuq_distort.py --smoke
python bench/run_bench5_cylinder_tess.py --smoke
python bench/run_bench6_simd.py --smoke
```

### Full Paper Runs

```bash
python bench/run_bench1_fullraster.py
python bench/run_bench2_geom.py
python bench/run_bench3_sphere2000.py
python bench/run_bench5_cylinder_tess.py
python bench/run_bench6_simd.py
```

For **Benchmark 4 (threading scaling)**, both scripts automatically sweep
powers of two from 1 to 64 threads (`1, 2, 4, 8, 16, 32, 64`) by default
and can be submitted as two separate jobs (pinhole and distorted):

```bash
python bench/run_bench4_dicuq_pinhole.py
python bench/run_bench4_dicuq_distort.py
```

Optional overrides: `--max-threads N` (cap at a smaller power of two) or
`--threads 1,2,4,8,...` (explicit comma-separated list).

If the paper FE dataset (`platehole3d_6mr_63f`) is stored outside the default
location (`./data/FE/platewithhole/platehole3d_6mr_63f` or sibling
`../riley-raster-data-fe/data/platehole3d_6mr_63f`), pass `--dicuq-data PATH`.

## 5. Slurm Cluster Submission

Example Slurm scripts are provided for two clusters:
- `bench/slurm_oxford/` — Oxford ARC (`short` partition, EPYC nodes; uncomment `#SBATCH --constraint=...` after checking `sinfo -o "%N %c %f"`).
- `bench/slurm_swansea/` — Swansea Sunbird2 (`compute` partition; replace `#SBATCH --account=scwXXXX` with your project account).

All benchmark jobs request a dedicated node (`--nodes=1 --exclusive`) to avoid
cache and memory-bandwidth interference from co-scheduled jobs.

**Important:** Run all `sbatch` commands from the `riley-raster` repository
root (e.g., `cd ~/riley-raster`) so relative paths to `.venv/`, `bench/`,
`bin/`, and `out/` resolve correctly.

```bash
cd ~/riley-raster

# Choose your cluster directory (slurm_oxford or slurm_swansea)
SLURM_DIR=bench/slurm_oxford
mkdir -p logs

# 1) Compile on a compute node of the target architecture
CID=$(sbatch --parsable ${SLURM_DIR}/compile_benchmarks.slurm)

# 2) Submit benchmark jobs once compilation succeeds
sbatch --dependency=afterok:${CID} ${SLURM_DIR}/run_bench_short.slurm
sbatch --dependency=afterok:${CID} ${SLURM_DIR}/run_bench4_dicuq_pinhole.slurm
sbatch --dependency=afterok:${CID} ${SLURM_DIR}/run_bench4_dicuq_distort.slurm
```

## 6. Returning Results

All benchmark outputs and node `lscpu` snapshots are written under `./out/`.
Archive the entire directory and send it back:

```bash
tar -czf results_<cluster>.tar.gz out/
```

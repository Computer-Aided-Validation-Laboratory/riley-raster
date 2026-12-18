#!/bin/bash
#SBATCH --job-name=riley_bench_short
#SBATCH --partition=short
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=64
#SBATCH --exclusive
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
#SBATCH --error=logs/%x_%j.err
# Dedicated node (--exclusive) avoids cache/memory-bandwidth interference.
# Optional: target EPYC nodes (check feature tags with: sinfo -o "%N %c %f").
##SBATCH --constraint=epyc

set -euo pipefail

mkdir -p logs out
echo "Host: $(hostname)"
lscpu > "out/${SLURM_JOB_NAME}_${SLURM_JOB_ID}_lscpu.txt"

source .venv/bin/activate

python bench/run_bench1_fullraster.py
python bench/run_bench2_geom.py
python bench/run_bench3_sphere2000.py
python bench/run_bench5_cylinder_tess.py
python bench/run_bench6_simd.py

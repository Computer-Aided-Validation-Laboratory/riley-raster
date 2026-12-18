#!/bin/bash
#SBATCH --job-name=riley_bench4_distort
#SBATCH --partition=compute
# Replace scwXXXX with your Supercomputing Wales / Sunbird2 project account.
#SBATCH --account=scwXXXX
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=64
#SBATCH --exclusive
#SBATCH --time=10:00:00
#SBATCH --output=logs/%x_%j.out
#SBATCH --error=logs/%x_%j.err
# Dedicated node (--exclusive) avoids cache/memory-bandwidth interference.

set -euo pipefail

mkdir -p logs out
echo "Host: $(hostname)"
lscpu > "out/${SLURM_JOB_NAME}_${SLURM_JOB_ID}_lscpu.txt"

source .venv/bin/activate

# Automatically sweeps 1, 2, 4, 8, 16, 32, 64 threads (distorted only).
python bench/run_bench4_dicuq_distort.py

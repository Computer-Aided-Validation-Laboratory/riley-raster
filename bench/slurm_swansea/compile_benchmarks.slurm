#!/bin/bash
#SBATCH --job-name=riley_compile_bench
#SBATCH --partition=compute
# Replace scwXXXX with your Supercomputing Wales / Sunbird2 project account.
#SBATCH --account=scwXXXX
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --time=00:30:00
#SBATCH --output=logs/%x_%j.out
#SBATCH --error=logs/%x_%j.err

set -euo pipefail

mkdir -p logs
echo "Host: $(hostname)"
lscpu | grep -E "Model name|Socket|Core|Thread|Flags" || true

source .venv/bin/activate
python -m ziglang version
python bench/compile_benchmarks.py --jobs "${SLURM_CPUS_PER_TASK:-4}"

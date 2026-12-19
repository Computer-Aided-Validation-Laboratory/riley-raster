#!/bin/bash
#SBATCH --job-name=riley_compile_bench
#SBATCH --partition=short
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --time=00:30:00
#SBATCH --output=logs/%x_%j.out
#SBATCH --error=logs/%x_%j.err
# Optional: pin to the target EPYC architecture so -Dcpu=native matches the
# benchmark nodes. Check available feature tags with: sinfo -o "%N %c %f"
##SBATCH --constraint=epyc

set -euo pipefail

mkdir -p logs
echo "Host: $(hostname)"
lscpu | grep -E "Model name|Socket|Core|Thread|Flags" || true

source .venv/bin/activate
python -m ziglang version
python bench/compile_benchmarks.py --jobs "${SLURM_CPUS_PER_TASK:-4}"

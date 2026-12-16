#!/usr/bin/env bash
# Run the existing Case D shards and compare their ray records as opaque bytes.
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."
baseline=out/multiroot_v5_baseline/verification
mode=${2-}
if (( $# < 1 || $# > 2 )) || [[ -n $mode && $mode != --compare-only && $mode != --spheres-only && $mode != --synthetic-only ]]; then
    echo "Usage: bash scripts/legacy/agent_verif_d.sh OUTPUT [--compare-only|--spheres-only|--synthetic-only]" >&2
    echo "Set RILEY_VERIF_BIN_DIR to use a saved verification build." >&2
    echo "Set RILEY_AGENT_D_SYNTHETIC_CPUS to choose synthetic worker affinity." >&2
    exit 2
fi
output=$(realpath -m -- "$1")
parts=(synthetic)
for scene in sphere200 sphere2000; do
    for element in tri6 quad8 quad9; do parts+=("${scene}_${element}"); done
done

if [[ -z $mode || $mode == --synthetic-only ]]; then
    sha256sum --check --status "$baseline/case-d-manifest.sha256" || {
        echo "Case D fixture differs from the v5 manifest." >&2
        exit 2
    }
fi
case $mode in
    --spheres-only) parts=("${parts[@]:1}") ;;
    --synthetic-only) parts=(synthetic) ;;
esac

if [[ $mode != --compare-only ]]; then
    mkdir -p -- "$output/parts"
    export PYTHONPATH=verif OPENBLAS_NUM_THREADS=1
    jobs=()
    launch() {
        local part=$1 cpus=$2
        shift 2
        local dest="$output/parts/$part"
        mkdir -- "$dest"
        (
            code=0
            taskset -c "$cpus" .venv/bin/python -u "$@" --output "$dest" \
                > "$dest/run.log" 2>&1 || code=$?
            printf '%s\n' "$code" > "$dest/exit_code"
            if [[ $code != 0 && $code != 1 ]]; then exit "$code"; fi
            test ! -e "$dest/d_multiroot/exception.log"
        ) &
        jobs+=("$!")
    }
    cpu=5
    for part in "${parts[@]}"; do
        if [[ $part == synthetic ]]; then
            launch "$part" "${RILEY_AGENT_D_SYNTHETIC_CPUS:-0-3,12-15}" "$baseline/run_d_synthetic.py"
        else
            # The sphere workload is fixed. Smoke skips loading the synthetic manifest.
            launch "$part" "$cpu" verif/verif_d_multiroot.py --smoke --case-id "$part"
            cpu=$((cpu+1))
        fi
    done
    failed=0
    for job in "${jobs[@]}"; do wait "$job" || failed=1; done
    if (( failed )); then
        echo "Case D execution failed. See $output/parts/*/run.log." >&2
        exit 2
    fi
fi

status=0
for part in "${parts[@]}"; do
    path="parts/$part/d_multiroot/results.csv"
    if [[ ! -s $baseline/$path || ! -s $output/$path ]]; then
        echo "Case D $part: missing results"
        status=2
    elif cmp -s -- "$baseline/$path" "$output/$path"; then
        continue
    else
        code=$?
        if (( code == 1 )); then
            code=0
            .venv/bin/python scripts/legacy/agent_verif_d_diff.py "$part" "$baseline/$path" "$output/$path" || code=$?
            if (( code > status )); then status=$code; fi
        else
            echo "Case D $part: comparison failed"
            status=2
        fi
    fi
done
if (( status == 0 )); then echo "Case D: all ${#parts[@]} selected ray outputs match v5."; fi
exit "$status"

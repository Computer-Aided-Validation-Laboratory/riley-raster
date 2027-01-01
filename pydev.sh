#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

for dep in lagomath luca-render; do
    if [[ ! -f "$root/../$dep/build.zig.zon" ]]; then
        echo "Missing local dependency: $root/../$dep/build.zig.zon" >&2
        exit 1
    fi
done

export RILEY_ZIG_FORKS="$root/../lagomath:$root/../luca-render"
exec python -m pip install -e "$root" "$@"

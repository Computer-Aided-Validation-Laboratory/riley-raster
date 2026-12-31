#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd -- "$root"

for dep in lagomath luca-render; do
    if [[ ! -f "../$dep/build.zig.zon" ]]; then
        echo "Missing local dependency: ../$dep/build.zig.zon" >&2
        exit 1
    fi
done

exec zig build --fork=../lagomath --fork=../luca-render "$@"

# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Diagnose changed Case D ray records without printing the CSV contents."""

import csv
import sys
from itertools import zip_longest
from pathlib import Path

IDENTITY_FIELDS = ("case_id", "ray_id", "mode")
MAX_EXAMPLES = 5


def compare(part, baseline, candidate):
    with baseline.open(newline="") as ref_file, candidate.open(newline="") as new_file:
        reference, result = csv.DictReader(ref_file), csv.DictReader(new_file)
        if set(reference.fieldnames or ()) != set(result.fieldnames or ()):
            print(f"Case D {part}: ray output schema changed")
            return 1

        changed = 0
        for before, after in zip_longest(reference, result):
            if before == after:
                continue
            if before is None or after is None:
                print(f"Case D {part}: ray record count changed")
                return 1
            key = tuple(before.get(field, "") for field in IDENTITY_FIELDS)
            if key != tuple(after.get(field, "") for field in IDENTITY_FIELDS):
                print(f"Case D {part}: ray identity or order changed at {key[1]} ({key[2]})")
                return 1
            changed += 1
            if changed <= MAX_EXAMPLES:
                fields = ", ".join(str(field) for field in before if before[field] != after.get(field))
                print(f"Case D {part}: {key[1]} ({key[2]}) changed {fields}")
        if changed:
            print(f"Case D {part}: {changed:,} ray records changed")
        return int(changed != 0)


if __name__ == "__main__":
    try:
        raise SystemExit(compare(sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])))
    except (OSError, csv.Error) as error:
        print(f"Case D comparison failed: {error}", file=sys.stderr)
        raise SystemExit(2) from None

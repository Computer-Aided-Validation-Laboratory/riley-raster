#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run a mesh refinement sweep across all Riley element types and write
NUM_ELEMS.json."""
from __future__ import annotations

import json
from pathlib import Path

from run_sim import run_simulation, sim_dir

# ------------------------------------------------------------------------------
# Sweep Configuration Constants
# ------------------------------------------------------------------------------
USE_PLASTICITY: bool = False
MESH_DIMS: int = 2  # 2 or 3
LOCAL_NOTCH_REFINEMENT: bool = False
ELEM_TYPES: tuple[str, ...] = ("tri3", "tri6", "quad4", "quad8", "quad9")
# Refinement levels targeting ~1e2, ~1e3, ~1e4, ~1e5 elements in 2D uniform
# meshes (mesh_size = 4.0 / mesh_ref on a 25x35 mm notched plate).
MESH_REF_LEVELS: tuple[int, ...] = (1, 4, 12, 32)
NUM_THREADS: int = 4


def main() -> int:
    base: Path = sim_dir()
    manifest: dict[str, object] = {
        "dims": MESH_DIMS,
        "use_plasticity": USE_PLASTICITY,
        "local_notch_refinement": LOCAL_NOTCH_REFINEMENT,
        "mesh_ref_levels": list(MESH_REF_LEVELS),
        "elem_types": list(ELEM_TYPES),
        "cases": {},
    }
    cases: dict[str, dict[str, object]] = {}

    for elem_type in ELEM_TYPES:
        cases[elem_type] = {}
        for mesh_ref in MESH_REF_LEVELS:
            result = run_simulation(
                dims=MESH_DIMS,
                use_plasticity=USE_PLASTICITY,
                elem_type=elem_type,
                mesh_ref=mesh_ref,
                local_notch_ref=LOCAL_NOTCH_REFINEMENT,
                n_threads=NUM_THREADS,
            )
            cases[elem_type][str(mesh_ref)] = {
                "stem": result["stem"],
                "num_elems": result["num_elems"],
                "csv_dir": result["csv_dir"],
            }

    manifest["cases"] = cases
    manifest_path = base / "NUM_ELEMS.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"[notchedplate] Wrote manifest: {manifest_path}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

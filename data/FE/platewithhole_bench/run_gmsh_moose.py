"""Run Gmsh then MOOSE (pyvale bundled rabbit-fem) for the benchmark plate-with-hole mesh."""
from __future__ import annotations

import shutil
import tempfile
import time
from pathlib import Path

from pyvale.mooseherder import GmshRunner, MooseRunner

BASE_DIR = Path(__file__).resolve().parent
GMSH_FILE = BASE_DIR / "platehole3d.geo"
MOOSE_FILE = BASE_DIR / "platehole3d.i"
MESH_RATIO = 6
END_TIME = 1
MESH_NAME = f"platehole3d_{MESH_RATIO}.msh"
OUTPUT_BASE = f"platehole3d_{MESH_RATIO}mr_{END_TIME}f"


def main() -> None:
    # 1. Run Gmsh
    print(f"Running Gmsh on {GMSH_FILE} (MR={MESH_RATIO})...")
    t0 = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="riley-gmsh-plate-") as tmp:
        out_dir = Path(tmp) / "run"
        gmsh_runner = GmshRunner(
            geo_file=GMSH_FILE,
            mesh_dims=3,
            mesh_order=2,
            output_file_name=MESH_NAME,
        )
        gmsh_runner.run(output_dir=out_dir)
        mesh_dst = BASE_DIR / MESH_NAME
        shutil.copy2(out_dir / MESH_NAME, mesh_dst)
    print(f"Gmsh finished in {time.perf_counter() - t0:.2f}s -> {mesh_dst}")

    # 2. Run MOOSE (rabbit-fem, SMP)
    print(f"Running MOOSE on {MOOSE_FILE}...")
    t1 = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="riley-moose-plate-") as tmp:
        out_dir = Path(tmp) / "run"
        moose_runner = MooseRunner(
            n_tasks=None,
            n_threads=8,
            output_file_base=OUTPUT_BASE,
        )
        moose_runner.run(MOOSE_FILE, output_dir=out_dir, input_root=BASE_DIR)
        exodus_dst = BASE_DIR / f"{OUTPUT_BASE}.e"
        shutil.copy2(out_dir / f"{OUTPUT_BASE}.e", exodus_dst)
    print(f"MOOSE finished in {time.perf_counter() - t1:.2f}s -> {exodus_dst}")


if __name__ == "__main__":
    main()

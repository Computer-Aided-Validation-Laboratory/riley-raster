"""Generate HEX8/HEX20/HEX27 cylinder meshes and run MOOSE compression sims via pyvale."""
from __future__ import annotations

import shutil
import tempfile
import time
from pathlib import Path

from pyvale.mooseherder import GmshRunner, MooseRunner

BASE_DIR = Path(__file__).resolve().parent
HEX_GEO = BASE_DIR / "cylinder_hex.geo"
MOOSE_TEMPLATE = BASE_DIR / "cylinder_comp.i"

# (surface_name, elem_order, second_order_incomplete, mesh_name, output_base)
HEX_CASES: tuple[tuple[str, int, int, str, str], ...] = (
    ("quad4", 1, 0, "cylinder_hex8.msh", "cylinder_quad4_out"),
    ("quad8", 2, 1, "cylinder_hex20.msh", "cylinder_quad8_out"),
    ("quad9", 2, 0, "cylinder_hex27.msh", "cylinder_quad9_out"),
)


def main() -> None:
    geo_src = HEX_GEO.read_text()
    moose_src = MOOSE_TEMPLATE.read_text()

    for surf_name, order, incomplete, mesh_name, out_base in HEX_CASES:
        print("=" * 80)
        print(f"Running {surf_name} (order={order}, incomplete={incomplete})...")
        t0 = time.perf_counter()

        # 1. Run Gmsh with variant-specific geo file.
        geo_text = (
            geo_src
            .replace('file_name = "cylinder_hex.msh";', f'file_name = "{mesh_name}";')
            .replace("elem_order = 2;", f"elem_order = {order};")
            .replace("second_order_incomplete = 0;", f"second_order_incomplete = {incomplete};")
        )
        with tempfile.TemporaryDirectory(prefix=f"riley-gmsh-{surf_name}-") as tmp:
            tmp_path = Path(tmp)
            in_dir = tmp_path / "in"
            in_dir.mkdir()
            geo_tmp = in_dir / f"cylinder_{surf_name}.geo"
            geo_tmp.write_text(geo_text)
            out_dir = tmp_path / "run"
            gmsh_runner = GmshRunner(
                geo_file=geo_tmp,
                mesh_dims=3,
                mesh_order=order,
                output_file_name=mesh_name,
            )
            gmsh_runner.run(output_dir=out_dir)
            mesh_dst = BASE_DIR / mesh_name
            shutil.copy2(out_dir / mesh_name, mesh_dst)
        print(f"  Gmsh finished in {time.perf_counter() - t0:.2f}s -> {mesh_dst.name}")

        # 2. Run MOOSE compression simulation.
        t1 = time.perf_counter()
        moose_text = moose_src.replace("file = 'cylinder.msh'", f"file = '{mesh_name}'")
        with tempfile.TemporaryDirectory(prefix=f"riley-moose-{surf_name}-") as tmp:
            tmp_path = Path(tmp)
            # Stage a sibling input root containing the modified .i, mesh, and solver includes.
            in_root = tmp_path / "in"
            in_root.mkdir()
            for name in (mesh_name, "solver_mechanics_smp.i", "solver_smp.i"):
                shutil.copy2(BASE_DIR / name, in_root / name)
            moose_in = in_root / f"cylinder_{surf_name}.i"
            moose_in.write_text(moose_text)

            out_dir = tmp_path / "run"
            moose_runner = MooseRunner(
                n_tasks=None,
                n_threads=4,
                output_file_base=out_base,
            )
            moose_runner.run(moose_in, output_dir=out_dir, input_root=in_root)
            exodus_dst = BASE_DIR / f"{out_base}.e"
            shutil.copy2(out_dir / f"{out_base}.e", exodus_dst)
        print(f"  MOOSE finished in {time.perf_counter() - t1:.2f}s -> {exodus_dst.name}")


if __name__ == "__main__":
    main()

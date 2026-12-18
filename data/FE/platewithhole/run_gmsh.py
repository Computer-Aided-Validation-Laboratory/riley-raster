"""Run Gmsh for the 3D plate-with-hole mesh using pyvale's bundled GmshRunner."""
import shutil
import tempfile
import time
from pathlib import Path
from pyvale.mooseherder import GmshRunner


BASE_DIR = Path(__file__).resolve().parent
GMSH_FILE = BASE_DIR / "platehole3d.geo"
OUTPUT_MESH = "platehole3d.msh"


def main() -> None:
    gmsh_runner = GmshRunner(
        geo_file=GMSH_FILE,
        mesh_dims=3,
        output_file_name=OUTPUT_MESH,
    )
    print(f"Running Gmsh on {GMSH_FILE}")
    gmsh_start = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="riley-gmsh-plate-") as tmp:
        out_dir = Path(tmp) / "run"
        gmsh_runner.run(output_dir=out_dir)
        dst = BASE_DIR / OUTPUT_MESH
        shutil.copy2(out_dir / OUTPUT_MESH, dst)
    gmsh_run_time = time.perf_counter() - gmsh_start

    print()
    print("=" * 80)
    print(f"Gmsh run time = {gmsh_run_time:.2f} seconds (saved: {dst})")
    print("=" * 80)
    print()


if __name__ == "__main__":
    main()

"""Run Gmsh for the 3D curved higher-order cylinder mesh using pyvale's bundled GmshRunner."""
import shutil
import tempfile
import time
from pathlib import Path
from pyvale.mooseherder import GmshRunner


BASE_DIR = Path(__file__).resolve().parent
GMSH_FILE = BASE_DIR / "cylinder.geo"
OUTPUT_MESH = "cylinder.msh"


def main() -> None:
    gmsh_runner = GmshRunner(
        geo_file=GMSH_FILE,
        mesh_dims=3,
        mesh_order=2,
        output_file_name=OUTPUT_MESH,
    )
    print(f"Running Gmsh on {GMSH_FILE}")
    gmsh_start = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="riley-gmsh-cyl-") as tmp:
        out_dir = Path(tmp) / "run"
        result = gmsh_runner.run(output_dir=out_dir)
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

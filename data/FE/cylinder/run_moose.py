"""Run the 3D cylinder compression simulation using pyvale's bundled rabbit-fem MooseRunner."""
import shutil
import tempfile
import time
from pathlib import Path
from pyvale.mooseherder import MooseRunner


BASE_DIR = Path(__file__).resolve().parent
MOOSE_FILE = BASE_DIR / "cylinder_comp.i"
OUTPUT_BASE = "cylinder_comp_out"


def main() -> None:
    moose_runner = MooseRunner(
        n_tasks=None,
        n_threads=4,
        output_file_base=OUTPUT_BASE,
    )

    moose_start_time = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="riley-moose-cyl-") as tmp:
        out_dir = Path(tmp) / "run"
        moose_runner.run(MOOSE_FILE, output_dir=out_dir, input_root=BASE_DIR)
        exodus_src = out_dir / f"{OUTPUT_BASE}.e"
        exodus_dst = BASE_DIR / f"{OUTPUT_BASE}.e"
        shutil.copy2(exodus_src, exodus_dst)
    moose_run_time = time.perf_counter() - moose_start_time

    print()
    print("=" * 80)
    print(f"MOOSE run time = {moose_run_time:.3f} seconds (saved: {exodus_dst})")
    print("=" * 80)
    print()


if __name__ == "__main__":
    main()

# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Native transport and versioned case output."""
import argparse
import csv
from collections import Counter, defaultdict
import hashlib
import json
import math
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Lock
import time

# The suite parallelises across cameras, geometries, or dense configurations.
# The small matrix operations inside each job use one BLAS worker.
for variable in ("OPENBLAS_NUM_THREADS","OMP_NUM_THREADS","MKL_NUM_THREADS"):
    os.environ[variable]="1"

import numpy as np
import scipy

import verif_params as p

ROOT = Path(__file__).resolve().parents[1]
VERIF_DATA = Path(__file__).resolve().parent / "data"
EDGE_DATA = ROOT / "data" / "edge"
RABBIT_DATA = ROOT / "data" / "rabbits"
A1_A2_INPUTS = VERIF_DATA / "a1_a2_inputs.json"
TAGS = dict(zip(("A1","A2","B1","B2","C1","C2","D","E","F"), (
    "element_reprojection", "distortion_reprojection", "silhouette",
    "edge_detection", "material_recovery", "distorted_material_recovery",
    "pixel_integration", "visibility", "multiroot",
), strict=True))
SCHEMA = 1


def stem(case):
    return f"{case.lower()}_{TAGS[case]}"


def output_root(smoke, directory=None):
    if directory is not None:
        return Path(directory)
    root = ROOT / p.OUTPUT_DIR
    return root / "smoke" if smoke else root


def case_output_path(case, smoke, directory=None):
    name = f"verif_{stem(case)}" if directory is None else stem(case)
    return output_root(smoke, directory) / name


def binary():
    bin_dir = Path(
        os.environ.get("RILEY_VERIF_BIN_DIR", ROOT / "zig-out" / "bin")
    )
    return bin_dir / ("verif_atof_driver.exe" if os.name == "nt" else "verif_atof_driver")


def preflight(cases):
    for name,version,minimum in (("NumPy",np.__version__,(2,0)),("SciPy",scipy.__version__,(1,14))):
        match=re.match(r"(\d+)\.(\d+)",version)
        if not match or tuple(map(int,match.groups()))<minimum:
            raise SystemExit(f"{name} {version} is below {minimum[0]}.{minimum[1]}. "
                             "Install verif/requirements.txt in this environment.")
    if not (0 < p.RENDER_THREADS <= 12 and p.RENDER_BATCH > 0 and p.MAX_BATCH_BYTES > 0):
        raise SystemExit("Invalid verification thread, batch, or memory configuration.")
    if min(p.ACCURACY,p.ALIGNMENT,p.B2_TOL,p.F_ORACLE_TOL,p.F_DEPTH_TOL)<=0:
        raise SystemExit("Verification tolerances must be positive.")
    driver = binary()
    if not os.access(driver, os.X_OK):
        raise SystemExit(
            f"Missing executable:\n{driver}\n"
            "Run python verif/compile_verif.py"
        )
    if set(cases)&{"A1","A2"}:
        manifest=A1_A2_INPUTS
        if not manifest.is_file():
            raise SystemExit(f"Missing input fixture: {manifest}")
        if "A1" in cases:
            entries=json.loads(manifest.read_text())["cameras"]
            paths=[EDGE_DATA/entry["directory"]/f"{name}.csv" for entry in entries
                   for name in ("coords","connect","field_disp_x","field_disp_y","field_disp_z")]
            missing=[str(file) for file in paths if not file.is_file()]
            if missing:
                raise SystemExit("Missing input fixture(s):\n"+"\n".join(missing))
    if set(cases) & {"D", "E"}:
        needed = {(name, element) for name, elements in (
            ("riley", p.ELEMENTS), ("feebs", {pair[1] for pair in p.E_PAIRS}),
        ) for element in elements if name == "riley" or "E" in cases}
        absent = [str(path) for name, element in sorted(needed)
                  for file in ("coords", "connectivity")
                  if not (path := RABBIT_DATA / f"{name}_{element}" / f"{file}.csv").is_file()]
        if absent:
            raise SystemExit("Missing input mesh files:\n" + "\n".join(absent))


def camera(*, size=p.SIZE, principal=None, lens="none", ss=1, pixel=None):
    return dict(size=size, principal=principal if principal is not None else np.asarray(size)/2,
                pitch=p.PITCH, focal=p.FOCAL, ss=ss, lens=p.LENSES[lens], pixel=pixel)


def mesh(element, xyz, connect=None, value=1):
    return dict(element=element, xyz=xyz,
                connect=np.arange(len(xyz)) if connect is None else np.ravel(connect),
                value=value)


def clean(value):
    if isinstance(value, np.ndarray):
        return clean(value.tolist())
    if isinstance(value, np.generic):
        return clean(value.item())
    if isinstance(value, float) and not math.isfinite(value):
        return None
    if isinstance(value, dict):
        return {key: clean(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [clean(item) for item in value]
    return value


def encode(value):
    return json.dumps(clean(value), allow_nan=False, separators=(",", ":"))


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def stats(values, name):
    values = np.asarray(values)
    finite = values[np.isfinite(values)]
    return {
        f"{name}_count": len(finite),
        f"{name}_nonfinite": values.size - finite.size,
        f"{name}_rms": np.sqrt(np.mean(finite**2)) if finite.size else None,
        f"{name}_p99": np.percentile(finite, 99) if finite.size else None,
        f"{name}_max": finite.max() if finite.size else None,
    }


def csv_rows(path, rows):
    fields = list(dict.fromkeys(key for row in rows for key in row))
    with path.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fields or ("status",))
        writer.writeheader()
        for row in rows:
            writer.writerow({key: encode(value) if isinstance(value, (list, tuple, dict, np.ndarray))
                             else clean(value) for key, value in row.items()})


def summarize_modes(path, rows):
    """Write the D mode totals and counts by element, family and root count."""
    totals = defaultdict(Counter)
    groups = defaultdict(Counter)
    statuses = ("PASS", "FAIL", "UNRESOLVED", "SKIP_NOT_APPLICABLE")
    for row in rows:
        mode = row.get("mode") or "oracle"
        status = row["status"]
        totals[mode][status] += 1
        key = (mode, row.get("population"), row.get("element"),
               row.get("projected_family") or row.get("family"), row.get("root_count"))
        groups[key][status] += 1
    csv_rows(path/"mode_summary.csv", [
        dict(mode=mode, **{status: counter[status] for status in statuses})
        for mode, counter in totals.items()
    ])
    csv_rows(path/"stratified_summary.csv", [
        dict(mode=mode, population=population, element=element, family=family, root_count=root_count,
             **{status: counter[status] for status in statuses})
        for (mode, population, element, family, root_count), counter in groups.items()
    ])


class Case:
    def __init__(self, case, smoke, directory=None, *, output_path=None):
        self.case = case
        self.smoke = smoke
        self.path = Path(output_path) if output_path is not None else case_output_path(case, smoke, directory)
        self.path.mkdir(parents=True, exist_ok=True)
        self.failures = self.path / "failures"
        self.failures.mkdir(exist_ok=True)
        self.configs = []
        self.rows = []
        self.images = 0
        self.omitted_images = 0
        self.start = time.perf_counter()
        self.native_seconds = 0
        self.native_lock = Lock()
        self.verbose = case != "D"

    def config(self, **values):
        index = len(self.configs)
        self.configs.append(dict(config_id=index, **values))
        if self.verbose and index and index % 100 == 0:
            print(f"{self.case}: starting configuration {index}", flush=True)
        return index

    def row(self, index, status, **values):
        self.rows.append(dict(config_id=index, status=status, **values))

    def can_save_artifact(self):
        return p.FAILURE_ARTIFACT_LIMIT is None or self.images < p.FAILURE_ARTIFACT_LIMIT

    def artifact(self, name, **arrays):
        if self.can_save_artifact():
            np.savez_compressed(self.failures / f"{name}.npz", **arrays)
            self.images += 1
        else:
            self.omitted_images += 1

    def native(self, operation, cameras, **request):
        payload = dict(operation=operation, cameras=cameras, **request)
        with tempfile.NamedTemporaryFile(mode="w", suffix=".json") as file:
            serialized=encode(payload)
            file.write(serialized)
            file.flush()
            start = time.perf_counter()
            run = subprocess.run(
                [binary(), file.name], cwd=ROOT, capture_output=True
            )
            elapsed=time.perf_counter()-start
            with self.native_lock:
                self.native_seconds += elapsed
            if run.returncode:
                key=hashlib.sha256(serialized.encode()).hexdigest()[:16]
                failure = self.failures / f"native_{key}.json"
                failure.write_text(serialized)
                if self.case == "D":
                    diagnostic = failure.with_suffix(".stderr.log")
                    diagnostic.write_bytes(run.stderr)
                    raise RuntimeError(f"native return code {run.returncode}. Replay {failure}. Stderr {diagnostic}.")
                raise RuntimeError(f"native return code {run.returncode}. Replay {failure}. "
                                   + run.stderr.decode(errors="replace")[-3000:])
        return np.frombuffer(run.stdout, dtype=np.float64)

    def render(self, meshes, cameras, fields=False, threads=p.RENDER_THREADS, solver_mode=None, depth=False):
        width, height = cameras[0]["size"]
        channels = 4 if depth else 3 if fields else 1
        shape = (channels,) if cameras[0]["pixel"] is not None else (channels, height, width)
        worker_reserve = threads * 8 * 1024**2
        per_camera = width * height * channels * 8 + 2 * 1024**2
        limit = max(1, min(p.RENDER_BATCH, (p.MAX_BATCH_BYTES-worker_reserve)//per_camera))
        solver = {} if solver_mode is None else {"solver_mode": solver_mode}
        for index in range(0, len(cameras), limit):
            batch = cameras[index:index+limit]
            data = self.native("render", batch, meshes=meshes, fields=fields,
                               threads=min(threads, max(1, len(batch) * 4)), depth=depth, **solver)
            yield from data.reshape(len(batch), *shape)

    def image(self, meshes, camera_input, fields=False):
        return next(self.render(meshes, [camera_input], fields=fields))

    def finish(self):
        csv_rows(self.path / "configurations.csv", self.configs)
        csv_rows(self.path / "results.csv", self.rows)
        counts = {status: sum(row["status"] == status for row in self.rows)
                  for status in ("PASS", "FAIL", "UNRESOLVED", "SKIP_NOT_APPLICABLE")}
        csv_rows(self.path / "summary.csv", [dict(case=self.case, **counts)])
        if self.case=="D":
            summarize_modes(self.path,self.rows)
        metadata = dict(case=self.case, schema=SCHEMA, smoke=self.smoke, seed=p.SEED,
                        python=sys.version, numpy=np.__version__, scipy=scipy.__version__,
                        commit=git("rev-parse", "HEAD"), dirty=git("status", "--porcelain"),
                        build_mode=p.BUILD_MODE, target=p.BUILD_TARGET, precision="f64",
                        simd=True, binary_sha256=digest(binary()), accuracy_px=p.ACCURACY,
                        native_seconds=self.native_seconds, elapsed_seconds=time.perf_counter()-self.start,
                        failure_artifacts=self.images, omitted_failure_artifacts=self.omitted_images)
        build = binary().parent / "verif_build.json"
        if build.is_file():
            record=json.loads(build.read_text())
            if record["artifact_sha256"]==metadata["binary_sha256"]:
                metadata["build"]=record
        (self.path / "run_metadata.json").write_text(encode(metadata) + "\n")
        print(self.case, counts, f"{metadata['elapsed_seconds']:.2f}s", flush=True)
        return bool(counts["FAIL"] or counts["UNRESOLVED"] or not counts["PASS"])


def launch(case_id, run):
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true", default=p.SMOKE_MODE)
    parser.add_argument("--output")
    parser.add_argument("--accuracy-px", type=float, default=p.ACCURACY,
                        help="Acceptance threshold for reprojection and material-point errors")
    if case_id == "D":
        parser.add_argument("--verbose", action="store_true", help="Show comparison progress and tracebacks")
    args = parser.parse_args()
    if not math.isfinite(args.accuracy_px) or args.accuracy_px <= 0:
        parser.error("--accuracy-px must be finite and positive")
    p.ACCURACY = args.accuracy_px
    preflight((case_id,))
    case = Case(case_id, args.smoke, args.output)
    if case_id == "D":
        case.verbose = args.verbose
    try:
        run(case)
    except Exception as error:
        import traceback
        if case.verbose:
            traceback.print_exc()
        else:
            diagnostic = case.path / "exception.log"
            diagnostic.write_text(traceback.format_exc())
            print(f"{case_id}: {type(error).__name__}; traceback in {diagnostic}", file=sys.stderr)
        case.row(None, "UNRESOLVED", reason=str(error))
    raise SystemExit(case.finish())

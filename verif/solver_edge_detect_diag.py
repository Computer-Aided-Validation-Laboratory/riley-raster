# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Replay saved B2 probes through Riley and inspect the parent coordinates used to shade them.

Pass the B2 case directory containing configurations.csv and results.csv.
Use an f64 verification driver built for the checkout being diagnosed.
"""
import argparse
from collections import Counter, defaultdict
import csv
import json
from pathlib import Path
import subprocess
import tempfile

from common import binary, csv_rows
import numpy as np
from reference import evaluate, from_native, polynomial, project


def read_rows(path):
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def replay(driver, mesh, cameras, threads, request_path):
    request = dict(operation="render", meshes=[mesh], cameras=cameras,
                   fields=True, threads=threads)
    request_path.write_text(json.dumps(request))
    result = subprocess.run([driver, request_path], check=True, stdout=subprocess.PIPE)
    return np.frombuffer(result.stdout, dtype=np.float64).reshape(len(cameras), 3)


def diagnose(config, probe, camera, fields, geometry):
    xi, eta, coverage = fields
    expected = int(probe["expected"])
    row = {key: probe[key] for key in ("config_id", "edge", "t", "axis", "sign", "pixel",
                                       "expected", "actual", "status", "crossing_sign_margin_px")}
    row.update({key: config[key] for key in ("element", "family", "lens", "settings",
                                             "tolerance_px")})
    row["replayed_coverage"] = coverage
    row["replay_matches_saved"] = coverage == float(probe["actual"])
    if coverage == 0:
        row["diagnosis"] = "not_covered"
        return row
    if coverage != 1 or not np.isfinite(fields).all():
        raise ValueError(f"Unexpected single-sample shader output {fields}")
    element = config["element"]
    if element == "tri6":
        excess = max(-xi, -eta, xi + eta - 1)
    else:
        excess = max(abs(xi), abs(eta)) - 1
    uv = from_native(element, fields[:2])
    projected = project(evaluate(geometry, uv), camera)
    residual = projected - np.asarray(camera["pixel"]) - 0.5
    row.update(xi_native=xi, eta_native=eta, signed_parent_excess=excess,
               projected_pixel=projected, residual_x_px=residual[0],
               residual_y_px=residual[1], residual_px=np.linalg.norm(residual))
    row["diagnosis"] = ("inside_control" if expected else
                        "accepted_outside_parent_domain" if excess > 0 else
                        "accepted_in_parent_domain_check_residual")
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case_dir", type=Path)
    parser.add_argument("--binary", type=Path, default=binary("B2"))
    parser.add_argument("--output", type=Path, help="Default: CASE_DIR/solver_edge_detect_diag.csv")
    parser.add_argument("--threads", type=int, choices=range(1, 13), default=12,
                        metavar="1-12")
    parser.add_argument("--include-passed", action="store_true", help="Also replay passing controls")
    args = parser.parse_args()
    driver = args.binary.resolve()
    if not driver.is_file():
        parser.error(f"Verification driver missing at {driver}. Run verif/verif_compile.py first.")
    output = args.output or args.case_dir / "solver_edge_detect_diag.csv"
    configs = {row["config_id"]: row for row in read_rows(args.case_dir / "configurations.csv")}
    selected = defaultdict(list)
    statuses = {"FAIL", "PASS"} if args.include_passed else {"FAIL"}
    for probe in read_rows(args.case_dir / "results.csv"):
        if probe["status"] in statuses:
            selected[probe["config_id"]].append(probe)

    results = []
    with tempfile.TemporaryDirectory() as temp:
        request_path = Path(temp) / "request.json"
        for index, probes in selected.items():
            config = configs[index]
            mesh = json.loads(config["mesh"])
            element = config["element"]
            if element not in {"tri6", "quad8", "quad9"}:
                continue
            # The B2 fixture stores nodes in canonical order and transposes
            # the parent axes in native connectivity (reference.scene_mesh).
            nodes = np.asarray(mesh["xyz"]) * (1, -1, -1)
            geometry = polynomial(element, nodes)
            for start in range(0, len(probes), 8):
                batch = probes[start:start + 8]
                cameras = [json.loads(probe["camera"]) for probe in batch]
                if any(camera["ss"] != 1 or camera["pixel"] is None for camera in cameras):
                    raise ValueError("Expected one sample per pixel and a saved pixel target")
                samples = replay(driver, mesh, cameras, args.threads, request_path)
                results.extend(diagnose(config, probe, camera, fields, geometry)
                               for probe, camera, fields in zip(batch, cameras, samples, strict=True))
    csv_rows(output, results)
    print(f"{len(results)} high-order probes. {dict(Counter(row['diagnosis'] for row in results))}")
    mismatches = sum(not row["replay_matches_saved"] for row in results)
    print(f"{mismatches} coverage changes from saved B2 run. Results: {output}")


if __name__ == "__main__":
    main()

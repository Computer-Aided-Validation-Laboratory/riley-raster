"""Recheck the confirmed-admissible A0 midside cohort with an installed driver."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import csv
import json
import math
from pathlib import Path

import numpy as np

from a0_geometry import Trajectory
from common import Case, binary, csv_rows, digest, encode, preflight
from reference import domain, evaluate, from_native, polynomial, project, scene_mesh
from verif_a0 import probes


def within_screen(element, displacements):
    inward, outward = (.10, .15) if element == "tri6" else (.20, .25)
    for edge in displacements:
        tangent, radial, normal = edge["native_direction"]
        chord = edge["offset_over_chord"]
        width = edge["offset_over_perpendicular"]
        eps = 1e-12
        if (abs(tangent) * chord > .20 + eps
            or math.hypot(radial, normal) * chord > .15 + eps
            or abs(radial) * width > (inward if radial < 0 else outward) + eps
            or abs(normal) * width > .10 + eps):
            return False
    return True


def configurations(inputs):
    for path in inputs:
        metadata = json.loads((path.parent / "run_metadata.json").read_text())
        with path.open(newline="") as file:
            for row in csv.DictReader(file):
                if row["geometry"] != "admissible":
                    continue
                displacements = json.loads(row["edge_normalisations"] or "[]")
                if displacements and within_screen(row["element"], displacements):
                    yield path, metadata, row


def check(native, item):
    path, metadata, row = item
    trajectory = Trajectory(**json.loads(row["descriptor"]))
    grid = probes(row["element"], int(row["probe_axes"]), tuple(metadata["probe_layers"]))
    cam = metadata["camera"]
    nodes = trajectory.nodes(float(row["value"]))
    poly = polynomial(row["element"], nodes)
    target = project(evaluate(poly, grid), cam)
    response = native.native("solve", [cam], meshes=[scene_mesh(row["element"], nodes)],
                             targets=target, solve_details=True).reshape(len(grid), 7)
    uv = from_native(row["element"], response[:, :2])
    accepted = response[:, 4] == 1
    with np.errstate(invalid="ignore", over="ignore", divide="ignore"):
        residual = np.linalg.norm(project(evaluate(poly, uv), cam)-target, axis=1)
        parent_error = np.linalg.norm(uv-grid, axis=1)
    selection = metadata["selection"]
    outside = ~domain(row["element"], uv, -1e-10)
    bad = (~accepted | ~np.isfinite(residual) | (residual > 1e-6)
           | outside | (parent_error > selection["parent_tol"]))
    compare = np.where(bad & ~np.isfinite(residual), np.inf, residual)
    worst = int(np.argmax(np.where(bad, compare, -1) if bad.any() else compare))
    return dict(input=str(path), evaluation_id=row["evaluation_id"], element=row["element"],
                value=row["value"], attempted=len(grid), failures=int(bad.sum()),
                pixel_failures=int((residual > 1e-6).sum()), parent_failures=int((parent_error > selection["parent_tol"]).sum()),
                domain_failures=int(outside.sum()), kernel_rejections=int((~accepted).sum()),
                iterations_total=int(response[:, 2].sum()),
                worst_probe=worst, worst_px=residual[worst], worst_parent=parent_error[worst],
                kernel_status=int(response[worst, 3]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sweep", nargs="+", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    if args.workers < 1:
        parser.error("--workers must be positive")
    preflight(("A0",))
    native = Case("A0", False, output_path=args.output)
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        results = list(pool.map(lambda item: check(native, item), configurations(args.sweep)))
    if not results:
        parser.error("no certified evaluations satisfy the displacement screen")
    csv_rows(args.output / "results.csv", results)
    summary = dict(build_sha256=digest(binary()), evaluations=len(results),
                   failing_evaluations=sum(row["failures"] > 0 for row in results))
    for name in ("attempted", "failures", "pixel_failures", "parent_failures",
                 "domain_failures", "kernel_rejections", "iterations_total"):
        summary[name] = sum(row[name] for row in results)
    summary["iterations_mean"] = summary["iterations_total"] / summary["attempted"]
    summary["native_seconds"] = native.native_seconds
    (args.output / "summary.json").write_text(encode(summary)+"\n")
    print(encode(summary), flush=True)
    return bool(summary["failures"])


if __name__ == "__main__":
    raise SystemExit(main())

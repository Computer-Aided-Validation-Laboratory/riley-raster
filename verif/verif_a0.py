"""Measure single-start SIMD Newton stability independently of raster routing."""

import argparse
import csv
from contextlib import ExitStack
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from functools import lru_cache
from hashlib import sha256
import json
from pathlib import Path

import numpy as np

import verif_params as p
from a0_geometry import DEPTH, LENGTH, Trajectory, classify, edge_frames, trajectories
from common import ROOT, SCHEMA, Case, binary, camera, digest, encode, git, preflight
from reference import (NODES, anchor, derivatives, domain, evaluate, from_native,
                       polynomial, project, scene_mesh, swap_order, tensor)

ELEMENTS = ("tri6", "quad8", "quad9")
LAYERS = (1e-2, 1e-4, 1e-6, 1e-8)
EXIT = ("converged_residual", "converged_step", "converged_stagnated",
        "converged_two_cycle", "domain", "iteration_cap", "near_singular",
        "invalid_state", "invalid_step", "no_progress")
OUTCOMES = ("pass", "nonfinite", "iteration_cap", "near_singular", "domain",
            "kernel_failure", "reprojection", "parent")


@lru_cache
def probes(element, axes, layers=LAYERS):
    edges = 3 if element == "tri6" else 4
    grid = tensor(element, axes)
    vertices = NODES[element][:edges]
    edge_grid = np.vstack([start + np.linspace(0, 1, axes)[:, None]*(end-start)
                           for start, end in zip(vertices, np.roll(vertices, -1, axis=0))])
    boundary = np.unique(np.vstack((edge_grid, NODES[element][:2*edges])).round(15), axis=0)
    centre = anchor(element)
    all_points = np.vstack((grid, boundary, centre,
                            *(boundary + layer*(centre-boundary) for layer in layers)))
    # Keep unrounded values, in particular on the triangular hypotenuse.
    _, index = np.unique(all_points.round(15), axis=0, return_index=True)
    return all_points[np.sort(index)]


def verify_controls():
    off_node = np.array(((.125, .375), (.875, .75), (.43, .17)))
    u, v = (2*off_node-1).T
    for element in ELEMENTS:
        for alpha in (-.2501, -.25, -.2499, .2499, .25, .2501):
            selected = Trajectory("A0.3", element, "M1", 1, "alpha", (),
                                  ((0, (1, 0, 0)),))
            nodes = selected.nodes(alpha)
            poly = polynomial(element, nodes)
            edge = np.array(((0., 0.), (1., 0.), (.371, 0.)))
            length = np.linalg.norm(nodes[1]-nodes[0])
            derivative = derivatives(poly, edge)[:, 0, 0] / length
            np.testing.assert_allclose(derivative, 1 + 4*alpha*(1-2*edge[:, 0]), atol=2e-14)
            np.testing.assert_allclose(derivative[:2].min(), 1-4*abs(alpha), atol=2e-14)
    for element in ("quad8", "quad9"):
        for ratio in (1, 2, 8, 32):
            height = LENGTH/ratio
            for opposing in (False, True):
                limit = height/LENGTH/(2 if opposing else 1)
                edge = ((2, (0, -1, 0)),)
                if opposing:
                    edge += ((0, (0, -1, 0)),)
                path = Trajectory("A0.6", element, "control", ratio, "alpha", (), edge,
                                  centre="quad8_equivalent" if element == "quad9" else "fixed")
                at_min = np.array(((.5, .75),))
                for fraction in (.9999, 1, 1.0001):
                    alpha = fraction*limit
                    bulge = alpha*LENGTH
                    poly = polynomial(element, path.nodes(alpha))
                    expected_y = height*v/2 - bulge*(1-u*u)*(v if opposing else (1+v)/2)
                    expected = np.column_stack((LENGTH*u/2, expected_y, np.full(len(u), DEPTH)))
                    np.testing.assert_allclose(evaluate(poly, off_node), expected, atol=2e-16)
                    det = np.linalg.det(derivatives(poly, at_min)[0, :2]) / 4
                    expected_det = LENGTH*(height-bulge*(2 if opposing else 1))/4
                    np.testing.assert_allclose(det, expected_det, atol=2e-17)
    for ratio in (1, 8, 32):
        height = LENGTH/ratio
        path = Trajectory("A0.6", "quad9", "control", ratio, "alpha", (), ((2, (0, -1, 0)),))
        for fraction in (.9999, 1, 1.0001):
            bulge = height*fraction/3
            poly = polynomial("quad9", path.nodes(bulge/LENGTH))
            expected_y = height*v/2 - bulge*(1-u*u)*v*(1+v)/2
            np.testing.assert_allclose(evaluate(poly, off_node)[:, 1], expected_y, atol=2e-16)
            determinant = np.linalg.det(derivatives(poly, np.array(((.5, 1.),)))[0, :2])/4
            np.testing.assert_allclose(determinant, LENGTH*(height-3*bulge)/4, atol=2e-17)
    for sign in (-1, 1):
        path = Trajectory("A0.5", "quad9", "control", 1, "alpha", (), ((8, (sign, 0, 0)),))
        for alpha in (.2499, .25, .2501):
            shift = LENGTH*alpha*sign
            poly = polynomial("quad9", path.nodes(alpha))
            expected = np.column_stack((LENGTH*u/2 + shift*(1-u*u)*(1-v*v),
                                        LENGTH*v/2, np.full(len(u), DEPTH)))
            np.testing.assert_allclose(evaluate(poly, off_node), expected, atol=2e-16)
            det = np.linalg.det(derivatives(poly, np.array(((float(sign > 0), .5),)))[0, :2])/4
            np.testing.assert_allclose(det, LENGTH**2/4-LENGTH*abs(shift), atol=2e-17)


def metrics(values, name):
    good = values[np.isfinite(values)]
    return {name+"_n": len(good), name+"_rmse": np.sqrt(np.mean(good**2)) if good.size else None,
            name+"_max": good.max() if good.size else None}


def measure(native, cam, descriptor, value, grid, args, exact_probe=None):
    nodes = descriptor.nodes(value)
    element = descriptor.element
    poly = polynomial(element, nodes)
    xyz = evaluate(poly, grid)
    with np.errstate(divide="ignore", invalid="ignore"):
        jac = derivatives(poly, grid)
        depth = xyz[:, 2]
        projected = (jac[:, :2] - (xyz[:, :2]/depth[:, None])[..., None]*jac[:, 2:3])/depth[:, None, None]
        determinant = projected[:, 0, 0]*projected[:, 1, 1] - projected[:, 0, 1]*projected[:, 1, 0]
    geometry, evidence = classify(element, nodes, determinant)
    if np.any(depth <= 0):
        geometry, evidence = "invalid_depth", "nonpositive_sample_depth"
    surface_singular = np.linalg.svd(jac, compute_uv=False)
    projected_singular = (np.linalg.svd(projected, compute_uv=False)
                          if np.isfinite(projected).all() else np.full((len(grid), 2), np.nan))
    with np.errstate(divide="ignore", invalid="ignore"):
        surface_condition = (surface_singular[:, 0]/surface_singular[:, 1]).max()
        projection_condition = (projected_singular[:, 0]/projected_singular[:, 1]).max()
    row = dict(geometry=geometry, evidence=evidence, probes=len(grid), attempted=0,
               accepted_by_kernel=0, status="excluded", sampled_depth_min_m=depth.min(),
               sampled_area_min_m2=np.prod(surface_singular, axis=1).min(),
               sampled_surface_condition_max=surface_condition,
               sampled_projected_det_min=determinant.min(), sampled_projected_det_max=determinant.max(),
               sampled_projected_sigma_min=projected_singular[:, 1].min(),
               sampled_projected_condition_max=projection_condition)
    row.update({name: 0 for name in OUTCOMES})
    target = project(xyz, cam) if geometry != "invalid_depth" else None
    if target is None or (geometry == "noninjective" and exact_probe is None):
        return row, nodes, []
    selected = slice(None) if exact_probe is None else slice(exact_probe, exact_probe+1)
    rec = native.native("solve", [cam], meshes=[scene_mesh(element, nodes)],
                        targets=target[selected], solve_details=True).reshape(-1, 7)
    if len(rec) != len(target[selected]):
        raise ValueError("SIMD response length differs from active probe count")
    uv = from_native(element, rec[:, :2])
    status = rec[:, 3].astype(int)
    accepted = rec[:, 4] == 1
    recovered = evaluate(poly, uv)
    with np.errstate(divide="ignore", invalid="ignore", over="ignore"):
        raster = project(recovered, cam)
        pixel_error = np.linalg.norm(raster-target[selected], axis=1)
        parent_error = np.linalg.norm(uv-grid[selected], axis=1)
        world_error = np.linalg.norm(recovered-xyz[selected], axis=1) / LENGTH
        depth_error = abs(recovered[:, 2]-depth[selected])/LENGTH
    finite = np.isfinite(uv).all(axis=1) & np.isfinite(pixel_error)
    in_parent = domain(element, uv, -1e-10)
    parent_failure = (parent_error > args.parent_tol) & (geometry == "admissible")
    primary = np.select(
        (~finite, status == 5, status == 6, (status == 4) | ~in_parent, ~accepted,
         pixel_error > args.pixel_tol, parent_failure),
        ("nonfinite", "iteration_cap", "near_singular", "domain", "kernel_failure",
         "reprojection", "parent"), default="pass")
    bad = np.flatnonzero(primary != "pass")
    row.update(Counter(primary))
    row.update(attempted=len(rec), accepted_by_kernel=int(accepted.sum()),
               status=("fail" if bad.size else "pass") if geometry == "admissible" else "exploratory",
               a1_fail=int((~accepted | ~finite | ~in_parent | (pixel_error > p.ACCURACY)).sum()),
               strict_without_parent_fail=int((~accepted | ~finite | ~in_parent | (pixel_error > args.pixel_tol)).sum()),
               parent_over_1e_7=int((parent_error > 1e-7).sum()) if geometry == "admissible" else None,
               parent_over_1e_9=int((parent_error > 1e-9).sum()) if geometry == "admissible" else None,
               iterations_mean=rec[:, 2].mean(), iterations_max=rec[:, 2].max())
    row.update(metrics(pixel_error, "reprojection_px"))
    row.update(metrics(parent_error if geometry == "admissible" else np.array([]), "parent_error"))
    row.update(metrics(world_error if geometry == "admissible" else np.array([]), "world_error_over_L"))
    row.update(metrics(depth_error if geometry == "admissible" else np.array([]), "depth_error_over_L"))
    for index, name in enumerate(EXIT):
        row["exit_"+name] = int((status == index).sum())
    failures = []
    if bad.size or exact_probe is not None:
        candidates = bad if bad.size else np.arange(len(rec))
        worst = candidates[np.argmax(np.where(np.isfinite(pixel_error[candidates]), pixel_error[candidates], np.inf))]
        offset = exact_probe or 0
        row["worst_probe_id"] = int(offset+worst)
        keep = candidates if args.all_failures else sorted({candidates[0], worst})
        for i in keep:
            failures.append(dict(probe_id=int(offset+i), true_parent=grid[offset+i],
                                 recovered_parent=uv[i], target_raster=target[offset+i],
                                 recovered_raster=raster[i], true_depth=depth[offset+i],
                                 recovered_depth=recovered[i, 2], reprojection_px=pixel_error[i],
                                 parent_error=parent_error[i] if geometry == "admissible" else None,
                                 world_error_over_L=world_error[i] if geometry == "admissible" else None,
                                 depth_error_over_L=depth_error[i] if geometry == "admissible" else None,
                                 iterations=rec[i, 2], raw_exit=EXIT[status[i]], primary=primary[i],
                                 nonfinite=not finite[i], iteration_cap=status[i] == 5,
                                 near_singular=status[i] == 6, domain_failed=status[i] == 4 or not in_parent[i],
                                 reprojection_failed=pixel_error[i] > args.pixel_tol,
                                 parent_failed=parent_failure[i]))
            if exact_probe is not None:
                failures[-1]["kernel_accepted"] = accepted[i]
                failures[-1]["kernel_last_residual_px_m"] = rec[i, 5:7]
    return row, nodes, failures


def transition_search(values, evaluate_at, tolerance, steps):
    coarse = [(value, evaluate_at(value, "coarse")) for value in values]
    transitions = []
    evaluated = dict(coarse)
    for field, kind in (("geometry", "geometry"), ("status", "solver")):
        ordered = sorted(evaluated.items(), reverse=values[-1] < values[0])
        for (left, a), (right, b) in zip(ordered, ordered[1:]):
            if a[field] == b[field]:
                continue
            if kind == "solver" and {a[field], b[field]} != {"pass", "fail"}:
                continue
            if kind == "geometry" and "admissible" not in (a[field], b[field]):
                continue
            stop = "refinement_cap"
            for _ in range(steps):
                if abs(right-left) <= tolerance:
                    stop = "width"
                    break
                mid = (left+right)/2
                if mid in (left, right):
                    stop = "identical_endpoint"
                    break
                sample = evaluate_at(mid, kind + "_refinement")
                evaluated[mid] = sample
                if sample[field] == a[field]:
                    left, a = mid, sample
                elif sample[field] == b[field]:
                    right, b = mid, sample
                else:
                    stop = "unresolved_interval" if sample[field] in ("unresolved", "exploratory") else "third_state"
                    break
            transitions.append(dict(kind=kind, left=left, right=right, left_state=a[field],
                                    right_state=b[field], left_id=a["evaluation_id"], right_id=b["evaluation_id"],
                                    width=abs(right-left), stop=stop))
    return coarse, transitions


def run_trajectory(native, cam, element, index, path, args):
    grid = probes(element, args.axes, args.boundary_layer)
    cache = {}
    sweep, nodes_table, failure_table = [], [], []
    trajectory_id = f"{element}-{index:05d}"
    descriptor = encode(asdict(path))
    corners_num = 3 if element == "tri6" else 4
    _, lengths, heights = edge_frames(path.nodes(path.values[0])[:corners_num])
    baseline_raster = project(path.nodes(path.values[0]), cam)
    native_order = swap_order(element)
    baseline_fields = dict(baseline_extent_x_px=np.ptp(baseline_raster[:, 0]),
                           baseline_extent_y_px=np.ptp(baseline_raster[:, 1]))
    key = dict(run_id=args.run_id, trajectory_id=trajectory_id, element=element, case=path.case, pattern=path.pattern,
               parameter_units="degrees" if path.parameter == "degrees" else "dimensionless",
               aspect_ratio=path.ratio, parameter=path.parameter, centre_mode=path.centre,
               direction_id=path.direction_id, descriptor=descriptor, probe_axes=args.axes, **baseline_fields)

    def evaluate_at(value, stage):
        if value in cache:
            return cache[value]
        row, nodes, failures = measure(native, cam, path, value, grid, args)
        identity = dict(**key, evaluation_id=f"{trajectory_id}-{len(cache):03d}")
        chords = np.linalg.norm(np.roll(nodes[:corners_num], -1, axis=0)-nodes[:corners_num], axis=1)
        scale = [dict(reference_edge=edge,
                      native_edge=int(native_order[corners_num+edge]-corners_num),
                      native_direction=(-direction[0], direction[1], -direction[2]),
                      chord_m=lengths[edge], perpendicular_m=heights[edge],
                      offset_m=value*lengths[edge], offset_over_chord=value,
                      offset_over_perpendicular=value*lengths[edge]/heights[edge])
                 for edge, direction in path.offsets if edge < corners_num]
        row.update(identity, stage=stage, value=value, chord_ratio=chords.max()/chords.min(),
                   edge_normalisations=scale)
        sweep.append(row)
        cache[value] = row
        world = scene_mesh(element, nodes)
        nodes_table.extend(dict(run_id=args.run_id, evaluation_id=row["evaluation_id"], node_id=i, world_x_m=x,
                                world_y_m=y, world_z_m=z)
                           for i, (x, y, z) in enumerate(world["xyz"][world["connect"]]))
        failure_table.extend(dict(run_id=args.run_id, evaluation_id=row["evaluation_id"], **failure) for failure in failures)
        return row

    tolerance = {"degrees": args.angle_tol, "stretch": args.ratio_tol}.get(path.parameter, args.width)
    coarse, transitions = transition_search(path.values, evaluate_at, tolerance, args.refinements)
    descending = path.values[-1] < path.values[0]
    ordered = sorted(cache.items(), reverse=descending)
    first = next(((i, value, row) for i, (value, row) in enumerate(ordered) if row["status"] == "fail"), None)
    passes = [value for value, row in ordered if row["status"] == "pass"]
    geometry_change = next((change for change in transitions if change["kind"] == "geometry"
                            and change["left_state"] == "admissible"), {})
    first_fail = first[1] if first else None
    preceding = ordered[first[0]-1] if first and first[0] else None
    bracket_left = preceding[0] if preceding and preceding[1]["status"] == "pass" else None
    if first:
        censor = "baseline_fail" if first[0] == 0 else ("bracketed" if bracket_left is not None else "unresolved_before_failure")
    elif coarse[-1][1]["geometry"] == "admissible" and not (path.limit is not None and path.limit <= path.values[-1]):
        censor = "sweep_cap"
    else:
        censor = "geometry_limit" if path.limit else "geometry_unresolved_or_invalid"
    limit = dict(**key, baseline=path.values[0], analytical_projection_limit=path.limit,
                 analytical_surface_limit=path.limit,
                 first_geometry_left=geometry_change.get("left"), first_geometry_right=geometry_change.get("right"),
                 first_geometry_right_state=geometry_change.get("right_state"),
                 last_pass=passes[-1] if passes else None, last_pass_before_fail=bracket_left,
                 first_fail=first_fail, bracket_width=abs(first_fail-bracket_left) if bracket_left is not None else None,
                 first_failure_reason=next((name for name in OUTCOMES[1:] if first[2][name]), None) if first else None,
                 later_recovery=bool(first and any(row["status"] == "pass" for _, row in ordered[first[0]+1:])),
                 solver_transitions=sum(change["kind"] == "solver" for change in transitions),
                 censor=censor, coverage_lower=bracket_left/path.limit if bracket_left is not None and path.limit else None,
                 coverage_upper=first_fail/path.limit if first_fail is not None and path.limit else None)
    return sweep, [limit], nodes_table, failure_table, [dict(**key, **change) for change in transitions]


HEADERS = {
    "sweep": ("run_id trajectory_id element case pattern aspect_ratio parameter parameter_units centre_mode direction_id descriptor probe_axes baseline_extent_x_px baseline_extent_y_px "
              "evaluation_id stage value chord_ratio edge_normalisations geometry evidence probes attempted accepted_by_kernel status "
              "sampled_depth_min_m sampled_area_min_m2 sampled_surface_condition_max sampled_projected_det_min sampled_projected_det_max "
              "sampled_projected_sigma_min sampled_projected_condition_max a1_fail strict_without_parent_fail parent_over_1e_7 parent_over_1e_9 "
              "iterations_mean iterations_max worst_probe_id").split() + list(OUTCOMES) +
             [name+"_"+suffix for name in ("reprojection_px", "parent_error", "world_error_over_L", "depth_error_over_L")
              for suffix in ("n", "rmse", "max")] + ["exit_"+name for name in EXIT],
    "limits": ("run_id trajectory_id element case pattern aspect_ratio parameter parameter_units centre_mode direction_id descriptor probe_axes baseline_extent_x_px baseline_extent_y_px "
               "baseline analytical_projection_limit analytical_surface_limit first_geometry_left first_geometry_right first_geometry_right_state "
               "last_pass last_pass_before_fail first_fail bracket_width first_failure_reason later_recovery solver_transitions censor coverage_lower coverage_upper").split(),
    "nodes": "run_id evaluation_id node_id world_x_m world_y_m world_z_m".split(),
    "failures": ("run_id evaluation_id probe_id true_parent recovered_parent target_raster recovered_raster true_depth recovered_depth "
                 "reprojection_px parent_error world_error_over_L depth_error_over_L iterations raw_exit primary nonfinite "
                 "iteration_cap near_singular domain_failed reprojection_failed parent_failed").split(),
    "transitions": ("run_id trajectory_id element case pattern aspect_ratio parameter parameter_units centre_mode direction_id descriptor probe_axes baseline_extent_x_px baseline_extent_y_px "
                    "kind left right left_state right_state left_id right_id width stop").split(),
}


def cell(value):
    if isinstance(value, (tuple, list, np.ndarray)):
        return encode(value)
    if isinstance(value, (float, np.floating)) and not np.isfinite(value):
        return ""
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=("smoke", "focused", "full"), default="smoke")
    parser.add_argument("--case", choices=tuple(f"A0.{n}" for n in range(1, 7)))
    parser.add_argument("--element", choices=ELEMENTS)
    parser.add_argument("--pattern")
    parser.add_argument("--ratio", type=float)
    parser.add_argument("--direction", type=int)
    parser.add_argument("--edge", type=int)
    parser.add_argument("--axes", type=int)
    parser.add_argument("--sphere", type=int)
    parser.add_argument("--boundary-layer", type=float, action="append",
                        help="Fraction of the distance from an edge probe towards the centroid, repeatable")
    parser.add_argument("--workers", type=int, default=min(4, p.RENDER_THREADS))
    parser.add_argument("--output")
    parser.add_argument("--build-mode", default=p.BUILD_MODE, help="Optimisation mode of the installed driver")
    parser.add_argument("--pixel-tol", type=float, default=1e-6)
    parser.add_argument("--parent-tol", type=float, default=1e-8)
    parser.add_argument("--width", type=float, default=1e-6)
    parser.add_argument("--angle-tol", type=float, default=1e-4)
    parser.add_argument("--ratio-tol", type=float, default=1e-5)
    parser.add_argument("--refinements", type=int, default=40)
    parser.add_argument("--seed", type=int, default=p.SEED)
    parser.add_argument("--all-failures", action="store_true")
    parser.add_argument("--estimate", action="store_true")
    parser.add_argument("--replay", nargs=3, metavar=("SWEEP_CSV", "EVALUATION_ID", "PROBE_ID"))
    args = parser.parse_args()
    args.axes = args.axes if args.axes is not None else {"smoke": 11, "focused": 31, "full": 101}[args.profile]
    args.sphere = args.sphere if args.sphere is not None else {"smoke": 0, "focused": 16, "full": 64}[args.profile]
    args.boundary_layer = tuple(args.boundary_layer) if args.boundary_layer is not None else LAYERS
    if any(not 0 < layer < 1 for layer in args.boundary_layer):
        parser.error("boundary-layer fractions must be between zero and one")
    if args.axes < 2 or args.sphere < 0 or args.workers < 1 or args.refinements < 0:
        parser.error("invalid grid, sphere, worker or refinement count")
    if any(not np.isfinite(x) or x <= 0 for x in (args.pixel_tol, args.parent_tol, args.width, args.angle_tol, args.ratio_tol)):
        parser.error("tolerances must be finite and positive")
    if args.profile == "focused" and not any((args.case, args.element, args.pattern, args.ratio, args.replay)):
        parser.error("focused profile requires a case, element, pattern or ratio selection")
    verify_controls()
    cam = camera()
    if args.replay:
        preflight(("A0",))
        filename, identity, probe = args.replay
        native = Case("A0", False, output_path=args.output or Path(filename).parent)
        with (Path(filename).parent / "run_metadata.json").open() as file:
            metadata = json.load(file)
        if digest(binary()) != metadata["binary_sha256"]:
            parser.error("installed verification driver differs from the driver used for this run")
        cam = metadata["camera"]
        args.pixel_tol = metadata["selection"]["pixel_tol"]
        args.parent_tol = metadata["selection"]["parent_tol"]
        with open(filename, newline="") as file:
            row = next(row for row in csv.DictReader(file) if row["evaluation_id"] == identity)
        path = Trajectory(**json.loads(row["descriptor"]))
        grid = probes(path.element, int(row["probe_axes"]), tuple(metadata["probe_layers"]))
        if not 0 <= int(probe) < len(grid):
            parser.error("probe ID is outside the recorded probe set")
        _, _, details = measure(native, cam, path, float(row["value"]), grid, args, int(probe))
        print(encode(details))
        return
    elements = (args.element,) if args.element else ELEMENTS
    work = {element: [(index, path) for index, path in
                      enumerate(trajectories(element, args.profile, args.sphere, args.seed))
                      if (args.case is None or path.case == args.case)
                      and (args.pattern is None or path.pattern == args.pattern)
                      and (args.ratio is None or path.ratio == args.ratio)
                      and (args.direction is None or path.direction_id == args.direction)
                      and (args.edge is None or any(edge == args.edge for edge, _ in path.offsets))]
            for element in elements}
    for element, paths in work.items():
        coarse = sum(len(path.values) for _, path in paths)
        print(f"{element}: {len(paths)} trajectories, {coarse} coarse configurations, up to "
              f"{coarse*len(probes(element, args.axes, args.boundary_layer)):,} coarse probes", flush=True)
    if args.estimate:
        return
    if not any(work.values()):
        parser.error("selection contains no trajectories")
    preflight(("A0",))
    root = Path(args.output) if args.output else ROOT / p.OUTPUT_DIR / ("smoke" if args.profile == "smoke" else "") / "verif_a0"
    root.mkdir(parents=True, exist_ok=True)
    # The solver bridge is shared with A1. A0 streams its own per-element tables.
    native = Case("A0", args.profile == "smoke", output_path=root)
    binary_sha256 = digest(binary())
    inputs = {key: val for key, val in vars(args).items() if key not in ("workers", "output")}
    args.run_id = sha256(encode((binary_sha256, cam, inputs)).encode()).hexdigest()[:16]
    totals = Counter()
    for element, paths in work.items():
        if not paths:
            continue
        with ExitStack() as stack, ThreadPoolExecutor(max_workers=args.workers) as pool:
            writers = []
            for name, fields in HEADERS.items():
                file = stack.enter_context((root / f"verif_a0_{name}_{element}.csv").open("w", newline=""))
                writer = csv.DictWriter(file, fields)
                writer.writeheader()
                writers.append(writer)
            for start in range(0, len(paths), 2*args.workers):
                groups = pool.map(lambda item: run_trajectory(native, cam, element, *item, args),
                                  paths[start:start+2*args.workers])
                for tables in groups:
                    totals.update(row["geometry"] for row in tables[0])
                    totals["confirmed_fail"] += sum(row["status"] == "fail" for row in tables[0])
                    for writer, rows in zip(writers, tables, strict=True):
                        writer.writerows({key: cell(value) for key, value in row.items()} for row in rows)
                if start % 100 == 0:
                    print(f"{element}: completed {min(start+2*args.workers, len(paths))}/{len(paths)} trajectories", flush=True)
    metadata = dict(case="A0", schema=SCHEMA, run_id=args.run_id, selection=vars(args), camera=cam,
                    revision=git("rev-parse", "HEAD"), dirty=git("status", "--porcelain"),
                    binary_sha256=binary_sha256, solver="fast SIMD centroid, cap 10, native one-based evaluation count",
                    build=dict(precision="f64", simd=True, newton_solver="fast", optimize=args.build_mode),
                    solver_tolerances=dict(normalised_residual_component_px=3e-11,
                                           absolute_projective_determinant=1e-12, native_domain_slack=1e-9,
                                           external_canonical_domain_slack=1e-10,
                                           a1_reprojection_px=p.ACCURACY),
                    reference_length_m=LENGTH,
                    depth_m=DEPTH, w="positive camera depth in metres", probe_layers=args.boundary_layer,
                    parent="canonical unit square or unit right triangle", outcomes=OUTCOMES,
                    geometry_counts=dict(totals))
    (root / "run_metadata.json").write_text(encode(metadata)+"\n")
    print(dict(totals), flush=True)


if __name__ == "__main__":
    main()

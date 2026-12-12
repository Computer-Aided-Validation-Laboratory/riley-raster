# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""All-element depth oracle for the production sphere meshes with the standard verification camera."""
import numpy as np

from common import ROOT, camera, mesh
from multiroot_oracle import horner_matrix, rays_oracle
from reference import NODES, evaluate, polynomial, swap_order, world
import verif_params as p

SOLVER_MODES = ("singleroot", "multiroot_fast", "multiroot_robust")
SPHERE_CASES = {
    f"{scene}_{element}": (scene, element)
    for scene in ("sphere200", "sphere2000")
    for element in ("tri6", "quad8", "quad9")
}
SPHERE_CENTRE = np.array([0, 0, 5])
SPHERE_RADIUS = 1.0
SENSOR_FILL_RADIUS = 0.49
LIMB_HALF_WIDTH_PX = 2
CONTROL_STRIDE_PX = 16
POWER_TO_BERNSTEIN = np.array([[1, 0, 0], [1, .5, 0], [1, 1, 1]])


# Evaluate each quadratic triangular child at its corners and edge midpoints.
TRI_CHILD_CORNERS = NODES["tri6"][np.array([[0, 3, 5], [3, 1, 4], [5, 4, 2], [3, 4, 5]])]
TRI_CHILD_POINTS = (
    TRI_CHILD_CORNERS[:, :1]
    + NODES["tri6"][None, :, :1] * (TRI_CHILD_CORNERS[:, 1:2] - TRI_CHILD_CORNERS[:, :1])
    + NODES["tri6"][None, :, 1:] * (TRI_CHILD_CORNERS[:, 2:3] - TRI_CHILD_CORNERS[:, :1])
)


def projected_bounds(element, nodes):
    poly = polynomial(element, nodes)
    if element == "tri6":
        controls = evaluate(poly, TRI_CHILD_POINTS)
        corners = controls[:, :3]
        controls[:, 3:] = 2 * controls[:, 3:] - (corners + np.roll(corners, -1, axis=1)) / 2
    else:
        power = horner_matrix(poly)
        controls = np.einsum("ij,jkc,lk->ilc", POWER_TO_BERNSTEIN, power, POWER_TO_BERNSTEIN)
        # Two half splits tighten the positive-depth control bound near the limb.
        for axis in (0, 1):
            controls = np.stack([split_controls(patch, axis) for patch in controls.reshape(-1, 3, 3, 3)])
    controls = controls.reshape(-1, 3)
    if np.any(controls[:, 2] <= 0):
        raise ValueError("Sphere control depths must be positive")
    projected = controls[:, :2] / controls[:, 2:]
    return projected.min(axis=0), projected.max(axis=0)


def split_controls(controls, axis):
    a, b, c = np.moveaxis(controls, axis, 0)
    ab, bc = (a + b) / 2, (b + c) / 2
    mid = (ab + bc) / 2
    return np.stack((np.stack((a, ab, mid), axis=axis), np.stack((mid, bc, c), axis=axis)))


def sample_pixels(size, principal, view_radius):
    width, height = size
    y, x = np.ogrid[:height, :width]
    radius = np.hypot(x + .5 - principal[0], y + .5 - principal[1])
    # Sample pixel centres densely at the projected limb and sparsely across the sensor.
    limb = np.abs(radius - view_radius) <= LIMB_HALF_WIDTH_PX
    centre = CONTROL_STRIDE_PX // 2
    control = (x % CONTROL_STRIDE_PX == centre) & (y % CONTROL_STRIDE_PX == centre)
    rows, cols = np.nonzero(limb | control)
    return rows, cols, np.where(limb[rows, cols], "limb", "sensor_grid")


def sphere_oracle(element, nodes, rays, focal, sensor_bounds):
    hits = [[] for _ in rays]
    issues = [[] for _ in rays]
    for element_id, coords in enumerate(nodes):
        lo, hi = projected_bounds(element, coords)
        if np.any(lo <= sensor_bounds[0]) or np.any(hi >= sensor_bounds[1]):
            raise ValueError("A projected sphere control bound reaches the sensor edge")
        # Scan both hemispheres, with no facing predicate in candidate admission.
        candidates = np.flatnonzero(((rays >= lo - 1e-12) & (rays <= hi + 1e-12)).all(axis=1))
        if not len(candidates):
            continue
        answers = rays_oracle(element, coords, rays[candidates], ["sphere"] * len(candidates),
                              {"family": "sphere", "focal_px": focal}, grids=(11, 21, 41, 81))
        for index, answer in zip(candidates, answers, strict=True):
            roots = answer["roots"]
            if roots is None:
                issues[index].append({"element": element_id, "reason": answer["issues"]})
                continue
            hits[index].extend(dict(root, element=element_id, element_root_count=len(roots),
                                    issues=answer["issues"]) for root in roots)
    return hits, issues


def verify_sphere(case, case_id):
    scene, element = SPHERE_CASES[case_id]
    path = ROOT / "data" / "bench" / f"{element}_{scene}"
    xyz = np.loadtxt(path / "coords.csv", delimiter=",")
    connect = np.loadtxt(path / "connect.csv", delimiter=",", dtype=int)
    cam = camera()
    width, height = cam["size"]
    principal = cam["principal"]
    focal_px = cam["focal"] / cam["pitch"]
    view_radius = SENSOR_FILL_RADIUS * min(cam["size"])
    # A unit sphere at distance d projects to radius f_px / sqrt(d^2 - 1).
    distance = SPHERE_RADIUS * np.hypot(1, focal_px / view_radius)
    position = SPHERE_CENTRE + (0, 0, distance)
    cam.update(position=position, roi=SPHERE_CENTRE)
    nodes = world(xyz - position)[connect[:, swap_order(element)]]
    mesh_input = mesh(element, xyz, connect)
    config_id = case.config(
        case_id=case_id, element=element, sphere=scene, family="sphere", population="production_mesh",
        element_count=len(connect), mesh_directory=str(path.relative_to(ROOT)),
        camera=cam, centre_distance_m=distance, limb_radius_px=view_radius,
        limb_half_width_px=LIMB_HALF_WIDTH_PX, control_stride_px=CONTROL_STRIDE_PX,
    )
    rows, cols, strategies = sample_pixels(cam["size"], principal, view_radius)
    rays = (np.column_stack((cols, rows)) + .5 - principal) / focal_px
    sensor_bounds = (-principal / focal_px, (np.asarray(cam["size"]) - principal) / focal_px)
    roots, issues = sphere_oracle(element, nodes, rays, focal_px, sensor_bounds)
    results = {}
    for mode in SOLVER_MODES:
        data = case.native("render", [cam], meshes=[mesh_input], threads=p.RENDER_THREADS,
                           solver_mode=mode, surface_depth=True).reshape(2, height, width)
        results[mode] = data[:, rows, cols]

    for i, (ray_roots, uncertainty) in enumerate(zip(roots, issues, strict=True)):
        ray_roots.sort(key=lambda root: root["depth"])
        nearest = ray_roots[0] if ray_roots else None
        measurement = dict(case_id=case_id, ray_id=f"{case_id}:{i:05d}", element=element,
                           family="sphere", population="production_mesh",
                           strategy=strategies[i], pixel=[int(cols[i]), int(rows[i])],
                           root_count=len(ray_roots), nearest_depth_m=nearest["depth"] if nearest else None,
                           nearest_element=nearest["element"] if nearest else None,
                           nearest_element_root_count=nearest["element_root_count"] if nearest else 0,
                           nearest_front_facing=nearest["front_facing"] if nearest else None)
        if uncertainty or (nearest and nearest["issues"]):
            case.row(config_id, "UNRESOLVED", reason=uncertainty or nearest["issues"], **measurement)
            continue
        for mode, values in results.items():
            coverage, depth = values[:, i]
            covered = coverage > .5
            error = abs(depth - nearest["depth"]) if nearest and covered else None
            if covered != (nearest is not None):
                reason = "missed hit" if nearest else "false hit"
            elif error is not None and error > p.F_DEPTH_TOL:
                farther = any(abs(depth - root["depth"]) <= p.F_DEPTH_TOL for root in ray_roots[1:])
                reason = "farther root" if farther else "depth accuracy"
            else:
                reason = None
            case.row(config_id, "FAIL" if reason else "PASS", mode=mode, reason=reason,
                     covered=covered, expected_covered=nearest is not None, actual_depth_m=depth,
                     depth_error_m=error, **measurement)

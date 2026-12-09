"""All-element depth oracle for the production sphere benchmark views."""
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
# Match bench_multiroot's 512 px camera and its 4 by 4 subpixel lattice.
SIZE = 512
SUBSAMPLES = 4
VIEW_RADIUS = 0.49 * SIZE
POSITION = np.array([0, 0, 5 + np.sqrt(1 + 1 / 0.49**2)])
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


def sample_pixels():
    width = SIZE * SUBSAMPLES
    y, x = np.ogrid[:width, :width]
    radius = np.hypot(x + .5 - width / 2, y + .5 - width / 2) / SUBSAMPLES
    # Coarse sensor-wide control grid plus dense samples on both sides of the limb.
    limb = (np.abs(radius - VIEW_RADIUS) <= 1) & (x % 2 == 0) & (y % 2 == 0)
    control = (x % 32 == 16) & (y % 32 == 16)
    rows, cols = np.nonzero(limb | control)
    return rows, cols, np.where(limb[rows, cols], "limb", "sensor_grid")


def sphere_oracle(element, nodes, rays, focal):
    hits = [[] for _ in rays]
    issues = [[] for _ in rays]
    for element_id, coords in enumerate(nodes):
        lo, hi = projected_bounds(element, coords)
        if np.any(lo <= -.5) or np.any(hi >= .5):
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
    nodes = world(xyz - POSITION)[connect[:, swap_order(element)]]
    width = SIZE * SUBSAMPLES
    cam = camera(size=(width, width))
    cam.update(position=POSITION, roi=[0, 0, 5], pitch=1, focal=width)
    mesh_input = mesh(element, xyz, connect)
    config_id = case.config(case_id=case_id, element=element, sphere=scene, family="sphere", population="production_mesh",
                            element_count=len(connect), mesh_directory=str(path.relative_to(ROOT)),
                            camera=cam, benchmark_size=SIZE, benchmark_subsamples=SUBSAMPLES)
    rows, cols, strategies = sample_pixels()
    rays = (np.column_stack((cols, rows)) + .5 - width / 2) / width
    roots, issues = sphere_oracle(element, nodes, rays, width)
    results = {}
    for mode in SOLVER_MODES:
        data = case.native("render", [cam], meshes=[mesh_input], threads=p.RENDER_THREADS,
                           solver_mode=mode, surface_depth=True).reshape(2, width, width)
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
            elif error is not None and error > p.D_DEPTH_TOL:
                farther = any(abs(depth - root["depth"]) <= p.D_DEPTH_TOL for root in ray_roots[1:])
                reason = "farther root" if farther else "depth accuracy"
            else:
                reason = None
            case.row(config_id, "FAIL" if reason else "PASS", mode=mode, reason=reason,
                     covered=covered, expected_covered=nearest is not None, actual_depth_m=depth,
                     depth_error_m=error, **measurement)

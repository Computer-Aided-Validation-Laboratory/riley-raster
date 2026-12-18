# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Manufactured Case F folds and independent projected topology measurements."""
from itertools import product

import numpy as np
from scipy.optimize import brentq
from scipy.spatial.transform import Rotation
from shapely.geometry import Polygon

import verif_params as p
from multiroot_geometry import (
    FOCAL_PX, deterministic, exceeds_midside_limits, facing, geometry_midside_offsets,
    manufactured, validate,
)
from reference import NODES, anchor, derivatives, evaluate, polynomial, tensor

ANGLES = ((0, 0, 0), (22.5, 0, 0), (45, 0, 0), (0, 30, 0),
          (0, 0, 30), (0, -30, 0), (22.5, 30, 30))
OVERLAPS = (.01, .05, .15, .30, .50)
SHARPNESS = (("gentle", .1), ("moderate", .5), ("sharp", .9))
DIRECTIONS = ("front_to_front", "back_to_back")
QUOTAS = dict(A=76, B=76, C=76, D=5, E=5, F=5)
DISTANCE = .30
CORNER_DISTANCE = .5
EDGE_ALIGNMENT_DEG = 1
CURVATURE_SEARCH = (.015, 1.5)


def corners(element):
    return NODES[element][:3 if element == "tri6" else 4]


def crossings(vertices, axis, level):
    coords = vertices @ axis - level
    cuts = []
    for i, (a, b) in enumerate(zip(coords, np.roll(coords, -1))):
        if a * b < 0:
            pos = a / (a - b)
            cuts.append((i, float(pos), vertices[i] + pos * (vertices[(i + 1) % len(vertices)] - vertices[i])))
    return cuts


def strip_family(vertices, axis, cuts):
    if len(cuts) != 2:
        return None
    edges = np.roll(vertices, -1, axis=0) - vertices
    nearest_parallel = np.min(np.abs(edges @ axis) / np.linalg.norm(edges, axis=1))
    if nearest_parallel <= np.sin(np.deg2rad(EDGE_ALIGNMENT_DEG)):
        return "A"
    for (i, pos, _), (j, other, _) in (cuts, cuts[::-1]):
        if (i + 1) % len(vertices) == j and 1 - pos <= CORNER_DISTANCE and other <= CORNER_DISTANCE:
            return "B"
    return "C"


def clip(vertices, axis, level, sign):
    out = []
    for a, b in zip(vertices, np.roll(vertices, -1, axis=0)):
        aa, bb = sign * (a @ axis - level), sign * (b @ axis - level)
        if aa >= 0:
            out.append(a)
        if aa * bb < 0:
            out.append(a + aa / (aa - bb) * (b - a))
    return np.asarray(out)


def outline(vertices, n):
    tt = np.arange(n)[:, None] / n
    return np.concatenate([a + tt * (b - a) for a, b in zip(vertices, np.roll(vertices, -1, axis=0))])


def projected_polygons(mapping, regions, samples):
    polys = []
    for region in regions:
        points = mapping(outline(region, samples))
        poly = Polygon(points[:, :2] / points[:, 2:])
        if not poly.is_valid or poly.area <= 0:
            return None
        polys.append(poly)
    return polys


def overlap_measure(mapping, regions, focal_px, refine):
    previous = None
    for samples in ((64, 128, 256, 512) if refine else (24,)):
        polys = projected_polygons(mapping, regions, samples)
        if polys is None:
            return None
        union = polys[0].union(polys[1])
        overlap = polys[0].intersection(polys[1])
        fraction = overlap.area / union.area
        err = abs(previous - fraction) if previous is not None else None
        if not refine or (err is not None and err <= .0001):
            return dict(achieved=fraction, numerator_px2=overlap.area * focal_px**2,
                        denominator_px2=union.area * focal_px**2, samples_per_boundary_segment=samples,
                        uncertainty=err, method="Intersection of projected injective branch polygons"),
        previous = fraction
    return None


def strip(element, axis, level, bend, angles, span, perspective, refine=False):
    vertices = corners(element)
    across = np.array((-axis[1], axis[0]))
    centre = anchor(element)
    plane = Rotation.from_euler("xyz", (angles[1], angles[2], angles[0]), degrees=True).as_matrix()
    # The strip is linear in independent transverse/depth coordinates and
    # quadratic in its bend coordinate. The two branches share one critical line.
    def local(uv):
        q = uv @ axis - level
        return np.stack((bend * q * q, (uv - centre) @ across, q), axis=-1) @ plane.T

    boundary = local(outline(vertices, 32))
    focal_px = FOCAL_PX
    scale = DISTANCE * 256 / FOCAL_PX / max(np.ptp(boundary[:, :2], axis=0))
    distance = DISTANCE

    def width(scale, distance):
        z = distance + scale * boundary[:, 2:]
        if np.min(z) <= 0:
            return np.inf
        return np.max(np.ptp(scale * boundary[:, :2] / z, axis=0)) * focal_px

    nominal = brentq(lambda s: width(s, DISTANCE) - 256, 0, 2 * scale)
    if perspective == "focal":
        focal_px *= span / 256
    elif perspective == "distance":
        distance = brentq(lambda z: width(nominal, z) - span,
                          max(1e-8, -nominal * np.min(boundary[:, 2]) + 1e-9), 20)
    scale = nominal

    offset = np.array((0, 0, distance))

    def mapping(uv):
        return scale * local(uv) + offset

    # g(t) = S·(S_t×S_s) is quadratic in t and independent of s.
    eye = plane.T @ (-offset / scale)
    relative = np.roots((bend, -2 * bend * eye[2], eye[0]))
    lo, hi = np.min(vertices @ axis), np.max(vertices @ axis)
    critical = sorted(float(q.real + level) for q in relative
                      if abs(q.imag) < 1e-12 and lo < q.real + level < hi)
    if len(critical) != 1:
        return None
    cuts = crossings(vertices, axis, critical[0])
    family = strip_family(vertices, axis, cuts)
    if family is None:
        return None
    regions = [clip(vertices, axis, critical[0], s) for s in (-1, 1)]
    measure = overlap_measure(mapping, regions, focal_px, refine)
    if measure is None:
        return None
    return dict(nodes=mapping(NODES[element]), focal_px=focal_px, distance=distance, scale=scale,
                family=family, cuts=cuts, critical=critical[0], plane=plane, overlap=measure[0],
                curvature=2 * abs(bend) / scale, mapping=mapping, level=level)


def fitted_strip(element, family, target, bend, angles, span, perspective, refine=False):
    orientation = dict(A=0, B=20 if element == "tri6" else 45, C=4)[family]
    axis = np.array((np.sin(np.deg2rad(orientation)), np.cos(np.deg2rad(orientation))))
    vertices = corners(element)
    lo, hi = np.min(vertices @ axis), np.max(vertices @ axis)

    def assess(level, final=False):
        try:
            c = strip(element, axis, level, bend, angles, span, perspective, final)
        except ValueError:
            return None
        if c is not None and c["family"] == family:
            c["axis"] = axis
            return c
        return None

    tolerance = max(.0025, .1 * target)
    # Search both sides, preferring the first matching bracket in deterministic order.
    levels = np.linspace(lo - .55, hi + .55, 49)
    previous = None
    for level in levels:
        c = assess(level)
        if c is None:
            previous = None
            continue
        error = c["overlap"]["achieved"] - target
        fitted = level if abs(error) <= tolerance / 3 else None
        if fitted is None and previous is not None and previous[1] * error < 0:
            try:
                fitted = brentq(lambda h: assess(h)["overlap"]["achieved"] - target,
                                previous[0], level, xtol=1e-6)
            except (TypeError, ValueError):
                pass
        if fitted is not None:
            best = assess(fitted, refine)
            if best is not None and abs(best["overlap"]["achieved"] - target) <= tolerance:
                offsets = geometry_midside_offsets(element, best["nodes"], {})
                if not exceeds_midside_limits(element, offsets):
                    best["offsets"] = offsets
                    return best
        previous = level, error
    return None


def sweep_slots():
    combos = list(product(OVERLAPS, DIRECTIONS, SHARPNESS))
    for i, (overlap, direction, sharpness) in enumerate(combos):
        yield "primary", overlap, direction, sharpness, 0, 256, "nominal"
        # Each overlap contributes exactly one combination to each orientation.
        yield "rotation", overlap, direction, sharpness, 1 + (i % 6 + i // 6) % 6, 256, "nominal"
    for span, index, (overlap, direction, perspective) in (
        (span, index, values) for span in (32, 900)
        for index, values in enumerate(product((.01, .30), DIRECTIONS, ("focal", "distance")))
    ):
        yield "size_perspective", overlap, direction, SHARPNESS[(index + (span == 900)) % 3], 0, span, perspective


def manufactured_strips(element, family, rejected, slots=None, cache=None):
    if cache is None:
        cache = {}
    for sweep, overlap, direction, (level, fraction), rotation, span, perspective in (slots or sweep_slots()):
        stem = f"{element}-{family}-{sweep}-o{round(overlap*100):02}-{direction}-{level}-r{rotation}-{span}-{perspective}"
        key = overlap, direction, rotation, span, perspective
        sign = 1 if direction == "front_to_front" else -1
        if key not in cache:
            feasible = []
            for bend in np.geomspace(*CURVATURE_SEARCH, 11):
                candidate = fitted_strip(element, family, overlap, sign * bend, ANGLES[rotation], span, perspective)
                if candidate is not None:
                    feasible.append((candidate["curvature"], bend))
            cache[key] = sorted(feasible)
        feasible = cache[key]
        if len(feasible) < 2:
            rejected.append(dict(case_id=stem, element=element, target_family=family, sweep=sweep,
                                 reason="fewer than two feasible bend settings in the bounded search"))
            continue
        curvatures, bends = np.asarray(feasible).T
        goal = curvatures[0] + fraction * (curvatures[-1] - curvatures[0])
        bend = np.interp(goal, curvatures, bends)
        candidate = fitted_strip(element, family, overlap, sign * bend, ANGLES[rotation], span, perspective, True)
        if candidate is None:
            rejected.append(dict(case_id=stem, element=element, target_family=family, sweep=sweep,
                                 reason="interpolated sharpness did not yield a valid converged overlap"))
            continue
        plane = candidate["plane"]
        # Project onto the two linear coordinates to prove global injectivity.
        witness = plane[:, [1, 2, 0]]
        reason, metrics = validate(element, candidate["nodes"], candidate["scale"], witness)
        if reason:
            rejected.append(dict(case_id=stem, element=element, target_family=family, sweep=sweep, reason=reason))
            continue
        info = dict(case_id=stem, family=family, sweep=sweep, target_overlap=overlap,
                    sharpness=dict(level=level, normalized_target=fraction, feasible_min_per_m=curvatures[0],
                                   feasible_max_per_m=curvatures[-1], curvature_per_m=candidate["curvature"],
                                   bend_setting=sign * bend, method="Maximum physical transverse curvature"),
                    direction=direction, rotation_id=rotation, angles=ANGLES[rotation],
                    target_span_px=span, perspective=perspective, distance_m=candidate["distance"],
                    focal_px=candidate["focal_px"], fold_axis=candidate["axis"], critical_level=candidate["critical"],
                    critical_crossings=candidate["cuts"], construction_level=candidate["level"], scale=candidate["scale"],
                    overlap=candidate["overlap"], quality="deterministic", **candidate["offsets"], **metrics)
        if sweep == "rotation":
            info["parent_case_id"] = f"{element}-{family}-primary-o{round(overlap*100):02}-{direction}-{level}-r0-256-nominal"
        yield candidate["nodes"], info


def analytic_strip_roots(element, ray, info):
    """Intersect the camera ray with the quadratic ruled strip."""
    from reference import domain

    roll, rx, ry = info["angles"]
    plane = Rotation.from_euler("xyz", (rx, ry, roll), degrees=True).as_matrix()
    x, y, z = plane.T
    scale = info["scale"]
    origin = np.array((0, 0, info["distance_m"]))
    target = np.r_[ray, 1]
    normal = np.cross(target, y)
    coefficients = (normal @ x * scale * info["sharpness"]["bend_setting"],
                    normal @ z * scale, normal @ origin)
    axis = np.asarray(info["fold_axis"])
    across = np.array((-axis[1], axis[0]))
    result = []
    image_y = y[:2] - ray * y[2]
    for q in np.roots(coefficients):
        if abs(q.imag) > 1e-9:
            continue
        q = q.real
        point = origin + scale * (x * info["sharpness"]["bend_setting"] * q*q + z*q)
        s = ((ray * point[2] - point[:2]) @ image_y) / (scale * (image_y @ image_y))
        uv = (q + info["construction_level"]) * axis + (s + anchor(element) @ across) * across
        if domain(element, uv, -p.F_PARENT_TOL) and point[2] + scale * s * y[2] > 0:
            if all(np.linalg.norm(uv - other) > p.F_MERGE for other in result):
                result.append(uv)
    return result


def rare_candidates(element):
    for i, (roll, stretch) in enumerate(zip((0, 12, 24, 36, 48), (32, 28, 36, 42, 48))):
        nodes, info = manufactured(element, "D", roll=roll, depth_stretch=stretch)
        info.update(case_id=f"{element}-D-rare-{i:02}", sweep="rare", angles=(roll, 0, 0))
        yield nodes, info
    if element == "tri6":
        # For Z=z0+k r², the perspective-facing numerator is z0-k r².
        # Swapping the transverse axes gives a back-facing circular island.
        for family, centres, radii in (
            ("E", ((1/3,1/3),(.34,.33),(.32,.34),(.35,.32),(.33,.35)), (.075,.095,.065,.085,.105)),
            ("F", ((.22,.20),(.52,.21),(.20,.48),(.26,.18),(.44,.18)), (.035,.04,.05,.055,.06)),
        ):
            for index,(centre,radius) in enumerate(zip(centres,radii)):
                scale = .05
                k = .20 + .025 * index

                def graph(uv):
                    xy = ((uv - centre)*scale)[:, ::-1]
                    z = scale*k*(radius*radius + np.sum((xy/scale)**2,axis=1))
                    return np.column_stack((xy,z))

                nodes = graph(NODES[element])
                focal_px = 256*k*radius
                yield nodes, dict(family=family, case_id=f"{element}-{family}-rare-graph-{index:02}",
                                  sweep="rare", angles=(0,0,0), focal_px=focal_px,
                                  graph_centre=centre, graph_radius=radius, graph_curvature_parameter=k,
                                  graph_scale_m=scale, graph_depth_m=scale*k*radius*radius)
        return
    for nodes, info in deterministic(element, False):
        family = info["family"]
        if family not in ("E", "F"):
            continue
        rolls = (0, 17, 34)
        for i, roll in enumerate(rolls):
            if family == "E" and info["interior_constant"] == .995 and i == 2:
                continue
            if family == "F" and info["interior_constant"] == .9995 and i == 2:
                continue
            rolled = nodes.copy()
            rolled[:, :2] = nodes[:, :2] @ Rotation.from_euler("z", roll, degrees=True).as_matrix()[:2, :2].T
            yield rolled, dict(info, case_id=f"{element}-{family}-rare-{info['interior_constant']}-{i}",
                               sweep="rare", angles=(roll, 0, 0))


def projected_contours(element, poly, resolution):
    import contourpy
    from shapely.geometry import LineString

    line = np.linspace(0, 1, resolution)
    u, v = np.meshgrid(line, line)
    face = facing(poly, np.stack((u, v), axis=-1))
    parent = Polygon(corners(element))
    curves = []
    for contour in contourpy.contour_generator(x=line, y=line, z=face).lines(0):
        inside = LineString(contour).intersection(parent)
        for segment in getattr(inside, "geoms", (inside,)):
            if segment.geom_type == "LineString" and not segment.is_empty:
                curves.append(np.asarray(segment.coords))
    return curves


def rare_classification(element, nodes, info):
    from scipy.optimize import root
    from reference import domain

    poly = polynomial(element, nodes)
    family = info["family"]
    curves = projected_contours(element, poly, 129)
    if family == "D":
        # Eliminate u from the two ray equations for the analytic cusp.
        # The resulting monic cubic has a triple root exactly when b=a²/3, c=a³/27.
        zeros = info["analytic_roots"]
        lam = -sum(zeros[i] * zeros[j] for i, j in ((0, 1), (0, 2), (1, 2)))
        mu = np.prod(zeros)
        z0 = evaluate(poly, np.array((info["analytic_u_shift"] / info["analytic_u_scale"],
                                     info["analytic_v_anchor"])))[2]
        v_delta = 1 / info["analytic_parent_scale"]
        k = evaluate(poly, np.array((info["analytic_u_shift"] / info["analytic_u_scale"],
                                     info["analytic_v_anchor"] + v_delta)))[2] - z0

        def triple(xy):
            x, y = xy
            a, b, c = x*k, x*z0 - lam - y*k, -mu - y*z0
            return b - a*a/3, c - a*a*a/27

        candidate = root(triple, (lam/z0, -mu/z0))
        if not candidate.success or np.linalg.norm(triple(candidate.x)) > 1e-10:
            return None
        x, _ = candidate.x
        v = -x*k/3
        u = v*v + x*(z0 + k*v)
        uv = np.array(((u + info["analytic_u_shift"])/info["analytic_u_scale"],
                       v/info["analytic_parent_scale"] + info["analytic_v_anchor"]))
        if not domain(element, uv, 1e-6):
            return None
        point = evaluate(poly, uv)
        return dict(status="confirmed", method="Monic ray cubic triple root with nonzero cubic coefficient",
                    family=family, cusp_parent=uv, cusp_ideal_ray=point[:2]/point[2],
                    triple_root_residual=np.linalg.norm(triple(candidate.x)), contour_resolution=129,
                    critical_components=len(curves))

    if (len(curves) != 1 or np.linalg.norm(curves[0][0] - curves[0][-1]) > 1e-8):
        return None
    centred = Polygon(curves[0]).covers(Polygon(corners(element)).centroid)
    if centred != (family == "E"):
        return None
    return dict(status="confirmed", method="One closed projected critical contour in the parent domain",
                family=family, contains_parent_centre=centred, contour_resolution=129,
                critical_components=1, boundary_crossings=[])


def supplemental_strips(element, cases, count):
    """Fill the family weighting with explicit additional in-plane orientations."""
    from copy import deepcopy

    parents = sorted((item for item in cases if item[1]["sweep"] == "primary"),
                     key=lambda item: (item[1]["direction"], item[1]["target_overlap"], item[1]["case_id"]))
    if not parents:
        return
    # Alternate the two reviewed directions when both have feasible cases.
    directions = [[item for item in parents if item[1]["direction"] == direction] for direction in DIRECTIONS]
    directions = [items for items in directions if items]
    for index in range(count):
        group = directions[index % len(directions)]
        source, parent = group[(index // len(directions)) % len(group)]
        info = deepcopy(parent)
        roll_delta = 3.125 + index * 1.375
        nodes = np.asarray(source) @ Rotation.from_euler("z", roll_delta, degrees=True).as_matrix().T
        boundary = evaluate(polynomial(element, nodes), outline(corners(element), 128))
        span = np.ptp(boundary[:, :2] / boundary[:, 2:], axis=0).max() * info["focal_px"]
        # A rigid in-plane rotation preserves overlap. Rescale focal length to
        # keep the same maximum projected span for these supplemental cases.
        ratio = info["target_span_px"] / span
        info["focal_px"] *= ratio
        for field in ("numerator_px2", "denominator_px2"):
            info["overlap"][field] *= ratio ** 2
        info.update(case_id=f"{parent['case_id']}-supplement-{index:02}", sweep="supplemental",
                    parent_case_id=parent["case_id"], angles=(parent["angles"][0] + roll_delta, 0, 0),
                    rotation_id=None, perspective="supplemental_focal")
        yield nodes, info


def enriched_rays(element, nodes, info, rays, strategies, seed):
    from shapely import contains_xy, from_wkb
    from shapely.ops import unary_union

    if "fold_axis" in info:
        axis = np.asarray(info["fold_axis"])
        critical = info["critical_level"]
        regions = [clip(corners(element), axis, critical, sign) for sign in (-1, 1)]
        poly = polynomial(element, nodes)
        branches = projected_polygons(lambda uv: evaluate(poly, uv), regions, 128)
        if branches is None:
            return rays, strategies
        intersection = branches[0].intersection(branches[1])
    elif info.get("overlap_probe_regions"):
        intersection = unary_union([from_wkb(bytes.fromhex(region)) for region in info["overlap_probe_regions"]])
    else:
        return rays, strategies
    rng = np.random.default_rng(seed)
    bounds = intersection.bounds
    if not bounds or intersection.area <= 0:
        return rays, strategies
    fill = intersection.area / ((bounds[2] - bounds[0]) * (bounds[3] - bounds[1]))
    points = rng.uniform(bounds[:2], bounds[2:], size=(min(65536, max(512, int(512/fill))), 2))
    points = points[contains_xy(intersection, points[:, 0], points[:, 1])][:128]
    mask = [i for i, tag in enumerate(strategies) if tag == "projected_box"][:len(points)]
    rays = np.array(rays, copy=True)
    strategies = list(strategies)
    for index, point in zip(mask, points):
        rays[index] = point
        strategies[index] = "overlap_targeted"
    return rays, strategies


def rare_measurements(element, nodes, info):
    """Measure area by root counts between projected boundary and critical curves."""
    from shapely.geometry import LineString
    from shapely.ops import nearest_points, polygonize
    from shapely import unary_union
    from multiroot_oracle import scipy_audit, start_grid

    poly = polynomial(element, nodes)
    focal_px = info.get("focal_px",FOCAL_PX)
    previous = None
    result = None
    curvature = None
    overlap_regions = []
    for n in (129, 257, 513):
        curves = projected_contours(element, poly, n)

        def project(uv):
            values = evaluate(poly, uv)
            return values[:, :2] / values[:, 2:]

        boundary = LineString(project(outline(corners(element), n))).union(
            LineString(project(np.array([outline(corners(element), n)[-1], corners(element)[0]]))))
        lines = [boundary]
        for curve in curves:
            points = project(curve)
            if np.linalg.norm(curve[0] - curve[-1]) > 1e-8:
                from shapely.geometry import Point
                for j in (0, -1):
                    points[j] = nearest_points(Point(points[j]), boundary)[1].coords[0]
            lines.append(LineString(points))
        areas = np.zeros(2)
        current_regions = []
        for region in polygonize(unary_union(lines, grid_size=1e-11)):
            if region.area <= 1e-15:
                continue
            ray = np.array(region.representative_point().coords[0])
            count = len(scipy_audit(element, poly, ray, start_grid(element, 9),focal_px))
            if count:
                areas[1] += region.area
                if count > 1:
                    areas[0] += region.area
                    current_regions.append(region.wkb_hex)
        if not areas[1]:
            continue
        if current_regions:
            overlap_regions = current_regions
        fraction = areas[0] / areas[1]
        error = abs(previous - fraction) if previous is not None else None
        result = dict(achieved=fraction, numerator_px2=areas[0]*focal_px**2,
                      denominator_px2=areas[1]*focal_px**2, contour_resolution=n,
                      uncertainty=error, converged=error is not None and error <= min(.0001,max(1e-8,.02*fraction)) and areas[0] > 0,
                      method="Polygonized projected critical and boundary curves with independent region root counts")
        previous = fraction
        if result["converged"]:
            break
    if curves:
        uv = np.concatenate(curves)
        xyz = evaluate(poly, uv)
        jac = derivatives(poly, uv)
        q = xyz[:, :2] / xyz[:, 2:]
        projected = jac[:, :2] - q[..., None] * jac[:, 2, None, :]
        direction = np.linalg.svd(projected)[2][:, -1]
        tangent = np.einsum("nij,nj->ni", jac, direction)
        forward = derivatives(poly, uv + 1e-4 * direction)
        backward = derivatives(poly, uv - 1e-4 * direction)
        second = np.einsum("nij,nj->ni", (forward-backward) / 2e-4, direction)
        normals = np.cross(jac[:, :, 0], jac[:, :, 1])
        curvature = np.max(np.abs(np.sum(second * normals, axis=1)) /
                           (np.linalg.norm(normals, axis=1) * np.sum(tangent*tangent, axis=1)))
    if result is not None and not result["converged"]:
        result.update(achieved=None, numerator_px2=None, denominator_px2=None,
                      reason="Projected area estimate did not converge to a positive overlap")
    return result, dict(curvature_per_m=curvature, contour_resolution=n,
                        method="Maximum normal curvature along the projected near-null direction"), overlap_regions

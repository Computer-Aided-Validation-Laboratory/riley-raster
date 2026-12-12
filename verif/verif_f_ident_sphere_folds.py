#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Identify and classify folded elements in the Case F sphere200 and sphere2000 meshes."""

from collections import Counter
import numpy as np

from common import ROOT, camera
from multiroot_geometry import facing
from multiroot_population import (
    CORNER_DISTANCE, EDGE_ALIGNMENT_DEG, corners, projected_contours,
)
from multiroot_sphere import SENSOR_FILL_RADIUS, SPHERE_CENTRE, SPHERE_RADIUS
from reference import polynomial, swap_order, tensor, world
import verif_params as p


SCENES = ("sphere200", "sphere2000")
ELEMENTS = p.HIGH_ORDER
GRID_RES = 33
CONTOUR_RES = 65
BOUNDARY_TOL = 2.5 / (CONTOUR_RES - 1)


def edge_points(vertices, point):
    best = None
    for idx in range(len(vertices)):
        a = vertices[idx]
        b = vertices[(idx + 1) % len(vertices)]
        ab = b - a
        denom = float(ab @ ab)
        t = float(np.clip(((point - a) @ ab) / denom, 0.0, 1.0))
        proj = a + t * ab
        dist = float(np.linalg.norm(point - proj))
        if best is None or dist < best[0]:
            best = (dist, idx, t)
    return best


def classify_folded_element(element, poly):
    curves = projected_contours(element, poly, CONTOUR_RES)
    if not curves:
        return "unclassified"
    if len(curves) > 1:
        return "multi_component"
    curve = curves[0]
    if np.linalg.norm(curve[0] - curve[-1]) <= 1e-4:
        return "interior_closed"
    verts = corners(element)
    start = edge_points(verts, curve[0])
    end = edge_points(verts, curve[-1])
    if start[0] > BOUNDARY_TOL or end[0] > BOUNDARY_TOL:
        return "unclassified"
    # Check alignment of chord between boundary crossings against parent edges.
    chord = curve[-1] - curve[0]
    chord_len = float(np.linalg.norm(chord))
    if chord_len <= 1e-12:
        return "unclassified"
    axis = np.array((-chord[1], chord[0])) / chord_len
    edges = np.roll(verts, -1, axis=0) - verts
    nearest_parallel = float(np.min(np.abs(edges @ axis) / np.linalg.norm(edges, axis=1)))
    if nearest_parallel <= np.sin(np.deg2rad(EDGE_ALIGNMENT_DEG)):
        return "A_edge_aligned"
    cuts = ((start[1], start[2]), (end[1], end[2]))
    for (i, pos), (j, other) in (cuts, cuts[::-1]):
        if (i + 1) % len(verts) == j and (1.0 - pos) <= CORNER_DISTANCE and other <= CORNER_DISTANCE:
            return "B_corner"
    return "C_oblique"


def analyse_mesh(scene, element):
    path = ROOT / "data" / "bench" / f"{element}_{scene}"
    xyz = np.loadtxt(path / "coords.csv", delimiter=",")
    connect = np.loadtxt(path / "connect.csv", delimiter=",", dtype=int)
    cam = camera()
    focal_px = cam["focal"] / cam["pitch"]
    view_radius = SENSOR_FILL_RADIUS * min(cam["size"])
    distance = SPHERE_RADIUS * np.hypot(1, focal_px / view_radius)
    position = SPHERE_CENTRE + (0, 0, distance)
    nodes = world(xyz - position)[connect[:, swap_order(element)]]
    uv = tensor(element, GRID_RES)

    counts = Counter()
    for elem_nodes in nodes:
        poly = polynomial(element, elem_nodes)
        with np.errstate(invalid="ignore", divide="ignore"):
            vals = facing(poly, uv)
        finite = vals[np.isfinite(vals)]
        lo, hi = float(finite.min()), float(finite.max())
        if lo >= -1e-12:
            counts["front_only"] += 1
        elif hi <= 1e-12:
            counts["back_only"] += 1
        else:
            counts["folded"] += 1
            counts[classify_folded_element(element, poly)] += 1
    return len(nodes), counts


def main():
    for scene in SCENES:
        for element in ELEMENTS:
            total, counts = analyse_mesh(scene, element)
            folded = counts["folded"]
            breakdown = ", ".join(
                f"{key}={counts[key]}"
                for key in ("A_edge_aligned", "B_corner", "C_oblique",
                            "interior_closed", "multi_component", "unclassified")
                if counts[key]
            )
            print(
                f"{scene:10s} {element:5s} | total={total:4d} "
                f"(front={counts['front_only']:4d}, back={counts['back_only']:4d}, "
                f"folded={folded:3d}) | {breakdown or 'none'}"
            )


if __name__ == "__main__":
    main()

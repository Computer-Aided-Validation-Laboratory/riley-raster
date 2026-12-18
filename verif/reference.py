# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Independent FP64 camera and finite-element reference calculations."""
from functools import lru_cache
import json
from pathlib import Path
import numpy as np

import verif_params as p
from common import camera, mesh

MIDSIDE_BULGE_LIMITS = json.loads(Path(__file__).with_name("midside_bulge_limits.json").read_text(encoding="utf-8"))

TRI = np.array(((0,0), (1,0), (0,1), (.5,0), (.5,.5), (0,.5)))
QUAD = np.array(((0,0), (1,0), (1,1), (0,1), (.5,0), (1,.5), (.5,1), (0,.5), (.5,.5)))
NODES = {name: (TRI if name.startswith("tri") else QUAD)[:int(name[-1])] for name in p.ELEMENTS}


def swap_order(element):
    nodes = NODES[element]
    return np.argmax(np.all(nodes[:, None] == nodes[None, :, ::-1], axis=-1), axis=1)


def world(camera_xyz):
    return np.asarray(camera_xyz) * (1, -1, -1)


def midside_offset_fraction(element, deformed, undeformed):
    corners = 3 if element.startswith("tri") else 4
    start = deformed[:corners]
    end = np.roll(start, -1, axis=0)
    offset = deformed[corners:2*corners] - (start+end)/2
    original = undeformed[:corners]
    lengths = np.linalg.norm(np.roll(original, -1, axis=0)-original, axis=1)
    return float(np.max(np.linalg.norm(offset, axis=1)/lengths))


def midside_inward_bulge_fraction(element, deformed, undeformed):
    corners = 3 if element.startswith("tri") else 4
    start = deformed[:corners]
    end = np.roll(start, -1, axis=0)
    midpoints = (start + end) / 2
    offset = deformed[corners:2*corners] - midpoints
    edges = end - start
    tangent = edges / np.linalg.norm(edges, axis=1, keepdims=True)
    inward = start.mean(axis=0) - midpoints
    inward -= np.sum(inward * tangent, axis=1, keepdims=True) * tangent
    inward /= np.linalg.norm(inward, axis=1, keepdims=True)
    original = undeformed[:corners]
    lengths = np.linalg.norm(np.roll(original, -1, axis=0) - original, axis=1)
    return float(max(np.max(np.sum(offset * inward, axis=1) / lengths), 0.0))


def exceeds_midside_bulge_limits(element, deformed, undeformed):
    limits = MIDSIDE_BULGE_LIMITS.get(element)
    if limits is None:
        return False, 0.0, 0.0
    max_offset = midside_offset_fraction(element, deformed, undeformed)
    max_inward = midside_inward_bulge_fraction(element, deformed, undeformed)
    exceeds = (
        max_offset > limits["outward"] + p.C_MIDSIDE_ROUNDOFF_MARGIN
        or max_inward > limits["inward"] + p.C_MIDSIDE_ROUNDOFF_MARGIN
    )
    return exceeds, max_offset, max_inward


def scene_mesh(element, nodes):
    # A positive canonical raster Jacobian gives a front-facing native element
    # after transposing its parent axes. The shader reports the native axes.
    return mesh(element, world(nodes), swap_order(element))


def from_native(element, uv):
    uv = uv if element.startswith("tri") else (uv + 1) / 2
    return uv[..., ::-1]


def reverse_native(element, uv):
    uv = uv[..., ::-1]
    return uv if element.startswith("tri") else 2*uv-1


def domain(element, uv, margin=0):
    return ((uv >= margin).all(axis=-1)
            & ((uv.sum(axis=-1) <= 1-margin) if element.startswith("tri")
               else (uv <= 1-margin).all(axis=-1)))


def distance_to_parent_boundary(element, uv):
    far = 1-uv.sum(axis=-1) if element.startswith("tri") else np.min(1-uv, axis=-1)
    return np.minimum(np.min(uv, axis=-1), far)


def tensor(element, count, margin=0):
    line = np.linspace(margin, 1-margin, count) if count > 1 else np.array([.5])
    grid = np.stack(np.meshgrid(line, line), axis=-1).reshape(-1, 2)
    return grid[domain(element, grid, margin)]


def anchor(element):
    return np.full(2, 1/3 if element.startswith("tri") else .5)


def rotation(angle):
    a = np.deg2rad(angle)
    return np.array(((np.cos(a), -np.sin(a)), (np.sin(a), np.cos(a))))


def distort(q, lens):
    kind = lens.get("kind", "none")
    if kind == "none":
        return q
    x, y = np.moveaxis(q, -1, 0)
    model = lens.get("extended", lens.get("brown"))
    if model is not None:
        r = x*x+y*y
        k1,k2,k3,k4,k5,k6,p1,p2 = (model.get(key,0) for key in ("k1","k2","k3","k4","k5","k6","p1","p2"))
        radial = (1+r*(k1+r*(k2+r*k3)))/(1+r*(k4+r*(k5+r*k6)))
        x, y = (x*radial+2*p1*x*y+p2*(r+2*x*x),
                y*radial+p1*(r+2*y*y)+2*p2*x*y)
    if "polynomial" in lens:
        terms = np.stack([x**(n-j)*y**j for n in range(lens.get("degree",2)+1)
                          for j in range(n+1)], axis=-1)
        return np.stack((x,y),axis=-1) + terms @ np.asarray(lens["polynomial"]).reshape(-1,2)
    return np.stack((x,y), axis=-1)


def lens_jacobian(q, lens):
    # The copied fixtures are rational/polynomial and analytic on the test domain.
    return np.stack([distort(q + 1e-25j*axis, lens).imag/1e-25 for axis in np.eye(2)], axis=-1)


def lens_condition(cam, extra=None):
    if not cam["lens"]:
        return 1.0
    f = cam["focal"]/cam["pitch"]
    low = -np.asarray(cam["principal"])/f
    high = (np.asarray(cam["size"])-cam["principal"])/f
    if extra is not None:
        low = np.minimum(low, np.min(extra, axis=0))
        high = np.maximum(high, np.max(extra, axis=0))
    # Include a margin for preimages at the observed sensor corners.
    margin = .2*(high-low)
    grid = np.stack(np.meshgrid(*(np.linspace(a,b,33) for a,b in zip(low-margin,high+margin))),axis=-1)
    jac = lens_jacobian(grid, cam["lens"])
    return float(np.linalg.eigvalsh((jac+np.swapaxes(jac,-1,-2))/2).min())


def project(xyz, cam):
    xyz = np.asarray(xyz)
    return distort(xyz[..., :2]/xyz[..., 2, None], cam["lens"])*(cam["focal"]/cam["pitch"]) + cam["principal"]


def pixels(size):
    return np.stack(np.meshgrid(np.arange(size[0])+.5, np.arange(size[1])+.5), axis=-1)


def sensor(pix, size):
    return np.all((pix >= 0) & (pix < size), axis=-1)


def align(cam, xyz, raster, shift=(0,0)):
    index = np.floor(raster).astype(int)
    target = index + .5
    manufactured = dict(cam, principal=cam["principal"]+target-raster+shift, pixel=index)
    error = np.linalg.norm(project(xyz, manufactured)-target-shift)
    return manufactured, target, error


@lru_cache
def basis(element):
    exponents = [(0,0),(1,0),(0,1)]
    if element != "tri3":
        exponents += [(1,1)]
    if element in p.HIGH_ORDER:
        exponents += [(2,0),(0,2)]
    if element in ("quad8","quad9"):
        exponents += [(2,1),(1,2)]
    if element == "quad9":
        exponents += [(2,2)]
    powers = np.array(exponents)
    return powers, np.linalg.inv(monomials(NODES[element], powers))


def monomials(uv, powers):
    return (uv[..., None, 0] ** powers[:, 0]) * (uv[..., None, 1] ** powers[:, 1])


def polynomial(element, nodes):
    powers, inverse = basis(element)
    return powers, inverse @ nodes


def evaluate(poly, uv):
    exponents, coefficients = poly
    return monomials(uv, exponents) @ coefficients


def derivatives(poly, uv):
    exponents, coefficients = poly
    return np.stack([monomials(uv, np.maximum(exponents-axis,0)) @
                     (coefficients*exponents[:, i, None]) for i,axis in enumerate(np.eye(2,dtype=int))],
                    axis=-1)

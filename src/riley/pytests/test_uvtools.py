# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
from __future__ import annotations

import numpy as np
import pytest

import riley


@pytest.mark.parametrize("cap", (1.0, np.longdouble("0.7")))
def test_project_uvs_planar_centered_xy(cap: float | np.longdouble) -> None:
    coords = np.array(((0.0, 0.0, 0.0), (2.5, 1.0, 0.0)))
    uvs = riley.project_uvs_planar_centered(coords, (4, 2), cap)
    assert uvs.dtype == np.float64
    cap = float(cap)
    lower, upper = (1 - cap) / 2, (1 + cap) / 2
    assert uvs.min() == lower and uvs.max() == upper
    np.testing.assert_allclose(uvs.mean(axis=0), (0.5, 0.5))
    np.testing.assert_allclose(uvs[1] - uvs[0], (cap * 5 / 6, -cap))


@pytest.mark.parametrize(
    "plane",
    [
        riley.EUVProjPlane.XY,
        riley.EUVProjPlane.YZ,
        riley.EUVProjPlane.XZ,
    ],
)
def test_project_uvs_planar_centered_axis_planes(
    plane: riley.EUVProjPlane,
) -> None:
    coords = np.array(
        ((0.0, 0.0, 0.0), (2.0, 3.0, 4.0), (1.0, 1.0, 1.0)),
    )

    uvs = riley.project_uvs_planar_centered(coords, (100, 100), 0.8, plane)

    assert uvs.shape == (3, 2)
    assert np.all((uvs >= 0.0) & (uvs <= 1.0))


def test_project_uvs_planar_bbox_best_fits_inside_bbox() -> None:
    coords = np.array(
        ((0.0, 0.0, 0.0), (4.0, 1.0, 0.0), (0.0, 1.0, 0.0)),
    )

    uvs = riley.project_uvs_planar_bbox(
        coords,
        (101, 101),
        riley.UVPixelBBox(20.0, 20.0, 80.0, 80.0),
        riley.EUVProjPlane.XY,
    )

    pixels_x = uvs[:, 0] * 100.0
    pixels_y = (1.0 - uvs[:, 1]) * 100.0
    assert np.all((pixels_x >= 20.0) & (pixels_x <= 80.0))
    assert np.all((pixels_y >= 20.0) & (pixels_y <= 80.0))


def test_project_uvs_planar_custom_plane() -> None:
    coords = np.array(
        ((0.0, 0.0, 1.0), (1.0, 0.0, 1.0), (0.0, 1.0, 1.0)),
    )
    plane = riley.UVProjPlane(
        normal=np.array((0.0, 0.0, 1.0)),
        origin=np.array((0.0, 0.0, 1.0)),
    )

    uvs = riley.project_uvs_planar_centered(coords, (100, 100), 1.0, plane)

    assert np.all(np.isfinite(uvs))


def test_project_uvs_cylinder_front_centered_and_caps() -> None:
    radius = 0.0125
    height = 0.025
    coords = np.array(
        (
            (0.0, 0.0, radius),          # front bottom
            (0.0, height, radius),       # front top rim
            (radius, height / 2, 0.0),   # right mid-wall
            (-radius, height / 2, 0.0),  # left mid-wall
            (0.0, height, 0.0),          # top cap center
            (0.0, 0.0, 0.0),             # bottom cap center
        ),
        dtype=np.float64,
    )
    uvs = riley.project_uvs_cylinder(coords, (2464, 2056), uv_span_max=0.9)

    assert uvs.shape == (6, 2)
    assert np.all(np.isfinite(uvs))
    assert np.all((uvs >= 0.05 - 1e-12) & (uvs <= 0.95 + 1e-12))
    assert np.isclose(uvs[0, 0], 0.5)
    assert np.isclose(uvs[1, 0], 0.5)
    assert uvs[2, 0] > 0.5
    assert uvs[3, 0] < 0.5
    # Top cap center continues past top rim in v; bottom cap center continues past bottom rim.
    assert uvs[4, 1] < uvs[1, 1] < uvs[0, 1] < uvs[5, 1]


def test_split_mesh_cylinder_uvs_planar_caps_and_wall() -> None:
    radius = 0.0125
    height = 0.025
    coords = np.array(
        (
            (0.0, 0.0, radius),          # 0: front bottom rim
            (radius, 0.0, 0.0),          # 1: right bottom rim
            (0.0, height, radius),       # 2: front top rim
            (radius, height, 0.0),       # 3: right top rim
            (0.0, height, 0.0),          # 4: top cap center
            (0.0, 0.0, 0.0),             # 5: bottom cap center
        ),
        dtype=np.float64,
    )
    # 1 wall tri, 1 top cap tri, 1 bottom cap tri (sharing rim nodes 0,1,2,3)
    connect = np.array(
        (
            (0, 1, 2),  # wall
            (2, 3, 4),  # top cap
            (0, 5, 1),  # bottom cap
        ),
        dtype=np.int64,
    )

    out_coords, out_connect, out_uvs, node_map = riley.split_mesh_cylinder_uvs(
        coords,
        connect,
        (2464, 2056),
        uv_span_max=0.9,
    )

    assert out_connect.shape == connect.shape
    assert out_coords.shape[0] == out_uvs.shape[0] == node_map.shape[0]
    # Shared rim nodes (0, 1, 2) must be duplicated so wall and caps do not share UVs.
    assert out_coords.shape[0] > coords.shape[0]
    np.testing.assert_allclose(out_coords, coords[node_map])
    assert np.all((out_uvs >= 0.05 - 1e-12) & (out_uvs <= 0.95 + 1e-12))

    # Top cap UVs should be axis-aligned planar: center (0, h, 0) at (0.5, 0.5),
    # +X rim has u > 0.5 and v == 0.5, +Z rim has u == 0.5 and v != 0.5.
    top_uvs = out_uvs[out_connect[1]]
    np.testing.assert_allclose(top_uvs[2], (0.5, 0.5), atol=1e-12)
    assert top_uvs[1, 0] > 0.5
    assert np.isclose(top_uvs[1, 1], 0.5, atol=1e-12)
    assert np.isclose(top_uvs[0, 0], 0.5, atol=1e-12)
    assert not np.isclose(top_uvs[0, 1], 0.5)

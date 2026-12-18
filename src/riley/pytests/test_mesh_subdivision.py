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
from riley.python import meshconst, meshconv


def _signed_tri_areas_xy(coords: np.ndarray, connect: np.ndarray) -> np.ndarray:
    p0 = coords[connect[:, 0], :2]
    p1 = coords[connect[:, 1], :2]
    p2 = coords[connect[:, 2], :2]
    return 0.5 * (
        (p1[:, 0] - p0[:, 0]) * (p2[:, 1] - p0[:, 1])
        - (p1[:, 1] - p0[:, 1]) * (p2[:, 0] - p0[:, 0])
    )


def _assert_no_duplicate_coords(coords: np.ndarray, atol: float = 1e-12) -> None:
    diff = coords[:, None, :] - coords[None, :, :]
    dist = np.linalg.norm(diff, axis=-1)
    np.fill_diagonal(dist, np.inf)
    assert np.min(dist) > atol


@pytest.mark.parametrize(
    "elem_type",
    (
        riley.EElemType.TRI6,
        riley.EElemType.TRI7,
        riley.EElemType.QUAD4,
        riley.EElemType.QUAD8,
        riley.EElemType.QUAD9,
    ),
)
def test_shape_functions_kronecker_delta_and_partition_of_unity(
    elem_type: riley.EElemType,
) -> None:
    shape_fn = meshconv._SUBDIV_SHAPE_FN_MAP[elem_type]
    para_nodes = meshconst.RILEY_PARA_COORD_MAP[elem_type]
    n_nodes = len(para_nodes)

    # Kronecker delta at every parent parametric node.
    mat = np.array([shape_fn(xi, eta) for xi, eta in para_nodes], dtype=np.float64)
    np.testing.assert_allclose(mat, np.eye(n_nodes), atol=1e-14)

    # Partition of unity at deterministic interior sample points.
    if elem_type in (riley.EElemType.TRI6, riley.EElemType.TRI7):
        pts = ((0.1, 0.2), (0.25, 0.5), (1.0 / 3.0, 1.0 / 3.0), (0.6, 0.3))
    else:
        pts = ((-0.7, -0.3), (0.0, 0.0), (0.4, -0.8), (0.9, 0.5))
    for xi, eta in pts:
        assert np.isclose(sum(shape_fn(xi, eta)), 1.0, atol=1e-14)


@pytest.mark.parametrize("subdiv_order", (1, 2, 4, 8))
def test_subdivide_tri6_analytic_quadratic(subdiv_order: int) -> None:
    # Two adjacent TRI6 elements covering [0, 1]^2 sharing diagonal edge (1, 2, 4).
    xy = np.array(
        [
            [0.0, 0.0],  # 0
            [1.0, 0.0],  # 1
            [0.0, 1.0],  # 2
            [0.5, 0.0],  # 3
            [0.5, 0.5],  # 4
            [0.0, 0.5],  # 5
            [1.0, 1.0],  # 6
            [1.0, 0.5],  # 7
            [0.5, 1.0],  # 8
        ],
        dtype=np.float64,
    )
    x, y = xy[:, 0], xy[:, 1]
    z = 1.0 + 2.0 * x - 3.0 * y + 4.0 * x**2 - 5.0 * x * y + 6.0 * y**2
    coords = np.column_stack((x, y, z))
    connect = np.array(
        [
            [0, 1, 2, 3, 4, 5],
            [1, 6, 2, 7, 8, 4],
        ],
        dtype=np.uintp,
    )
    mesh = riley.MeshGeometry(riley.EElemType.TRI6, coords, connect)
    field_2d = np.column_stack((x**2 - y, 3.0 * x * y + 0.5 * y**2))

    sub_mesh, sub_fields = riley.subdivide_mesh_to_tri3(
        mesh, subdiv_order, nodal_fields={"f": field_2d}
    )

    assert sub_mesh.elem_type == riley.EElemType.TRI3
    assert sub_mesh.connect.shape == (2 * subdiv_order**2, 3)
    assert sub_mesh.coords.shape[0] == (subdiv_order + 1) ** 2
    _assert_no_duplicate_coords(sub_mesh.coords)

    sx, sy, sz = sub_mesh.coords[:, 0], sub_mesh.coords[:, 1], sub_mesh.coords[:, 2]
    expected_z = 1.0 + 2.0 * sx - 3.0 * sy + 4.0 * sx**2 - 5.0 * sx * sy + 6.0 * sy**2
    np.testing.assert_allclose(sz, expected_z, atol=1e-13)
    np.testing.assert_allclose(
        sub_fields["f"], np.column_stack((sx**2 - sy, 3.0 * sx * sy + 0.5 * sy**2)), atol=1e-13
    )

    areas = _signed_tri_areas_xy(sub_mesh.coords, sub_mesh.connect)
    assert np.all(areas > 0.0)
    assert np.isclose(np.sum(areas), 1.0, atol=1e-14)


@pytest.mark.parametrize("subdiv_order", (1, 2, 3, 6))
def test_subdivide_tri7_analytic_cubic_bubble(subdiv_order: int) -> None:
    # Single reference TRI7 element with quadratic base + cubic bubble 27 * l0 * l1 * l2.
    para = np.asarray(meshconst.RILEY_PARA_COORD_MAP[riley.EElemType.TRI7], dtype=np.float64)
    x, y = para[:, 0], para[:, 1]
    l0 = 1.0 - x - y
    z = 0.5 + x**2 + 0.75 * y**2 + 27.0 * 0.4 * l0 * x * y
    coords = np.column_stack((x, y, z))
    connect = np.array([[0, 1, 2, 3, 4, 5, 6]], dtype=np.uintp)
    mesh = riley.MeshGeometry(riley.EElemType.TRI7, coords, connect)
    bubble_field = 27.0 * l0 * x * y

    sub_mesh, sub_fields = riley.subdivide_mesh_to_tri3(
        mesh, subdiv_order, nodal_fields={"bubble": bubble_field}
    )

    assert sub_mesh.elem_type == riley.EElemType.TRI3
    assert sub_mesh.connect.shape == (subdiv_order**2, 3)
    assert sub_mesh.coords.shape[0] == (subdiv_order + 1) * (subdiv_order + 2) // 2

    sx, sy, sz = sub_mesh.coords[:, 0], sub_mesh.coords[:, 1], sub_mesh.coords[:, 2]
    sl0 = 1.0 - sx - sy
    expected_z = 0.5 + sx**2 + 0.75 * sy**2 + 27.0 * 0.4 * sl0 * sx * sy
    np.testing.assert_allclose(sz, expected_z, atol=1e-13)
    np.testing.assert_allclose(sub_fields["bubble"], 27.0 * sl0 * sx * sy, atol=1e-13)

    areas = _signed_tri_areas_xy(sub_mesh.coords, sub_mesh.connect)
    assert np.all(areas > 0.0)
    assert np.isclose(np.sum(areas), 0.5, atol=1e-14)


@pytest.mark.parametrize("subdiv_order", (1, 2, 4, 8))
def test_subdivide_quad4_analytic_bilinear(subdiv_order: int) -> None:
    # Two adjacent QUAD4 elements covering [0, 2] x [0, 1] sharing edge (1, 2).
    xy = np.array(
        [
            [0.0, 0.0],  # 0
            [1.0, 0.0],  # 1
            [1.0, 1.0],  # 2
            [0.0, 1.0],  # 3
            [2.0, 0.0],  # 4
            [2.0, 1.0],  # 5
        ],
        dtype=np.float64,
    )
    x, y = xy[:, 0], xy[:, 1]
    z = 0.5 - 1.2 * x + 2.3 * y + 0.8 * x * y
    coords = np.column_stack((x, y, z))
    connect = np.array(
        [
            [0, 1, 2, 3],
            [1, 4, 5, 2],
        ],
        dtype=np.uintp,
    )
    mesh = riley.MeshGeometry(riley.EElemType.QUAD4, coords, connect)
    u = np.column_stack((x * y, 2.0 * x - y))

    sub_mesh, sub_fields = riley.subdivide_mesh_to_tri3(
        mesh, subdiv_order, nodal_fields={"u": u}
    )

    assert sub_mesh.elem_type == riley.EElemType.TRI3
    assert sub_mesh.connect.shape == (4 * subdiv_order**2, 3)
    assert sub_mesh.coords.shape[0] == (2 * subdiv_order + 1) * (subdiv_order + 1)
    _assert_no_duplicate_coords(sub_mesh.coords)

    sx, sy, sz = sub_mesh.coords[:, 0], sub_mesh.coords[:, 1], sub_mesh.coords[:, 2]
    expected_z = 0.5 - 1.2 * sx + 2.3 * sy + 0.8 * sx * sy
    np.testing.assert_allclose(sz, expected_z, atol=1e-13)
    np.testing.assert_allclose(
        sub_fields["u"], np.column_stack((sx * sy, 2.0 * sx - sy)), atol=1e-13
    )

    areas = _signed_tri_areas_xy(sub_mesh.coords, sub_mesh.connect)
    assert np.all(areas > 0.0)
    assert np.isclose(np.sum(areas), 2.0, atol=1e-14)


@pytest.mark.parametrize("subdiv_order", (1, 2, 4, 8))
def test_subdivide_quad8_analytic_serendipity(subdiv_order: int) -> None:
    # Two adjacent QUAD8 elements covering [0, 2] x [0, 1] sharing edge (1, 2, mid 5).
    xy = np.array(
        [
            [0.0, 0.0],  # 0
            [1.0, 0.0],  # 1
            [1.0, 1.0],  # 2
            [0.0, 1.0],  # 3
            [0.5, 0.0],  # 4
            [1.0, 0.5],  # 5 (shared mid)
            [0.5, 1.0],  # 6
            [0.0, 0.5],  # 7
            [2.0, 0.0],  # 8
            [2.0, 1.0],  # 9
            [1.5, 0.0],  # 10
            [2.0, 0.5],  # 11
            [1.5, 1.0],  # 12
        ],
        dtype=np.float64,
    )
    x, y = xy[:, 0], xy[:, 1]
    # Serendipity polynomial space: {1, x, y, x^2, xy, y^2, x^2 y, x y^2}.
    z = (
        1.0
        + 0.5 * x
        - 1.5 * y
        + 2.0 * x**2
        + 3.0 * x * y
        - 2.5 * y**2
        + 1.2 * x**2 * y
        - 0.7 * x * y**2
    )
    coords = np.column_stack((x, y, z))
    connect = np.array(
        [
            [0, 1, 2, 3, 4, 5, 6, 7],
            [1, 8, 9, 2, 10, 11, 12, 5],
        ],
        dtype=np.uintp,
    )
    mesh = riley.MeshGeometry(riley.EElemType.QUAD8, coords, connect)
    field_3d = np.stack((x**2 * y, x * y**2, x**2 + y**2), axis=-1)

    sub_mesh, sub_fields = riley.subdivide_mesh_to_tri3(
        mesh, subdiv_order, nodal_fields={"f": field_3d}
    )

    assert sub_mesh.elem_type == riley.EElemType.TRI3
    assert sub_mesh.connect.shape == (4 * subdiv_order**2, 3)
    assert sub_mesh.coords.shape[0] == (2 * subdiv_order + 1) * (subdiv_order + 1)
    _assert_no_duplicate_coords(sub_mesh.coords)

    sx, sy, sz = sub_mesh.coords[:, 0], sub_mesh.coords[:, 1], sub_mesh.coords[:, 2]
    expected_z = (
        1.0
        + 0.5 * sx
        - 1.5 * sy
        + 2.0 * sx**2
        + 3.0 * sx * sy
        - 2.5 * sy**2
        + 1.2 * sx**2 * sy
        - 0.7 * sx * sy**2
    )
    np.testing.assert_allclose(sz, expected_z, atol=1e-13)
    np.testing.assert_allclose(
        sub_fields["f"],
        np.stack((sx**2 * sy, sx * sy**2, sx**2 + sy**2), axis=-1),
        atol=1e-13,
    )

    areas = _signed_tri_areas_xy(sub_mesh.coords, sub_mesh.connect)
    assert np.all(areas > 0.0)
    assert np.isclose(np.sum(areas), 2.0, atol=1e-14)


@pytest.mark.parametrize("subdiv_order", (1, 2, 4, 8))
def test_subdivide_quad9_analytic_biquadratic(subdiv_order: int) -> None:
    # Two adjacent QUAD9 elements covering [0, 2] x [0, 1] including x^2 y^2 term.
    xy = np.array(
        [
            [0.0, 0.0],  # 0
            [1.0, 0.0],  # 1
            [1.0, 1.0],  # 2
            [0.0, 1.0],  # 3
            [0.5, 0.0],  # 4
            [1.0, 0.5],  # 5 (shared mid)
            [0.5, 1.0],  # 6
            [0.0, 0.5],  # 7
            [0.5, 0.5],  # 8 (elem 0 centre)
            [2.0, 0.0],  # 9
            [2.0, 1.0],  # 10
            [1.5, 0.0],  # 11
            [2.0, 0.5],  # 12
            [1.5, 1.0],  # 13
            [1.5, 0.5],  # 14 (elem 1 centre)
        ],
        dtype=np.float64,
    )
    x, y = xy[:, 0], xy[:, 1]
    z = (
        1.0
        + 0.5 * x
        - 1.5 * y
        + 2.0 * x**2
        + 3.0 * x * y
        - 2.5 * y**2
        + 1.2 * x**2 * y
        - 0.7 * x * y**2
        + 4.5 * x**2 * y**2
    )
    coords = np.column_stack((x, y, z))
    connect = np.array(
        [
            [0, 1, 2, 3, 4, 5, 6, 7, 8],
            [1, 9, 10, 2, 11, 12, 13, 5, 14],
        ],
        dtype=np.uintp,
    )
    mesh = riley.MeshGeometry(riley.EElemType.QUAD9, coords, connect)
    biquad = x**2 * y**2

    sub_mesh, sub_fields = riley.subdivide_mesh_to_tri3(
        mesh, subdiv_order, nodal_fields={"biquad": biquad}
    )

    assert sub_mesh.elem_type == riley.EElemType.TRI3
    assert sub_mesh.connect.shape == (4 * subdiv_order**2, 3)
    assert sub_mesh.coords.shape[0] == (2 * subdiv_order + 1) * (subdiv_order + 1)
    _assert_no_duplicate_coords(sub_mesh.coords)

    sx, sy, sz = sub_mesh.coords[:, 0], sub_mesh.coords[:, 1], sub_mesh.coords[:, 2]
    expected_z = (
        1.0
        + 0.5 * sx
        - 1.5 * sy
        + 2.0 * sx**2
        + 3.0 * sx * sy
        - 2.5 * sy**2
        + 1.2 * sx**2 * sy
        - 0.7 * sx * sy**2
        + 4.5 * sx**2 * sy**2
    )
    np.testing.assert_allclose(sz, expected_z, atol=1e-13)
    np.testing.assert_allclose(sub_fields["biquad"], sx**2 * sy**2, atol=1e-13)

    areas = _signed_tri_areas_xy(sub_mesh.coords, sub_mesh.connect)
    assert np.all(areas > 0.0)
    assert np.isclose(np.sum(areas), 2.0, atol=1e-14)


def test_subdivide_mesh_to_tri3_validation_errors() -> None:
    tri3 = riley.MeshGeometry(
        riley.EElemType.TRI3,
        np.array([[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]]),
        np.array([[0, 1, 2]], dtype=np.uintp),
    )
    with pytest.raises(riley.MeshError):
        riley.subdivide_mesh_to_tri3(tri3, 2)

    quad4 = riley.MeshGeometry(
        riley.EElemType.QUAD4,
        np.array([[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [1.0, 1.0, 0.0], [0.0, 1.0, 0.0]]),
        np.array([[0, 1, 2, 3]], dtype=np.uintp),
    )
    with pytest.raises(riley.MeshError):
        riley.subdivide_mesh_to_tri3(quad4, 0)
    with pytest.raises(riley.MeshError):
        riley.subdivide_mesh_to_tri3(quad4, True)
    with pytest.raises(riley.MeshError):
        riley.subdivide_mesh_to_tri3(quad4, 2, nodal_fields={"bad": np.zeros((3, 2))})

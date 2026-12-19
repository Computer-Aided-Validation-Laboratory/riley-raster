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


def _make_tri6_mesh(subtess_divs: int | None = None) -> riley.Mesh:
    coords = np.array(
        [
            [-0.5, -0.5, 0.0],
            [0.5, -0.5, 0.0],
            [0.0, 0.5, 0.0],
            [0.0, -0.5, 0.0],
            [0.25, 0.0, 0.0],
            [-0.25, 0.0, 0.0],
        ],
        dtype=np.float64,
    )
    connect = np.array([[0, 1, 2, 3, 4, 5]], dtype=np.uintp)
    field = np.ones((1, 6, 1), dtype=np.float64)
    shader = riley.NodalShader(field=field, scaling_type=riley.ScaleStrategy.none)
    return riley.Mesh(
        mesh_type=riley.MeshType.tri6,
        coords=coords,
        connect=connect,
        disp=None,
        shaders=riley.MeshShaderSet(mono=shader),
        subtess_divs=subtess_divs,
    )


def _make_camera(principal_point_px: tuple[float, float] | None = None) -> riley.Camera:
    return riley.Camera(
        pixels_num=(64, 64),
        pixels_size=(5.0e-6, 5.0e-6),
        pos_world=(0.0, 0.0, 2.0),
        rot_world=(0.0, 0.0, 0.0),
        roi_cent_world=(0.0, 0.0, 0.0),
        focal_length=5.0e-4,
        sub_sample=1,
        background_value=0.0,
        principal_point_px=principal_point_px,
    )


def test_advanced_threading_cabi_matches_default() -> None:
    mesh = _make_tri6_mesh()
    cam = _make_camera()
    cfg_default = riley.RasterConfig(
        parallel=1,
        save_strategy=riley.SaveStrategy.memory,
    )
    cfg_adv = riley.RasterConfig(
        parallel=2,
        save_strategy=riley.SaveStrategy.memory,
        threading=riley.AdvancedThreading(
            render_group_count=1,
            frame_batch_size_per_group=2,
            max_geom_jobs_in_flight_per_group=1,
            max_geom_workers_per_job=1,
            geom_scheduling_mode=riley.GeometrySchedulingMode.pack,
            max_raster_workers_per_job=2,
        ),
    )
    img_default = riley.raster([mesh], [cam], cfg_default)
    img_adv = riley.raster([mesh], [cam], cfg_adv)
    assert img_default is not None and img_adv is not None
    np.testing.assert_allclose(img_adv, img_default, atol=0.0, rtol=0.0)


def test_mesh_subtess_divs_cabi() -> None:
    cam = _make_camera()
    cfg = riley.RasterConfig(parallel=1, save_strategy=riley.SaveStrategy.memory)
    img_native = riley.raster([_make_tri6_mesh(subtess_divs=None)], [cam], cfg)
    img_sub = riley.raster([_make_tri6_mesh(subtess_divs=2)], [cam], cfg)
    assert img_native is not None and img_sub is not None
    # Planar tri6 subdivided to 4 tri3 matches native tri6 exactly.
    np.testing.assert_allclose(img_sub, img_native, atol=1e-14, rtol=0.0)

    with pytest.raises(ValueError):
        riley.raster([_make_tri6_mesh(subtess_divs=0)], [cam], cfg)


def test_camera_principal_point_px_cabi() -> None:
    mesh = _make_tri6_mesh()
    cfg = riley.RasterConfig(parallel=1, save_strategy=riley.SaveStrategy.memory)
    img_center = riley.raster([mesh], [_make_camera(principal_point_px=None)], cfg)
    img_shifted = riley.raster([mesh], [_make_camera(principal_point_px=(40.0, 32.0))], cfg)
    assert img_center is not None and img_shifted is not None
    assert not np.array_equal(img_center, img_shifted)

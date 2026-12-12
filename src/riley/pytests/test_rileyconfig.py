# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Tests for Python raster configuration defaults and parallel budgets."""

import pytest
import riley

from .test_shaderpipe import scene


def test_raster_config_defaults_to_zig_auto_offline() -> None:
    config = riley.RasterConfig()
    assert config.render_mode == riley.RenderMode.offline
    assert config.parallel is None
    assert config.save_strategy == riley.SaveStrategy.memory
    assert config.solver_mode == riley.SolverMode.multiroot_fast


def test_multiroot_solver_mode_can_be_configured() -> None:
    config = riley.RasterConfig()
    config.solver_mode = int(riley.SolverMode.multiroot_robust)
    assert config.solver_mode == riley.SolverMode.multiroot_robust



@pytest.mark.parametrize("budget", (1, 4, 65535))
def test_raster_config_accepts_explicit_thread_budget(budget: int) -> None:
    assert riley.RasterConfig(parallel=budget).parallel == budget


def test_raster_config_accepts_validation_mode() -> None:
    config = riley.RasterConfig(validate_input=riley.ValidateInput.full)
    assert config.validate_input is riley.ValidateInput.full


def test_raster_config_has_no_obsolete_output_or_statistics_settings() -> None:
    config = riley.RasterConfig()
    assert not hasattr(config, "image_save_mode")
    assert not hasattr(config, "save_bits")
    assert not hasattr(config, "full_stats_save_iter_map")
    assert not hasattr(riley.ReportMode, "full_stats")


def test_raster_config_exposes_edge_fun_mode_and_halo() -> None:
    config = riley.RasterConfig()
    assert config.oneroot_edge_fun_mode == riley.EdgeFunMode.on_the_fly
    assert config.multiroot_edge_fun_mode == riley.EdgeFunMode.pre_calc
    assert config.raster_halo_px_override is None

    config.oneroot_edge_fun_mode = int(riley.EdgeFunMode.pre_calc)
    config.multiroot_edge_fun_mode = int(riley.EdgeFunMode.on_the_fly)
    config.raster_halo_px_override = 2
    assert config.oneroot_edge_fun_mode == riley.EdgeFunMode.pre_calc
    assert config.multiroot_edge_fun_mode == riley.EdgeFunMode.on_the_fly
    assert config.raster_halo_px_override == 2


@pytest.mark.parametrize("solver_mode", tuple(riley.SolverMode))
def test_solver_options_reach_native_render(solver_mode: riley.SolverMode) -> None:
    mesh, camera, config = scene()
    config.solver_mode = solver_mode
    config.oneroot_hull_stages = riley.SingleRootHullMode.off
    config.oneroot_hull_fallback = riley.AdaptiveHullFallback.convex
    config.oneroot_nodal_bbox_padding_fraction = 0.25
    config.multiroot_patch_certificate = riley.MultirootPatchCertificate.bernstein
    config.raster_halo_px_override = 0

    image = riley.raster(mesh, camera, config)
    assert image.shape == (1, 1, 1, 32, 32)
    assert image[0, 0, 0, 16, 16] > 0


@pytest.mark.parametrize(
    ("field", "error"),
    (
        ("solver_mode", "InvalidSolverMode"),
        ("oneroot_hull_stages", "InvalidSingleRootHullStages"),
        ("oneroot_hull_fallback", "InvalidSingleRootHullFallback"),
        ("multiroot_patch_certificate", "InvalidMultirootPatchCertificate"),
    ),
)
def test_solver_options_are_validated_by_native_bridge(field: str, error: str) -> None:
    mesh, camera, config = scene()
    setattr(config, field, 99)
    with pytest.raises(RuntimeError, match=error):
        riley.raster(mesh, camera, config)

# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
import importlib.util
from pathlib import Path

from lagobind import setup

PROJECT_ROOT = Path(__file__).resolve().parent


def ensure_python_package_data() -> None:
    sync_script_path = PROJECT_ROOT / "scripts" / "sync_python_package_data.py"
    spec = importlib.util.spec_from_file_location(
        "riley_sync_python_package_data",
        sync_script_path,
    )
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Could not load sync script: {sync_script_path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.sync_python_package_data()


setup(
    name="riley-raster",
    pre_build=ensure_python_package_data,
)

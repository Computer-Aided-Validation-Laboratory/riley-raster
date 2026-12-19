#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 3: sphere2000 SIMD and hull ablation."""
from __future__ import annotations

from _bench_util import run_simple_bench


def main() -> int:
    return run_simple_bench(
        bench_id=3,
        name="sphere2000",
        dir_name="bench3_sphere2000",
        variants=[
            ("on", "on_no_fallback"),
            ("on", "off"),
            ("off", "off"),
            ("off", "on_no_fallback"),
        ],
        description=__doc__,
    )


if __name__ == "__main__":
    raise SystemExit(main())

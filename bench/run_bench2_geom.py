#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 2: geometry processing throughput."""
from __future__ import annotations

from _bench_util import run_simple_bench


def main() -> int:
    return run_simple_bench(
        bench_id=2,
        name="geom",
        dir_name="bench2_geom",
        variants=[("on", "on_no_fallback")],
        description=__doc__,
        extra_geom_suffix=True,
    )


if __name__ == "__main__":
    raise SystemExit(main())

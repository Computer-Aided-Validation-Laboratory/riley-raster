#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Paper Benchmark 4 (distorted only): DIC UQ multi-threading scaling."""
from __future__ import annotations

from run_bench4_dicuq import run_dicuq_bench


def main() -> int:
    return run_dicuq_bench(
        description=__doc__ or "",
        distort_modes=("mild_barrel",),
        run_tag="bench4_dicuq_distort",
    )


if __name__ == "__main__":
    raise SystemExit(main())

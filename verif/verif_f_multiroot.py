# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
import argparse

from common import launch
from multiroot import run


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--case-id")
    selection.add_argument("--ray-id")
    args, remaining = parser.parse_known_args()

    def replay(case):
        case.selected_case_id = args.case_id
        case.selected_ray_id = args.ray_id
        run(case)

    import sys
    sys.argv[1:] = remaining
    launch("F", replay)

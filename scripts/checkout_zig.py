"""Build Riley from this checkout with pinned or explicitly forked packages."""

import os

from lagobind.toolchain import select_zig_runner


def zig_runner() -> list[str]:
    return select_zig_runner()


def build_command(runner: list[str]) -> list[str]:
    forks = os.environ.get("RILEY_ZIG_FORKS", "")
    return [*runner, "build", *(f"--fork={path}" for path in forks.split(os.pathsep) if path)]

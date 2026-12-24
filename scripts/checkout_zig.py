"""Build Riley from this checkout with pinned or explicitly forked packages."""

import importlib.util
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def zig_runner() -> list[str]:
    source = ROOT / "src" / "riley" / "_zig_toolchain.py"
    spec = importlib.util.spec_from_file_location("_riley_checkout_toolchain", source)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Could not load the Zig toolchain selector at {source}")
    toolchain = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(toolchain)
    return toolchain.select_zig_runner()


def build_command(runner: list[str]) -> list[str]:
    forks = os.environ.get("RILEY_ZIG_FORKS", "")
    return [*runner, "build", *(f"--fork={path}" for path in forks.split(os.pathsep) if path)]

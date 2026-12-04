"""Paths and provenance for fresh paper analysis runs."""
from __future__ import annotations

import datetime
import os
import pathlib
import re

from bench_common import repo_root


ROOT = repo_root()
VERSION_FILE = "riley-version.txt"
VERIF_ROOT = pathlib.Path(os.environ.get("RILEY_PAPER_VERIF_ROOT", ROOT / "verif"))


def riley_version() -> str:
    manifest = (ROOT / "build.zig.zon").read_text()
    version = re.search(r'^\s*\.version\s*=\s*"([^"]+)"\s*,', manifest, re.MULTILINE)
    if version is None:
        raise ValueError("Missing .version in build.zig.zon")
    return version[1]


def write_version(directory: pathlib.Path) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / VERSION_FILE).write_text(riley_version() + "\n")


def new_run(path: pathlib.Path | None, kind: str, smoke: bool) -> pathlib.Path:
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    profile = "smoke" if smoke else "paper"
    run = (path or ROOT / "out" / "paper" / f"{kind}_{profile}_{stamp}").resolve()
    run.mkdir(parents=True)
    print(f"Run directory: {run}", flush=True)
    return run

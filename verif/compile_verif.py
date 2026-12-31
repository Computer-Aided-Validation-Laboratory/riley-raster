# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compile the checkout's standalone native verification driver."""
import argparse
import shlex
import subprocess
import sys

from common import ROOT, TAGS, binary, digest, encode, git, preflight
import verif_params as p

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_zig import build_command, zig_runner  # noqa: E402

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--optimize", choices=("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"),
                        default=p.BUILD_MODE)
    args = parser.parse_args()
    runner = zig_runner()
    cmd = [*build_command(runner), "verif", "-Dprecision=f64", "-Dsimd=on",
           f"-Doptimize={args.optimize}", f"-j{p.RENDER_THREADS}",
           "--prefix-exe-dir", str(binary().parent.resolve())]
    if p.BUILD_TARGET != "native":
        cmd.append(f"-Dtarget={p.BUILD_TARGET}")
    print(shlex.join(cmd), flush=True)
    subprocess.run(cmd, cwd=ROOT, check=True)
    preflight(TAGS)
    zig_ver = subprocess.check_output([*runner, "version"], cwd=ROOT, text=True).strip()
    record = dict(
        command=cmd,
        zig_version=zig_ver,
        commit=git("rev-parse", "HEAD"),
        artifact_sha256=digest(binary()),
    )
    build = binary().parent / "verif_build.json"
    temporary=build.with_suffix(".tmp")
    temporary.write_text(encode(record)+"\n")
    temporary.replace(build)

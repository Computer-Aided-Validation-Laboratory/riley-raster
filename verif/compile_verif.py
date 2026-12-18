# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Compile the checkout's standalone native verification driver."""
import shlex
import subprocess

from common import ROOT, TAGS, binary, digest, encode, git, preflight
import verif_params as p

if __name__ == "__main__":
    cmd = ["zig", "build", "verif", "-Dprecision=f64", "-Dsimd=on",
           f"-Doptimize={p.BUILD_MODE}", f"-j{p.RENDER_THREADS}"]
    if p.BUILD_TARGET != "native":
        cmd.append(f"-Dtarget={p.BUILD_TARGET}")
    print(shlex.join(cmd), flush=True)
    subprocess.run(cmd, cwd=ROOT, check=True)
    preflight(TAGS)
    zig_ver = subprocess.check_output(["zig", "version"], text=True).strip()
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

#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# ------------------------------------------------------------------------------
"""Run Gmsh, rabbit-fem (MOOSE), and Riley CSV export for the notched plate."""
from __future__ import annotations

from pathlib import Path
import re
import shutil
import tempfile
import time

import numpy as np
from pyvale.mooseherder import GmshRunner, MooseRunner
import riley

# ------------------------------------------------------------------------------
# Simulation Configuration Constants
# ------------------------------------------------------------------------------
USE_PLASTICITY: bool = False
MESH_DIMS: int = 2  # 2 or 3
LOCAL_NOTCH_REFINEMENT: bool = False
ELEM_TYPE: str = "tri6"  # tri3, tri6, quad4, quad8, quad9
MESH_REF: int = 4
NUM_THREADS: int = 4

TEXTURE_SIZE: tuple[int, int] = (2464, 2056)
# 1024x1024 camera viewing ~28 mm FOV of 25x35 mm plate => ~1 texel/px (~4 px
# speckles for the 5 MPx speckle_mono.bmp pattern).
UV_SPAN_MAX: float = 0.62

MESH_ORDER: dict[str, int] = {
    "tri3": 1,
    "tri6": 2,
    "quad4": 1,
    "quad8": 2,
    "quad9": 2,
}


def sim_dir() -> Path:
    return Path(__file__).resolve().parent


def sim_stem(
    dims: int,
    use_plasticity: bool,
    elem_type: str,
    mesh_ref: int,
    local_notch_ref: bool,
) -> str:
    mat_tag = "plas" if use_plasticity else "elas"
    ref_tag = "locref" if local_notch_ref else "unif"
    return f"platenotch_{dims}d_{mat_tag}_{ref_tag}_{elem_type}_ref{mesh_ref}"


def _patch_geo_text(
    geo_text: str,
    msh_name: str,
    mesh_ref: int,
    local_notch_ref: bool,
    n_threads: int,
) -> str:
    text = re.sub(
        r'file_name\s*=\s*"[^"]*";',
        f'file_name = "{msh_name}";',
        geo_text,
    )
    text = re.sub(
        r"(?m)^mesh_ref\s*=\s*[^;]+;",
        f"mesh_ref = {mesh_ref};",
        text,
    )
    ref_factor = "2.0" if local_notch_ref else "1.0"
    text = re.sub(
        r"(?m)^ref_factor\s*=\s*[^;]+;",
        f"ref_factor = {ref_factor};",
        text,
    )
    if not local_notch_ref:
        text = re.sub(
            r"(?m)^Background Field\s*=\s*3;",
            "// Background Field = 3;",
            text,
        )
        text = re.sub(
            r"(?m)^Mesh\.RecombinationAlgorithm\s*=\s*2;",
            "Mesh.RecombinationAlgorithm = 1;",
            text,
        )
    text = re.sub(
        r"(?m)^num_threads\s*=\s*[^;]+;",
        f"num_threads = {n_threads};",
        text,
    )
    return text


def _patch_moose_text(moose_text: str, msh_name: str) -> str:
    text = re.sub(r"(?m)^meshFile\s*=.*$\n?", "", moose_text)
    text = re.sub(r"(?m)^simName\s*=.*$\n?", "", text)
    text = re.sub(
        r"(type\s*=\s*FileMesh\s*\n\s*file\s*=\s*)'[^']+'",
        f"\\1'{msh_name}'",
        text,
    )
    return text


def _map_surface_to_volume_indices(
    vol_coords: np.ndarray,
    surf_coords: np.ndarray,
) -> np.ndarray:
    coord_to_idx: dict[tuple[float, ...], int] = {}
    for node_idx, coord in enumerate(vol_coords):
        key = tuple(float(val) for val in coord)
        coord_to_idx[key] = node_idx
    surf_node_idxs = np.empty(surf_coords.shape[0], dtype=np.int64)
    for ii, coord in enumerate(surf_coords):
        key = tuple(float(val) for val in coord)
        surf_node_idxs[ii] = coord_to_idx[key]
    return surf_node_idxs


def export_exodus_to_riley_csv(
    exodus_path: Path,
    dims: int,
    csv_dir: Path,
) -> int:
    """Convert Exodus output to Riley CSVs and return surface element count."""
    disp_keys = (
        ("disp_x", "disp_y") if dims == 2 else ("disp_x", "disp_y", "disp_z")
    )
    sim = riley.load_exodus(exodus_path, disp_keys=disp_keys)
    if sim.disp is None or len(sim.disp) < dims:
        raise ValueError(f"Exodus file missing {dims}D displacement fields.")

    block = next(iter(sim.elem_blocks.values()))
    convention = riley.ConnectConvention(
        block.elem_type,
        riley.EConnectAxis.ROW,
        1,
        node_order=riley.ENodeOrder.EXODUS,
    )
    mesh = riley.convert_mesh(sim.coords, block.connect, convention)
    riley.verify_mesh(mesh)

    if dims == 3:
        surface = riley.extract_surface(mesh)
        riley.verify_mesh(surface)
        node_idxs = _map_surface_to_volume_indices(mesh.coords, surface.coords)
        out_coords = surface.coords
        out_connect = surface.connect
    else:
        node_idxs = np.arange(mesh.coords.shape[0], dtype=np.int64)
        out_coords = mesh.coords
        out_connect = mesh.connect

    coords_3d = out_coords
    if coords_3d.shape[1] == 2:
        zeros = np.zeros((coords_3d.shape[0], 1), dtype=np.float64)
        coords_3d = np.hstack((coords_3d, zeros))
    uvs = riley.project_uvs_planar_centered(
        coords_3d,
        texture_size=TEXTURE_SIZE,
        uv_span_max=UV_SPAN_MAX,
    )

    csv_dir.mkdir(parents=True, exist_ok=True)
    np.savetxt(csv_dir / "coords.csv", out_coords, delimiter=",")
    np.savetxt(csv_dir / "connect.csv", out_connect, delimiter=",", fmt="%d")
    np.savetxt(
        csv_dir / "field_disp_x.csv",
        sim.disp[0][node_idxs],
        delimiter=",",
    )
    np.savetxt(
        csv_dir / "field_disp_y.csv",
        sim.disp[1][node_idxs],
        delimiter=",",
    )
    if dims == 3:
        np.savetxt(
            csv_dir / "field_disp_z.csv",
            sim.disp[2][node_idxs],
            delimiter=",",
        )
    np.savetxt(csv_dir / "uvs.csv", uvs, delimiter=",")
    return int(out_connect.shape[0])


def run_simulation(
    *,
    dims: int = MESH_DIMS,
    use_plasticity: bool = USE_PLASTICITY,
    elem_type: str = ELEM_TYPE,
    mesh_ref: int = MESH_REF,
    local_notch_ref: bool = LOCAL_NOTCH_REFINEMENT,
    n_threads: int = NUM_THREADS,
) -> dict[str, object]:
    """Run Gmsh, rabbit-fem (MOOSE), and Riley CSV export for one case."""
    if dims not in (2, 3):
        raise ValueError(f"MESH_DIMS must be 2 or 3, got {dims}")
    if elem_type not in MESH_ORDER:
        raise ValueError(f"Unsupported element type: {elem_type}")

    base = sim_dir()
    mat_tag = "plas" if use_plasticity else "elas"
    stem = sim_stem(dims, use_plasticity, elem_type, mesh_ref, local_notch_ref)
    geo_src = base / f"platenotch_{dims}d_{elem_type}.geo"
    moose_src = base / f"platenotch{dims}d_{mat_tag}.i"
    msh_name = f"{stem}.msh"

    with tempfile.TemporaryDirectory(prefix="notchedplate-") as tmp:
        tmp_root = Path(tmp)
        work_dir = tmp_root / "inputs"
        work_dir.mkdir(parents=True, exist_ok=True)

        for inc_file in base.glob("*.i"):
            shutil.copy2(inc_file, work_dir / inc_file.name)

        geo_work = work_dir / geo_src.name
        geo_work.write_text(
            _patch_geo_text(
                geo_src.read_text(),
                msh_name=msh_name,
                mesh_ref=mesh_ref,
                local_notch_ref=local_notch_ref,
                n_threads=n_threads,
            )
        )

        gmsh_out = tmp_root / "gmsh_out"
        gmsh_runner = GmshRunner(
            geo_file=geo_work,
            mesh_dims=dims,
            mesh_order=MESH_ORDER[elem_type],
            output_file_name=msh_name,
        )
        t0 = time.perf_counter()
        print(f"[notchedplate] Gmsh: {stem}", flush=True)
        gmsh_runner.run(output_dir=gmsh_out)
        msh_dst = base / msh_name
        shutil.copy2(gmsh_out / msh_name, msh_dst)
        shutil.copy2(gmsh_out / msh_name, work_dir / msh_name)
        print(
            f"[notchedplate] Gmsh done in {time.perf_counter() - t0:.2f}s",
            flush=True,
        )

        moose_work = work_dir / moose_src.name
        moose_work.write_text(
            _patch_moose_text(moose_src.read_text(), msh_name=msh_name)
        )
        moose_out = tmp_root / "moose_out"
        moose_runner = MooseRunner(
            n_tasks=None,
            n_threads=n_threads,
            output_file_base=stem,
        )
        t1 = time.perf_counter()
        print(f"[notchedplate] MOOSE: {stem}", flush=True)
        moose_runner.run(
            moose_work,
            output_dir=moose_out,
            input_root=work_dir,
        )
        exo_dst = base / f"{stem}.e"
        shutil.copy2(moose_out / f"{stem}.e", exo_dst)
        print(
            f"[notchedplate] MOOSE done in {time.perf_counter() - t1:.2f}s",
            flush=True,
        )

    csv_dir = base / "riley_csv" / stem
    num_elems = export_exodus_to_riley_csv(exo_dst, dims=dims, csv_dir=csv_dir)
    print(
        f"[notchedplate] Exported {num_elems} elements to {csv_dir}",
        flush=True,
    )
    return {
        "stem": stem,
        "dims": dims,
        "material": mat_tag,
        "local_notch_refinement": local_notch_ref,
        "elem_type": elem_type,
        "mesh_ref": mesh_ref,
        "num_elems": num_elems,
        "csv_dir": str(csv_dir.relative_to(base)),
    }


def main() -> int:
    run_simulation()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Extract Riley surface mesh and CSV datasets from the cylinder Exodus simulation."""

from __future__ import annotations

from pathlib import Path
import numpy as np

import riley


def extract_surface_from_exodus(
    exodus_path: Path,
    output_dir: Path,
) -> None:
    """Extract tri6 surface mesh, map 3D displacement fields, generate cylindrical UVs, and save CSVs."""
    print(f"Loading Exodus file: {exodus_path}")
    sim = riley.load_exodus(
        exodus_path,
        disp_keys=("disp_x", "disp_y", "disp_z"),
    )

    if sim.disp is None or len(sim.disp) < 3:
        raise ValueError("Simulation data does not contain 3D displacements.")

    block = sim.elem_blocks["connect1"]
    convention = riley.ConnectConvention(
        block.elem_type,
        riley.EConnectAxis.ROW,
        1,
        node_order=riley.ENodeOrder.EXODUS,
    )
    volume = riley.convert_mesh(sim.coords, block.connect, convention)
    riley.verify_mesh(volume)

    surface = riley.extract_surface(volume)
    riley.verify_mesh(surface)

    coord_to_idx: dict[tuple[float, ...], int] = {}
    for node_idx, coord in enumerate(volume.coords):
        key = tuple(float(v) for v in coord)
        if key in coord_to_idx:
            raise ValueError("Duplicate node coordinate in volume mesh.")
        coord_to_idx[key] = node_idx

    surface_node_idxs = np.empty(surface.coords.shape[0], dtype=np.int64)
    for ii, coord in enumerate(surface.coords):
        key = tuple(float(v) for v in coord)
        if key not in coord_to_idx:
            raise ValueError(
                f"Surface coordinate {key} not found in volume mesh."
            )
        surface_node_idxs[ii] = coord_to_idx[key]

    # Split wall and end-cap faces along the rim so the cylindrical wall gets
    # clean cylindrical UVs (seam on -Z) and the top/bottom caps get distortion-free
    # axis-aligned planar UVs at the same physical speckle scale.
    split_coords, split_connect, uvs, split_to_surf = riley.split_mesh_cylinder_uvs(
        surface.coords,
        surface.connect,
        (2464, 2056),
        axis=(0.0, 1.0, 0.0),
        origin=(0.0, 0.0, 0.0),
        seam_direction=(0.0, 0.0, -1.0),
        uv_span_max=0.9,
    )
    split_vol_idxs = surface_node_idxs[split_to_surf]
    disp_x = sim.disp[0][split_vol_idxs]
    disp_y = sim.disp[1][split_vol_idxs]
    disp_z = sim.disp[2][split_vol_idxs]

    output_dir.mkdir(parents=True, exist_ok=True)

    print(80 * "-")
    print(f"Extracted Surface Mesh: {surface.elem_type}")
    print(f"Volume coords shape:    {volume.coords.shape}")
    print(f"Volume connect shape:   {volume.connect.shape}")
    print(f"Surface coords shape:   {split_coords.shape}")
    print(f"Surface connect shape:  {split_connect.shape}")
    print(f"Displacement shape:     {disp_x.shape}")
    print(
        f"UV extent:              min={np.min(uvs, axis=0)}, "
        f"max={np.max(uvs, axis=0)}"
    )
    print(80 * "-")

    np.savetxt(output_dir / "coords.csv", split_coords, delimiter=",")
    np.savetxt(
        output_dir / "connect.csv",
        split_connect,
        delimiter=",",
        fmt="%d",
    )
    np.savetxt(output_dir / "field_disp_x.csv", disp_x, delimiter=",")
    np.savetxt(output_dir / "field_disp_y.csv", disp_y, delimiter=",")
    np.savetxt(output_dir / "field_disp_z.csv", disp_z, delimiter=",")
    np.savetxt(output_dir / "uvs.csv", uvs, delimiter=",")

    print(f"Saved CSV datasets to {output_dir}")


def main() -> None:
    base_dir = Path(__file__).resolve().parent
    datasets = (
        ("cylinder_comp_out.e", "cylinder_comp_out"),
        ("cylinder_quad4_out.e", "cylinder_quad4_out"),
        ("cylinder_quad8_out.e", "cylinder_quad8_out"),
        ("cylinder_quad9_out.e", "cylinder_quad9_out"),
    )
    for exo_name, out_name in datasets:
        exodus_path = base_dir / exo_name
        if exodus_path.is_file():
            extract_surface_from_exodus(exodus_path, base_dir / out_name)
        else:
            print(f"Skipping missing Exodus file: {exodus_path}")


if __name__ == "__main__":
    main()

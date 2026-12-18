"""Extract Riley surface mesh, displacements, nodal strains (xx, yy, xy), and UVs from Exodus."""
from __future__ import annotations

from pathlib import Path
import numpy as np

import riley

BASE_DIR = Path(__file__).resolve().parent
EXODUS_PATH = BASE_DIR / "platehole3d_6mr_1f.e"
OUTPUT_DIR = BASE_DIR / "platehole3d_6mr_1f"

# Riley QUAD8 parametric node coordinates (xi, eta) in canonical order.
_QUAD8_PARA = np.array(
    [
        (-1.0, -1.0),
        (1.0, -1.0),
        (1.0, 1.0),
        (-1.0, 1.0),
        (0.0, -1.0),
        (1.0, 0.0),
        (0.0, 1.0),
        (-1.0, 0.0),
    ],
    dtype=np.float64,
)


def _quad8_dN(xi: float, eta: float) -> tuple[np.ndarray, np.ndarray]:
    """Derivatives (dN/dxi, dN/deta) of the 8-node serendipity quad shape functions."""
    dN_dxi = np.array(
        [
            0.25 * (1.0 - eta) * (2.0 * xi + eta),
            0.25 * (1.0 - eta) * (2.0 * xi - eta),
            0.25 * (1.0 + eta) * (2.0 * xi + eta),
            0.25 * (1.0 + eta) * (2.0 * xi - eta),
            -xi * (1.0 - eta),
            0.5 * (1.0 - eta * eta),
            -xi * (1.0 + eta),
            -0.5 * (1.0 - eta * eta),
        ],
        dtype=np.float64,
    )
    dN_deta = np.array(
        [
            0.25 * (1.0 - xi) * (xi + 2.0 * eta),
            0.25 * (1.0 + xi) * (-xi + 2.0 * eta),
            0.25 * (1.0 + xi) * (xi + 2.0 * eta),
            0.25 * (1.0 - xi) * (-xi + 2.0 * eta),
            -0.5 * (1.0 - xi * xi),
            -eta * (1.0 + xi),
            0.5 * (1.0 - xi * xi),
            -eta * (1.0 - xi),
        ],
        dtype=np.float64,
    )
    return dN_dxi, dN_deta


def compute_quad8_nodal_strains_xy(
    coords: np.ndarray,
    connect: np.ndarray,
    disp_x: np.ndarray,
    disp_y: np.ndarray,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Compute nodal in-plane small strains (xx, yy, xy) on XY-plane QUAD8 faces."""
    num_nodes, num_frames = disp_x.shape
    exx = np.zeros((num_nodes, num_frames), dtype=np.float64)
    eyy = np.zeros((num_nodes, num_frames), dtype=np.float64)
    exy = np.zeros((num_nodes, num_frames), dtype=np.float64)
    counts = np.zeros(num_nodes, dtype=np.float64)

    dN_xi_all = np.zeros((8, 8), dtype=np.float64)
    dN_eta_all = np.zeros((8, 8), dtype=np.float64)
    for loc_i, (xi, eta) in enumerate(_QUAD8_PARA):
        dN_xi_all[loc_i], dN_eta_all[loc_i] = _quad8_dN(float(xi), float(eta))

    # Only include front/back XY-plane faces (where |dz| is negligible across the element).
    z_all = coords[connect, 2]
    is_xy_face = (np.max(z_all, axis=1) - np.min(z_all, axis=1)) < 1e-6
    xy_connect = connect[is_xy_face]

    elem_x = coords[xy_connect, 0]  # (E, 8)
    elem_y = coords[xy_connect, 1]  # (E, 8)
    elem_ux = disp_x[xy_connect]    # (E, 8, T)
    elem_uy = disp_y[xy_connect]    # (E, 8, T)

    for loc_i in range(8):
        dxi = dN_xi_all[loc_i]   # (8,)
        deta = dN_eta_all[loc_i]  # (8,)
        j00 = elem_x @ dxi
        j01 = elem_y @ dxi
        j10 = elem_x @ deta
        j11 = elem_y @ deta
        det = j00 * j11 - j01 * j10
        inv00 = j11 / det
        inv01 = -j01 / det
        inv10 = -j10 / det
        inv11 = j00 / det

        dux_dxi = np.tensordot(elem_ux, dxi, axes=([1], [0]))    # (E, T)
        dux_deta = np.tensordot(elem_ux, deta, axes=([1], [0]))  # (E, T)
        duy_dxi = np.tensordot(elem_uy, dxi, axes=([1], [0]))    # (E, T)
        duy_deta = np.tensordot(elem_uy, deta, axes=([1], [0]))  # (E, T)

        dux_dx = inv00[:, None] * dux_dxi + inv01[:, None] * dux_deta
        dux_dy = inv10[:, None] * dux_dxi + inv11[:, None] * dux_deta
        duy_dx = inv00[:, None] * duy_dxi + inv01[:, None] * duy_deta
        duy_dy = inv10[:, None] * duy_dxi + inv11[:, None] * duy_deta

        nodes = xy_connect[:, loc_i]
        np.add.at(exx, nodes, dux_dx)
        np.add.at(eyy, nodes, duy_dy)
        np.add.at(exy, nodes, 0.5 * (dux_dy + duy_dx))
        np.add.at(counts, nodes, 1.0)

    valid = counts > 0.0
    exx[valid] /= counts[valid, None]
    eyy[valid] /= counts[valid, None]
    exy[valid] /= counts[valid, None]
    return exx, eyy, exy


def extract_surface_from_exodus(exodus_path: Path, output_dir: Path) -> None:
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
            raise ValueError(f"Surface coordinate {key} not found in volume mesh.")
        surface_node_idxs[ii] = coord_to_idx[key]

    disp_x = sim.disp[0][surface_node_idxs]
    disp_y = sim.disp[1][surface_node_idxs]
    disp_z = sim.disp[2][surface_node_idxs]

    strain_xx, strain_yy, strain_xy = compute_quad8_nodal_strains_xy(
        surface.coords, surface.connect, disp_x, disp_y
    )

    uvs = riley.project_uvs_planar_centered(
        surface.coords,
        (2464, 2056),
        0.9,
        riley.EUVProjPlane.XY,
    )

    output_dir.mkdir(parents=True, exist_ok=True)
    print(80 * "-")
    print(f"Extracted Surface Mesh: {surface.elem_type}")
    print(f"Volume coords shape:    {volume.coords.shape}")
    print(f"Volume connect shape:   {volume.connect.shape}")
    print(f"Surface coords shape:   {surface.coords.shape}")
    print(f"Surface connect shape:  {surface.connect.shape}")
    print(f"Displacement shape:     {disp_x.shape}")
    print(f"strain_xx [uε]:         min={strain_xx.min()*1e6:.2f}, max={strain_xx.max()*1e6:.2f}")
    print(f"strain_yy [uε]:         min={strain_yy.min()*1e6:.2f}, max={strain_yy.max()*1e6:.2f}")
    print(f"strain_xy [uε]:         min={strain_xy.min()*1e6:.2f}, max={strain_xy.max()*1e6:.2f}")
    print(80 * "-")

    np.savetxt(output_dir / "coords.csv", surface.coords, delimiter=",")
    np.savetxt(output_dir / "connect.csv", surface.connect, delimiter=",", fmt="%d")
    np.savetxt(output_dir / "field_disp_x.csv", disp_x, delimiter=",")
    np.savetxt(output_dir / "field_disp_y.csv", disp_y, delimiter=",")
    np.savetxt(output_dir / "field_disp_z.csv", disp_z, delimiter=",")
    np.savetxt(output_dir / "field_strain_xx.csv", strain_xx, delimiter=",")
    np.savetxt(output_dir / "field_strain_yy.csv", strain_yy, delimiter=",")
    np.savetxt(output_dir / "field_strain_xy.csv", strain_xy, delimiter=",")
    np.savetxt(output_dir / "uvs.csv", uvs, delimiter=",")
    print(f"Saved CSV datasets to {output_dir}")


def main() -> None:
    extract_surface_from_exodus(EXODUS_PATH, OUTPUT_DIR)


if __name__ == "__main__":
    main()

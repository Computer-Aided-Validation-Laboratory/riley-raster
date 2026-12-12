# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from enum import Enum

import numpy as np

_Z_PARALLEL_TOL = 0.999


def _verify_finite_f64(
    values: object,
    name: str,
    shape: tuple[int, ...] | None = None,
) -> np.ndarray:
    """Verify that an object can be cast to finite contiguous float64 array.

    Parameters
    ----------
    values : object
        Input array-like or sequence of numerical values.
    name : str
        Human-readable identifier for error messages.
    shape : tuple of int, optional
        Expected array shape. If None, any shape is permitted.

    Returns
    -------
    numpy.ndarray
        Contiguous array of dtype `np.float64`.

    Raises
    ------
    ValueError
        If array shape does not match `shape` or contains non-finite values.
    """
    values_out = np.ascontiguousarray(values, dtype=np.float64)

    if shape is not None and values_out.shape != shape:
        raise ValueError(f"{name} must have shape {shape}.")

    finite = np.isfinite(values_out)
    if not np.all(finite):
        raise ValueError(f"{name} must not contain non-finite values.")

    return values_out


def _verify_coords(coords: np.ndarray) -> np.ndarray:
    """Verify that node coordinate array has shape (N, 3) and finite values.

    Parameters
    ----------
    coords : numpy.ndarray
        Array of shape `(N, 3)` and dtype `np.float64`, where `N` is the
        number of nodes and columns represent `(x, y, z)` spatial coordinates.

    Returns
    -------
    numpy.ndarray
        Contiguous array of shape `(N, 3)` and dtype `np.float64`.

    Raises
    ------
    ValueError
        If `coords` is not 2-dimensional with shape `(N, 3)`, is empty,
        or contains non-finite values.
    """
    coords_out = np.ascontiguousarray(coords, dtype=np.float64)

    coords_are_2d = coords_out.ndim == 2
    coords_have_nodes = coords_are_2d and coords_out.shape[0] > 0
    coords_have_xyz = coords_are_2d and coords_out.shape[1] == 3
    if not coords_have_nodes or not coords_have_xyz:
        raise ValueError(
            "coords must have shape (nodes, 3) and not be empty.",
        )

    finite = np.isfinite(coords_out)
    if not np.all(finite):
        raise ValueError("coords must not contain non-finite values.")

    return coords_out


class EUVProjPlane(Enum):
    """Standard Cartesian coordinate projection planes.

    Attributes
    ----------
    XY : EUVProjPlane
        Use X for the horizontal coordinate and Y for the vertical coordinate.
    YZ : EUVProjPlane
        Use Y for the horizontal coordinate and Z for the vertical coordinate.
    XZ : EUVProjPlane
        Use X for the horizontal coordinate and Z for the vertical coordinate.
    """

    XY = "xy"
    YZ = "yz"
    XZ = "xz"


class EUVPlanarProjMode(Enum):
    """Uniform scaling mode for fitting a centered projection to a pixel box.

    ``FIT_X`` and ``FIT_Y`` may extend beyond the box on the other axis.

    Attributes
    ----------
    BEST : EUVPlanarProjMode
        Fit within bounding box preserving aspect ratio (minimum scale).
    FIT_X : EUVPlanarProjMode
        Scale coordinates to fill horizontal span of the bounding box.
    FIT_Y : EUVPlanarProjMode
        Scale coordinates to fill vertical span of the bounding box.
    """

    BEST = "best"
    FIT_X = "fit_x"
    FIT_Y = "fit_y"


@dataclass(slots=True)
class UVProjPlane:
    """Custom plane for orthogonally projecting 3D points to texture space.

    Attributes
    ----------
    normal : numpy.ndarray
        Nonzero XYZ normal of shape ``(3,)``; it need not be a unit vector.
    origin : numpy.ndarray
        XYZ point of shape ``(3,)`` from which in-plane coordinates are measured.
    """

    normal: np.ndarray
    origin: np.ndarray


@dataclass(slots=True)
class UVProjAxes:
    """Origin and in-plane unit vectors of a 3D projection frame.

    All arrays have shape ``(3,)`` and dtype ``np.float64``, in XYZ order.

    Attributes
    ----------
    origin : numpy.ndarray
        Point from which in-plane coordinates are measured.
    u_axis : numpy.ndarray
        Direction of increasing U in the projection plane.
    v_axis : numpy.ndarray
        Direction of increasing V in the projection plane.
    """

    origin: np.ndarray
    u_axis: np.ndarray
    v_axis: np.ndarray


@dataclass(frozen=True, slots=True)
class UVProjBounds2D:
    """Bounds of projected points in plane coordinates, before UV scaling.

    Attributes
    ----------
    x_min : float
        Minimum projected horizontal coordinate.
    x_max : float
        Maximum projected horizontal coordinate.
    y_min : float
        Minimum projected vertical coordinate.
    y_max : float
        Maximum projected vertical coordinate.
    """

    x_min: float
    x_max: float
    y_min: float
    y_max: float


@dataclass(frozen=True, slots=True)
class UVPixelBBox:
    """Target bounds in pixel coordinates, not normalized UV coordinates.

    Fractional bounds are allowed. Each upper bound must exceed its lower
    bound. The full texture spans ``0`` to ``width - 1`` and ``height - 1``
    on the respective axes.

    Attributes
    ----------
    x_lower : float
        Lower horizontal pixel boundary.
    y_lower : float
        Lower vertical pixel boundary.
    x_upper : float
        Upper horizontal pixel boundary.
    y_upper : float
        Upper vertical pixel boundary.
    """

    x_lower: float
    y_lower: float
    x_upper: float
    y_upper: float


#: A standard or custom plane, or ``(normal, origin)`` as two XYZ arrays
#: of shape ``(3,)``.
UVProjPlaneLike = EUVProjPlane | UVProjPlane | tuple[
    np.ndarray, np.ndarray
]

#: A pixel box or a sequence/array of shape ``(4,)`` in
#: ``(x_lower, y_lower, x_upper, y_upper)`` order.
UVPixelBBoxLike = (
    UVPixelBBox
    | tuple[float, float, float, float]
    | Sequence[float]
    | np.ndarray
)


def _verify_texture_size(
    texture_size: tuple[int, int] | tuple[float, float],
) -> tuple[float, float]:
    """Verify that texture dimensions are valid and return them as float64.

    Parameters
    ----------
    texture_size : tuple of (int, int) or tuple of (float, float)
        Dimensions `(width, height)` of the target texture map in pixels.

    Returns
    -------
    tuple of float
        Validated dimensions `(width, height)`.

    Raises
    ------
    ValueError
        If dimensions are not 2-element, are non-finite, or < 2 pixels.
    """
    texture = _verify_finite_f64(texture_size, "texture_size", (2,))

    if np.any(texture < 2.0):
        raise ValueError("Texture width and height must both be at least 2.")

    return float(texture[0]), float(texture[1])


def _project_coords(
    coords: np.ndarray,
    proj_plane: UVProjPlaneLike,
) -> np.ndarray:
    """Project 3D nodal coordinates onto a 2D planar coordinate frame.

    Parameters
    ----------
    coords : numpy.ndarray
        Array of shape `(N, 3)` and dtype `np.float64` of node coordinates
        `(x, y, z)`.
    proj_plane : EUVProjPlane, UVProjPlane, or tuple
        Projection surface definition.

    Returns
    -------
    numpy.ndarray
        Array of shape `(N, 2)` and dtype `np.float64`, where `N` is the
        number of nodes and columns represent projected `(u, v)` coordinates.

    Raises
    ------
    ValueError
        If the projection plane specification is invalid or degenerate.
    """
    if proj_plane is EUVProjPlane.XY:
        return coords[:, :2]

    if proj_plane is EUVProjPlane.YZ:
        return coords[:, 1:3]

    if proj_plane is EUVProjPlane.XZ:
        return coords[:, (0, 2)]

    if isinstance(proj_plane, EUVProjPlane):
        raise ValueError(f"Unsupported projection plane: {proj_plane}.")

    if isinstance(proj_plane, UVProjPlane):
        normal_in = proj_plane.normal
        origin_in = proj_plane.origin
    else:
        try:
            normal_in, origin_in = proj_plane
        except (TypeError, ValueError) as error:
            raise ValueError(
                "A custom projection plane must be (normal, origin).",
            ) from error

    normal = _verify_finite_f64(normal_in, "Projection normal", (3,))
    origin = _verify_finite_f64(origin_in, "Projection origin", (3,))
    normal_norm = np.linalg.norm(normal)

    if normal_norm == 0.0:
        raise ValueError("Projection normal must be nonzero.")

    normal = normal / normal_norm

    if abs(normal[2]) < _Z_PARALLEL_TOL:
        u_axis = np.cross(np.array((0.0, 0.0, 1.0)), normal)
    else:
        u_axis = np.cross(normal, np.array((0.0, 1.0, 0.0)))

    u_axis /= np.linalg.norm(u_axis)
    v_axis = np.cross(normal, u_axis)
    v_axis /= np.linalg.norm(v_axis)

    difference = coords - origin
    return np.column_stack(
        (difference @ u_axis, difference @ v_axis),
    )


def _calc_proj_bounds(
    projected: np.ndarray,
) -> UVProjBounds2D:
    """Compute 2D bounding extents for projected node coordinates.

    Parameters
    ----------
    projected : numpy.ndarray
        Array of shape `(N, 2)` and dtype `np.float64` of projected node
        coordinates `(u, v)`.

    Returns
    -------
    UVProjBounds2D
        Computed 2D extents `(x_min, x_max, y_min, y_max)`.

    Raises
    ------
    ValueError
        If projected coordinates span zero area in the projection plane.
    """
    minimum = np.min(projected, axis=0)
    maximum = np.max(projected, axis=0)
    extent = maximum - minimum

    if np.any(extent <= 0.0):
        raise ValueError("Projected mesh has zero area in the chosen plane.")

    return UVProjBounds2D(
        x_min=float(minimum[0]),
        x_max=float(maximum[0]),
        y_min=float(minimum[1]),
        y_max=float(maximum[1]),
    )


def _calc_uvs_from_proj(
    projected: np.ndarray,
    bounds: UVProjBounds2D,
    texture_size: tuple[float, float],
    px_bbox: UVPixelBBox,
    mode: EUVPlanarProjMode,
) -> np.ndarray:
    """Map projected coordinates into normalized [0, 1] texture space.

    Parameters
    ----------
    projected : numpy.ndarray
        Array of shape `(N, 2)` and dtype `np.float64` of projected node
        coordinates `(u, v)`.
    bounds : UVProjBounds2D
        Precomputed 2D bounding extents of `projected`.
    texture_size : tuple of float
        Target texture dimensions `(width, height)` in pixels.
    px_bbox : UVPixelBBox
        Target pixel bounding box region on the texture.
    mode : EUVPlanarProjMode
        Aspect ratio and scaling fitting policy.

    Returns
    -------
    numpy.ndarray
        Array of shape `(N, 2)` and dtype `np.float64`, where `N` is the
        number of nodes and columns represent normalized `(u, v)` coordinates
        in `[0.0, 1.0]`.

    Raises
    ------
    ValueError
        If `mode` is an unsupported projection mode member.
    """
    scale_x = (
        (px_bbox.x_upper - px_bbox.x_lower) / (bounds.x_max - bounds.x_min)
    )
    scale_y = (
        (px_bbox.y_upper - px_bbox.y_lower) / (bounds.y_max - bounds.y_min)
    )

    if mode is EUVPlanarProjMode.FIT_X:
        scale = scale_x
    elif mode is EUVPlanarProjMode.FIT_Y:
        scale = scale_y
    elif mode is EUVPlanarProjMode.BEST:
        scale = min(scale_x, scale_y)
    else:
        raise ValueError(f"Unsupported planar projection mode: {mode}.")

    pixel_center = 0.5 * np.array(
        (px_bbox.x_lower + px_bbox.x_upper, px_bbox.y_lower + px_bbox.y_upper),
    )

    mesh_center = 0.5 * np.array(
        (bounds.x_min + bounds.x_max, bounds.y_min + bounds.y_max),
    )

    pixels = pixel_center + (projected - mesh_center) * scale
    texture_width, texture_height = texture_size

    uvs = np.empty((projected.shape[0], 2), dtype=np.float64)
    uvs[:, 0] = pixels[:, 0] / (texture_width - 1.0)
    uvs[:, 1] = 1.0 - pixels[:, 1] / (texture_height - 1.0)

    return uvs


def project_uvs_planar_bbox(
    coords: np.ndarray,
    texture_size: tuple[int, int] | tuple[float, float],
    px_bbox: UVPixelBBoxLike,
    proj_plane: UVProjPlaneLike,
    mode: EUVPlanarProjMode = EUVPlanarProjMode.BEST,
) -> np.ndarray:
    """Project 3D nodal coordinates to UVs fitted to a pixel bounding box.

    Parameters
    ----------
    coords : numpy.ndarray
        Array of shape `(N, 3)` and dtype `np.float64`, where `N` is the
        number of nodes and columns represent `(x, y, z)` spatial coordinates.
    texture_size : tuple of (int, int) or tuple of (float, float)
        Dimensions `(width, height)` of the target texture in pixels.
    px_bbox : UVPixelBBox or ``array-like``
        Target bounds in pixel coordinates. Pass a box or a sequence or array
        of shape ``(4,)`` in ``(x_lower, y_lower, x_upper, y_upper)`` order.
    proj_plane : UVProjPlaneLike
        Standard or custom plane, or ``(normal, origin)`` as two XYZ
        arrays of shape ``(3,)``.
    mode : EUVPlanarProjMode, default=EUVPlanarProjMode.BEST
        Policy for fitting projected coordinates to the bounding box.

    Returns
    -------
    numpy.ndarray
        Array of shape ``(N, 2)`` and dtype ``np.float64``, one normalized
        ``(u, v)`` pair per node. Coordinates can fall outside ``[0, 1]``
        if the fitted projection extends beyond the texture.

    Raises
    ------
    TypeError or ValueError
        If inputs are invalid, non-finite, out of range, or degenerate.
    """
    coords_in = _verify_coords(coords)
    texture_size_in = _verify_texture_size(texture_size)

    if not isinstance(mode, EUVPlanarProjMode):
        raise ValueError(f"Unsupported planar projection mode: {mode}.")

    if isinstance(px_bbox, UVPixelBBox):
        px_x_lower = float(px_bbox.x_lower)
        px_y_lower = float(px_bbox.y_lower)
        px_x_upper = float(px_bbox.x_upper)
        px_y_upper = float(px_bbox.y_upper)
        bounds = (px_x_lower, px_y_lower, px_x_upper, px_y_upper)
        _ = _verify_finite_f64(bounds, "px_bbox", (4,))
    else:
        px_bounds = _verify_finite_f64(px_bbox, "px_bbox", (4,))
        px_x_lower = float(px_bounds[0])
        px_y_lower = float(px_bounds[1])
        px_x_upper = float(px_bounds[2])
        px_y_upper = float(px_bounds[3])

    if px_x_upper <= px_x_lower or px_y_upper <= px_y_lower:
        raise ValueError("px_bbox upper bounds must exceed lower bounds.")

    bbox = UVPixelBBox(
        x_lower=px_x_lower,
        y_lower=px_y_lower,
        x_upper=px_x_upper,
        y_upper=px_y_upper,
    )

    projected = _project_coords(coords_in, proj_plane)
    bounds_2d = _calc_proj_bounds(projected)

    return _calc_uvs_from_proj(
        projected, bounds_2d, texture_size_in, bbox, mode,
    )


def project_uvs_planar_centered(
    coords: np.ndarray,
    texture_size: tuple[int, int] | tuple[float, float],
    uv_span_max: float = 1.0,
    proj_plane: UVProjPlaneLike = EUVProjPlane.XY,
) -> np.ndarray:
    """Project 3D nodal coordinates to UVs centered in the texture map.

    Parameters
    ----------
    coords : numpy.ndarray
        Array of shape `(N, 3)` and dtype `np.float64`, where `N` is the
        number of nodes and columns represent `(x, y, z)` spatial coordinates.
    texture_size : tuple of (int, int) or tuple of (float, float)
        Dimensions `(width, height)` of the target texture in pixels.
    uv_span_max : float, default=1.0
        Maximum normalized span on either axis, in ``(0, 1]``. The fit
        preserves aspect ratio in pixel space using the spans between the
        first and last pixel centres.
    proj_plane : UVProjPlaneLike, default=EUVProjPlane.XY
        Standard or custom plane, or ``(normal, origin)`` as two XYZ
        arrays of shape ``(3,)``.

    Returns
    -------
    numpy.ndarray
        Array of shape ``(N, 2)`` and dtype ``np.float64``, one normalized
        ``(u, v)`` pair per node.

    Raises
    ------
    TypeError or ValueError
        If inputs are invalid, non-finite, out of range, or degenerate.
    """
    coords_in = _verify_coords(coords)
    texture_width, texture_height = _verify_texture_size(texture_size)

    if not np.isfinite(uv_span_max) or not 0.0 < uv_span_max <= 1.0:
        raise ValueError(
            "uv_span_max must be finite and in the interval (0, 1].",
        )

    projected = _project_coords(coords_in, proj_plane)
    bounds = _calc_proj_bounds(projected)
    proj_min = np.array((bounds.x_min, bounds.y_min))
    proj_extent = np.array((bounds.x_max, bounds.y_max)) - proj_min
    uv_extent = proj_extent / (texture_width - 1.0, texture_height - 1.0)
    u_span, v_span = (uv_extent / np.max(uv_extent)) * float(uv_span_max)

    # Normalize before centering so the projected endpoints map to exactly
    # -0.5 and 0.5, without rounding a midpoint in mesh or pixel coordinates.
    offsets = (projected - proj_min) / proj_extent - 0.5
    return 0.5 + offsets * (u_span, -v_span)


def project_uvs_cylinder(
    coords: np.ndarray,
    texture_size: tuple[int, int] | tuple[float, float],
    *,
    axis: Sequence[float] | np.ndarray = (0.0, 1.0, 0.0),
    origin: Sequence[float] | np.ndarray = (0.0, 0.0, 0.0),
    seam_direction: Sequence[float] | np.ndarray = (0.0, 0.0, -1.0),
    uv_span_max: float = 0.9,
) -> np.ndarray:
    """Project 3D nodal coordinates onto cylindrical UVs with end-cap continuation.

    Unwraps the cylindrical surface around ``axis`` with the azimuthal wrap seam
    placed along ``seam_direction`` (so the opposite front direction maps to
    ``u = 0.5``). Nodes on the top/bottom end caps (at the axial extrema with
    smaller radius) continue smoothly in ``v`` by their inward radial distance
    from the rim, preserving aspect ratio in texture-pixel space without
    splitting shared surface nodes.
    """
    coords_in = _verify_coords(coords)
    texture_width, texture_height = _verify_texture_size(texture_size)

    if not np.isfinite(uv_span_max) or not 0.0 < uv_span_max <= 1.0:
        raise ValueError(
            "uv_span_max must be finite and in the interval (0, 1].",
        )

    axis_vec = _verify_finite_f64(axis, "axis", (3,))
    axis_norm = float(np.linalg.norm(axis_vec))
    if axis_norm <= 0.0:
        raise ValueError("axis must be a non-zero 3D vector.")
    axis_hat = axis_vec / axis_norm

    origin_vec = _verify_finite_f64(origin, "origin", (3,))
    seam_vec = _verify_finite_f64(seam_direction, "seam_direction", (3,))
    seam_proj = seam_vec - float(np.dot(seam_vec, axis_hat)) * axis_hat
    seam_norm = float(np.linalg.norm(seam_proj))
    if seam_norm <= 0.0:
        raise ValueError("seam_direction must not be parallel to axis.")
    seam_hat = seam_proj / seam_norm
    front_hat = -seam_hat
    right_hat = np.cross(seam_hat, axis_hat)

    rel = coords_in - origin_vec
    axial = rel @ axis_hat
    front = rel @ front_hat
    right = rel @ right_hat
    radial = np.hypot(front, right)

    max_radius = float(np.max(radial))
    if max_radius <= 0.0:
        raise ValueError("Cylinder coordinates must have a positive radial extent.")

    axial_min = float(np.min(axial))
    axial_max = float(np.max(axial))
    axial_span = axial_max - axial_min
    if axial_span <= 0.0:
        raise ValueError("Cylinder coordinates must have a positive axial extent.")

    theta = np.arctan2(right, front)
    # Place any exact axis-center nodes at u = 0.5 (theta = 0).
    theta = np.where(radial > 1e-12 * max_radius, theta, 0.0)

    # Continue end-cap nodes smoothly past the wall axial bounds by (R - r).
    cap_tol = 1e-6 * axial_span
    s_u = max_radius * theta
    s_v = axial.copy()
    top_cap = axial >= axial_max - cap_tol
    bot_cap = axial <= axial_min + cap_tol
    s_v = np.where(top_cap, axial_max + (max_radius - radial), s_v)
    s_v = np.where(bot_cap, axial_min - (max_radius - radial), s_v)

    u_span_phys = 2.0 * np.pi * max_radius
    v_min = float(np.min(s_v))
    v_max = float(np.max(s_v))
    v_span_phys = v_max - v_min

    uv_extent = np.array(
        (u_span_phys / (texture_width - 1.0), v_span_phys / (texture_height - 1.0)),
        dtype=np.float64,
    )
    u_span, v_span = (uv_extent / float(np.max(uv_extent))) * float(uv_span_max)

    u_norm = s_u / u_span_phys
    v_norm = (s_v - 0.5 * (v_min + v_max)) / v_span_phys

    uvs = np.empty((coords_in.shape[0], 2), dtype=np.float64)
    uvs[:, 0] = 0.5 + u_norm * u_span
    uvs[:, 1] = 0.5 - v_norm * v_span
    return uvs


def split_mesh_cylinder_uvs(
    coords: np.ndarray,
    connect: np.ndarray,
    texture_size: tuple[int, int] | tuple[float, float],
    *,
    axis: Sequence[float] | np.ndarray = (0.0, 1.0, 0.0),
    origin: Sequence[float] | np.ndarray = (0.0, 0.0, 0.0),
    seam_direction: Sequence[float] | np.ndarray = (0.0, 0.0, -1.0),
    uv_span_max: float = 0.9,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Split cylinder wall and end-cap faces to assign distortion-free UVs.

    Wall elements receive cylindrical UVs with the seam along ``seam_direction``.
    Top and bottom cap elements receive axis-aligned planar UVs at the same
    physical meters-per-texture-pixel scale as the cylindrical wall, avoiding
    any UV stretching or seam artifacts across the end caps.

    Returns ``(new_coords, new_connect, uvs, orig_node_idxs)`` where
    ``orig_node_idxs`` maps each new node back to its index in ``coords`` for
    remapping nodal fields such as displacements.
    """
    coords_in = _verify_coords(coords)
    connect_in = np.asarray(connect, dtype=np.int64)
    if connect_in.ndim != 2 or connect_in.shape[0] == 0:
        raise ValueError("connect must be a non-empty 2D integer array.")
    texture_width, texture_height = _verify_texture_size(texture_size)
    if not np.isfinite(uv_span_max) or not 0.0 < uv_span_max <= 1.0:
        raise ValueError("uv_span_max must be finite and in the interval (0, 1].")

    axis_vec = _verify_finite_f64(axis, "axis", (3,))
    axis_norm = float(np.linalg.norm(axis_vec))
    if axis_norm <= 0.0:
        raise ValueError("axis must be a non-zero 3D vector.")
    axis_hat = axis_vec / axis_norm

    origin_vec = _verify_finite_f64(origin, "origin", (3,))
    seam_vec = _verify_finite_f64(seam_direction, "seam_direction", (3,))
    seam_proj = seam_vec - float(np.dot(seam_vec, axis_hat)) * axis_hat
    seam_norm = float(np.linalg.norm(seam_proj))
    if seam_norm <= 0.0:
        raise ValueError("seam_direction must not be parallel to axis.")
    seam_hat = seam_proj / seam_norm
    front_hat = -seam_hat
    right_hat = np.cross(seam_hat, axis_hat)

    rel = coords_in - origin_vec
    axial = rel @ axis_hat
    front = rel @ front_hat
    right = rel @ right_hat
    radial = np.hypot(front, right)

    max_radius = float(np.max(radial))
    axial_min = float(np.min(axial))
    axial_max = float(np.max(axial))
    axial_span = axial_max - axial_min
    if max_radius <= 0.0 or axial_span <= 0.0:
        raise ValueError("Cylinder coordinates must have positive radial and axial extent.")

    cap_tol = 1e-5 * axial_span
    elem_axial = axial[connect_in]
    is_top = np.all(elem_axial >= axial_max - cap_tol, axis=1)
    is_bot = np.all(elem_axial <= axial_min + cap_tol, axis=1)
    is_wall = ~(is_top | is_bot)

    # Common physical meters-per-texture-pixel scale matching the unwrapped wall.
    wall_u_phys = 2.0 * np.pi * max_radius
    wall_v_phys = axial_span
    px_per_m = min(
        uv_span_max * (texture_width - 1.0) / wall_u_phys,
        uv_span_max * (texture_height - 1.0) / wall_v_phys,
    )
    du_per_m = px_per_m / (texture_width - 1.0)
    dv_per_m = px_per_m / (texture_height - 1.0)

    new_coords_parts: list[np.ndarray] = []
    new_uvs_parts: list[np.ndarray] = []
    orig_idx_parts: list[np.ndarray] = []
    new_connect = np.empty_like(connect_in)
    node_offset = 0

    for mask, kind in ((is_wall, "wall"), (is_top, "top"), (is_bot, "bot")):
        elem_idxs = np.flatnonzero(mask)
        if elem_idxs.size == 0:
            continue
        sub_conn = connect_in[elem_idxs]
        unique_orig, inverse = np.unique(sub_conn, return_inverse=True)
        new_connect[elem_idxs] = inverse.reshape(sub_conn.shape) + node_offset

        sub_coords = coords_in[unique_orig]
        sub_rel = sub_coords - origin_vec
        sub_axial = sub_rel @ axis_hat
        sub_front = sub_rel @ front_hat
        sub_right = sub_rel @ right_hat

        sub_uvs = np.empty((unique_orig.shape[0], 2), dtype=np.float64)
        if kind == "wall":
            theta = np.arctan2(sub_right, sub_front)
            sub_uvs[:, 0] = 0.5 + (max_radius * theta) * du_per_m
            sub_uvs[:, 1] = 0.5 - (sub_axial - 0.5 * (axial_min + axial_max)) * dv_per_m
        else:
            # Axis-aligned planar projection onto (right_hat, front_hat) centered at (0.5, 0.5).
            sub_uvs[:, 0] = 0.5 + sub_right * du_per_m
            sub_uvs[:, 1] = 0.5 + sub_front * dv_per_m

        new_coords_parts.append(sub_coords)
        new_uvs_parts.append(sub_uvs)
        orig_idx_parts.append(unique_orig)
        node_offset += unique_orig.shape[0]

    return (
        np.concatenate(new_coords_parts, axis=0),
        new_connect,
        np.concatenate(new_uvs_parts, axis=0),
        np.concatenate(orig_idx_parts, axis=0),
    )


__all__ = [
    "EUVPlanarProjMode",
    "EUVProjPlane",
    "UVPixelBBox",
    "UVProjAxes",
    "UVProjBounds2D",
    "UVProjPlane",
    "project_uvs_cylinder",
    "project_uvs_planar_bbox",
    "project_uvs_planar_centered",
    "split_mesh_cylinder_uvs",
]

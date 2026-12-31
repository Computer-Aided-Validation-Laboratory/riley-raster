# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------

from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import Path

import numpy as np
import numpy.typing as npt

from riley.types import (
    FunctionShader,
    FunctionMultiShader,
    MeshShaderSet,
    ShaderPipe,
    ShaderSource,
    Mesh,
    MeshType,
    NormalType,
    NodalShader,
    RileyShader,
    SpeckleShader,
    TextureShader,
)
from riley.python.meshconst import (
    ELEM_FAMILY_MAP,
    ELEM_ORDER_MAP,
    RILEY_MESH_ELEM_TYPE_MAP,
    RILEY_VOL_SURF_TYPE_MAP,
)
from riley.python.meshconv import (
    ConnectConvention,
    EElemType,
    MeshError,
    MeshGeometry,
    _extract_surface_with_node_idxs,
    _reduce_elem_order_with_node_idxs,
    _triangulate_with_node_idxs,
    convert_mesh,
)


@dataclass(frozen=True, slots=True)
class MeshConversion:
    """Renderer-ready surface geometry and its mapping to the source nodes.

    Attributes
    ----------
    mesh_type : MeshType
        Riley mesh type for which the geometry was prepared.
    geometry : MeshGeometry
        Canonical, renderer-compatible surface geometry.
    source_node_indices : numpy.ndarray
        Array of shape ``(K,)`` and dtype ``np.uintp``, where ``K`` is the
        converted node count. Entry ``i`` is the zero-based source node
        index for row ``i`` of ``geometry.coords``.
    source_node_count : int
        Number of nodes in the source coordinate array.
    """

    mesh_type: MeshType
    geometry: MeshGeometry
    source_node_indices: np.ndarray
    source_node_count: int

def load_csv(
    path: str | Path,
    dtype: npt.DTypeLike = np.float64,
    skip_rows: int = 0,
) -> np.ndarray:
    """Load a 2D numerical table from a comma-separated CSV file.

    Parameters
    ----------
    path : str or pathlib.Path
        Path to the CSV file on disk.
    dtype : numpy.typing.DTypeLike, default=np.float64
        Target NumPy data type for the parsed array.
    skip_rows : int, default=0
        Number of initial header rows to skip.

    Returns
    -------
    numpy.ndarray
        Contiguous array of shape `(R, C)` matching `dtype`, where `R` is
        the number of rows and `C` is the number of columns.

    Raises
    ------
    ValueError
        If `skip_rows < 0`, or the table contains non-finite values or
        values incompatible with `dtype`.
    """
    if skip_rows < 0:
        raise ValueError("skip_rows must be non-negative.")

    dtype_out = np.dtype(dtype)

    if np.issubdtype(dtype_out, np.integer):
        array = np.loadtxt(
            path, delimiter=",", dtype=np.float64, ndmin=2,
            skiprows=skip_rows,
        )

        if not np.all(np.isfinite(array)) or not np.all(
            array == array.astype(dtype_out)
        ):
            raise ValueError(
                f"CSV table '{path}' contains non-integer values."
            )

        return np.ascontiguousarray(array.astype(dtype_out))

    array = np.loadtxt(
        path, delimiter=",", dtype=dtype_out, ndmin=2, skiprows=skip_rows,
    )

    if np.issubdtype(dtype_out, np.floating) and not np.all(
        np.isfinite(array)
    ):
        raise ValueError(f"CSV table '{path}' contains non-finite values.")

    return np.ascontiguousarray(array)


def _prepare_component(
    values: np.ndarray,
    nodes_num: int,
    name: str,
) -> np.ndarray:
    """Validate and format a nodal vector field component across timesteps.

    Parameters
    ----------
    values : numpy.ndarray
        Array of shape `(N,)` or `(N, T)` with floating dtype, where `N` is
        the number of nodes and `T` is the number of time frames.
    nodes_num : int
        Expected node count `N`.
    name : str
        Field name identifier for error reporting.

    Returns
    -------
    numpy.ndarray
        Contiguous array of shape `(N, T)` and dtype `np.float64`.

    Raises
    ------
    TypeError
        If `values` does not have a floating-point dtype.
    ValueError
        If array shape does not match `(N, T)` or contains non-finite values.
    """
    array = np.asarray(values)

    if array.ndim == 1:
        array = array[:, None]

    if array.ndim != 2 or array.shape[0] != nodes_num:
        raise ValueError(f"{name} must have shape (nodes, time).")

    if not np.issubdtype(array.dtype, np.floating):
        raise TypeError(f"{name} must have a floating-point dtype.")

    if not np.all(np.isfinite(array)):
        raise ValueError(f"{name} must contain only finite values.")

    return np.ascontiguousarray(array, dtype=np.float64)


def _prepare_disp(
    disp: tuple[np.ndarray, np.ndarray, np.ndarray] | None,
    nodes_num: int,
    source_node_idxs: np.ndarray,
) -> np.ndarray | None:
    """Format and reorder displacement components into time-major array.

    Parameters
    ----------
    disp : tuple of numpy.ndarray or None
        Tuple `(disp_x, disp_y, disp_z)` where each component has shape
        `(N,)` or `(N, T)` and floating dtype.
    nodes_num : int
        Expected original node count `N`.
    source_node_idxs : numpy.ndarray
        Array of shape `(K,)` and dtype `np.uintp` indexing retained nodes.

    Returns
    -------
    numpy.ndarray or None
        Time-major displacement array of shape `(T, K, 3)` and dtype
        `np.float64`, where `T` is time frames, `K` is retained nodes,
        and dimension 2 represents `(dx, dy, dz)`. Returns None if `disp`
        is None.

    Raises
    ------
    TypeError or ValueError
        If `disp` structure, component shapes, or values are invalid.
    """
    if disp is None:
        return None

    if not isinstance(disp, tuple) or len(disp) != 3:
        raise TypeError("disp must be a tuple of (disp_x, disp_y, disp_z).")

    components_out = []
    for value, axis in zip(disp, "xyz", strict=True):
        component = _prepare_component(value, nodes_num, f"disp_{axis}")
        components_out.append(component)

    components = tuple(components_out)

    for item in components[1:]:
        if item.shape != components[0].shape:
            raise ValueError("Displacement components must have equal shapes.")

    stacked = np.stack(components, axis=2)

    return np.ascontiguousarray(
        stacked[source_node_idxs].transpose(1, 0, 2)
    )


def _prepare_uvs(
    values: np.ndarray,
    nodes_num: int,
    source_node_idxs: np.ndarray,
) -> np.ndarray:
    """Validate UV coordinates and subset them for retained nodes.

    Parameters
    ----------
    values : numpy.ndarray
        Array of shape `(N, 2)` and floating dtype, where `N` is the number
        of nodes and columns represent normalized UV coordinates `(u, v)`.
    nodes_num : int
        Expected node count `N`.
    source_node_idxs : numpy.ndarray
        Array of shape `(K,)` and dtype `np.uintp` indexing retained nodes.

    Returns
    -------
    numpy.ndarray
        Contiguous array of shape `(K, 2)` and dtype `np.float64`.

    Raises
    ------
    TypeError or ValueError
        If array shape is not `(N, 2)` or contains non-finite values.
    """
    array = np.asarray(values)

    if array.shape != (nodes_num, 2):
        raise ValueError(f"uvs must have shape ({nodes_num}, 2).")

    if not np.issubdtype(array.dtype, np.floating):
        raise TypeError("uvs must have a floating-point dtype.")

    if not np.all(np.isfinite(array)):
        raise ValueError("uvs must contain only finite values.")

    return np.ascontiguousarray(array[source_node_idxs], dtype=np.float64)


def _prepare_shader(
    shader: RileyShader,
    nodes_num: int,
    source_node_idxs: np.ndarray,
) -> RileyShader:
    """Subset shader attributes and format field data for retained nodes.

    Parameters
    ----------
    shaders : MeshShaderSet
        Input texture, nodal, or function shader.
    nodes_num : int
        Expected original node count `N`.
    source_node_idxs : numpy.ndarray
        Array of shape `(K,)` and dtype `np.uintp` indexing retained nodes.

    Returns
    -------
    RileyShader
        Configured shader targeting the retained surface nodes.

    Raises
    ------
    TypeError or ValueError
        If shader properties or field array shapes/dtypes are invalid.
    """
    match shader:
        case TextureShader():
            texture = np.asarray(shader.texture)

            valid_dtype = texture.dtype in (
                np.dtype(np.uint8), np.dtype(np.uint16),
                np.dtype(np.float32), np.dtype(np.float64),
            )

            valid_shape = texture.ndim == 3 and 1 <= texture.shape[0] <= 8

            if not valid_shape or not valid_dtype:
                raise ValueError(
                    "texture must be a supported dtype with one to eight channels."
                )

            if np.issubdtype(texture.dtype, np.floating):
                if not np.all(np.isfinite(texture)):
                    raise ValueError(
                        "floating texture must contain finite values."
                    )
                texture = np.ascontiguousarray(texture, dtype=np.float64)

            uvs = _prepare_uvs(shader.uvs, nodes_num, source_node_idxs)

            return TextureShader(
                uvs=uvs,
                texture=np.ascontiguousarray(texture),
                sample=shader.sample,
                sample_mode=shader.sample_mode,
                bits=shader.bits,
                output_gain=shader.output_gain,
                output_offset=shader.output_offset,
                scaling_type=shader.scaling_type,
                scaling_min=shader.scaling_min,
                scaling_max=shader.scaling_max,
            )

        case SpeckleShader():
            return replace(
                shader, uvs=_prepare_uvs(shader.uvs, nodes_num, source_node_idxs),
            )

        case NodalShader():
            values = np.asarray(shader.field)

            if values.ndim == 2:
                values = values[:, :, None]

            if values.ndim != 3 or values.shape[0] != nodes_num:
                raise ValueError(
                    "nodal field must have shape (nodes, time[, fields])."
                )

            if not 1 <= values.shape[2] <= 8:
                raise ValueError(
                    "nodal field must contain between one and eight fields."
                )

            if not np.issubdtype(values.dtype, np.floating):
                raise TypeError("nodal field must have a floating-point dtype.")

            if not np.all(np.isfinite(values)):
                raise ValueError("nodal field must contain only finite values.")

            # Riley expects field data to be time-major so we convert:
            # (nodes, time, fields) → (time, nodes, fields)
            field_out = np.ascontiguousarray(
                values[source_node_idxs].transpose(1, 0, 2), dtype=np.float64,
            )

            return NodalShader(
                field=field_out,
                bits=shader.bits,
                output_gain=shader.output_gain,
                output_offset=shader.output_offset,
                scaling_type=shader.scaling_type,
                scaling_min=shader.scaling_min,
                scaling_max=shader.scaling_max,
                scale_over=shader.scale_over,
            )

        case FunctionMultiShader():
            uvs_out = None
            if shader.uvs is not None:
                uvs_out = _prepare_uvs(shader.uvs, nodes_num, source_node_idxs)
            return FunctionMultiShader(
                channels=tuple(shader.channels),
                coord_mode=shader.coord_mode,
                uvs=uvs_out,
            )

        case FunctionShader():

            if shader.channels not in (1, 3):
                raise ValueError(
                    "FunctionShader.channels must be one or three."
                )

            uvs_out = None
            if shader.uvs is not None:
                uvs_out = _prepare_uvs(
                    shader.uvs, nodes_num, source_node_idxs
                )

            return FunctionShader(
                builtin=shader.builtin,
                coord_mode=shader.coord_mode,
                params=shader.params,
                uvs=uvs_out,
                channels=shader.channels,
                bits=shader.bits,
                output_gain=shader.output_gain,
                output_offset=shader.output_offset,
                scaling_type=shader.scaling_type,
                scaling_min=shader.scaling_min,
                scaling_max=shader.scaling_max,
            )

        case _:
            raise TypeError("shader must be a Riley shader object.")


def remap_nodal_data(
    conversion: MeshConversion,
    values: np.ndarray,
    *,
    node_axis: int = 0,
) -> np.ndarray:
    """Remap source nodal data onto converted mesh nodes.

    Parameters
    ----------
    conversion : MeshConversion
        Mapping from converted nodes to source nodes.
    values : numpy.ndarray
        Data with ``conversion.source_node_count`` entries along ``node_axis``.
        All other axes are preserved.
    node_axis : int, default=0
        Axis indexed by source node, with negative indices allowed.

    Returns
    -------
    numpy.ndarray
        C-contiguous array of the same dtype as ``values``. The node
        axis is in converted node order and has length ``K``, the
        converted node count.
    """
    if not isinstance(conversion, MeshConversion):
        raise TypeError("conversion must be a MeshConversion.")

    array = np.asarray(values)
    if array.ndim == 0:
        raise ValueError("values must have at least one dimension.")

    axis = node_axis
    if axis < 0:
        axis += array.ndim
    if axis < 0 or axis >= array.ndim:
        raise ValueError("node_axis is outside the values dimensions.")
    if array.shape[axis] != conversion.source_node_count:
        raise ValueError(
            "Nodal data axis length must match the source node count."
        )

    return np.ascontiguousarray(
        np.take(array, conversion.source_node_indices, axis=axis)
    )


def convert_mesh_for_render(
    convention: ConnectConvention,
    mesh_type: MeshType,
    coords: np.ndarray,
    connect: np.ndarray,
) -> MeshConversion:
    """Convert raw geometry for a Riley renderer and retain node provenance.

    Parameters
    ----------
    convention : ConnectConvention
        Source connectivity orientation, index base, and node order.
    mesh_type : MeshType
        Target renderer mesh type.
    coords : numpy.ndarray
        Floating-point array of shape ``(N, 3)``, one ``(x, y, z)`` row
        per source node.
    connect : numpy.ndarray
        Integer connectivity of shape ``(E, M)`` for row-oriented input
        or ``(M, E)`` for column-oriented input, with ``E`` elements and
        ``M`` nodes per element.

    Returns
    -------
    MeshConversion
        Canonical surface geometry and the source node index for each
        converted node.
    """
    if not isinstance(convention, ConnectConvention):
        raise TypeError("convention must be a ConnectConvention.")

    if not isinstance(mesh_type, MeshType):
        raise TypeError("mesh_type must be a MeshType member.")

    source_elem = convention.elem_type
    target_elem = RILEY_MESH_ELEM_TYPE_MAP[mesh_type]
    surf_elem = RILEY_VOL_SURF_TYPE_MAP.get(source_elem, source_elem)

    if target_elem is not EElemType.TRI3:
        if ELEM_FAMILY_MAP[surf_elem] != ELEM_FAMILY_MAP[target_elem]:
            raise MeshError(
                f"Cannot change {source_elem.value} into {target_elem.value}."
            )
        if ELEM_ORDER_MAP[target_elem] > ELEM_ORDER_MAP[surf_elem]:
            raise MeshError(
                f"Cannot convert {source_elem.value} to {target_elem.value}."
            )

    coords_array = np.asarray(coords)
    source_node_count = (
        coords_array.shape[0] if coords_array.ndim == 2 else 0
    )
    mesh = convert_mesh(coords, connect, convention)
    source_node_indices = np.arange(mesh.coords.shape[0], dtype=np.uintp)

    if ELEM_FAMILY_MAP[source_elem] in ("tet", "hex"):
        mesh, source_node_indices = _extract_surface_with_node_idxs(mesh)

    if target_elem is EElemType.TRI3:
        if mesh.elem_type is not EElemType.TRI3:
            mesh, source_node_indices = _triangulate_with_node_idxs(
                mesh, source_node_indices, mesh.elem_type
            )
    elif mesh.elem_type is not target_elem:
        mesh, source_node_indices = _reduce_elem_order_with_node_idxs(
            mesh, source_node_indices, target_elem
        )

    return MeshConversion(
        mesh_type=mesh_type,
        geometry=mesh,
        source_node_indices=np.ascontiguousarray(
            source_node_indices, dtype=np.uintp
        ),
        source_node_count=source_node_count,
    )


def _prepare_shader_set(
    shaders: MeshShaderSet,
    nodes_num: int,
    source_node_idxs: np.ndarray,
) -> MeshShaderSet:
    def prepare_entry(entry: Any) -> Any:
        if entry is None:
            return None
        if isinstance(entry, ShaderPipe):
            return ShaderPipe(
                stages=tuple(
                    ShaderSource(
                        _prepare_shader(
                            stage.shader, nodes_num, source_node_idxs
                        ),
                        stage.register_dest,
                    )
                    if isinstance(stage, ShaderSource)
                    else stage
                    for stage in entry.stages
                ),
                resolver=entry.resolver,
                constants=entry.constants,
            )
        return _prepare_shader(entry, nodes_num, source_node_idxs)

    return MeshShaderSet(
        mono=prepare_entry(shaders.mono),
        rgb=prepare_entry(shaders.rgb),
        ir=prepare_entry(shaders.ir),
        multifield=prepare_entry(shaders.multifield),
    )


def create_mesh_from_conversion(
    conversion: MeshConversion,
    shaders: MeshShaderSet,
    disp: tuple[np.ndarray, np.ndarray, np.ndarray] | None = None,
    normal_type: NormalType = NormalType.exact,
    normal_connect: np.ndarray | None = None,
    normal_groups_num: int | None = None,
) -> Mesh:
    """Create a Riley mesh from source-indexed nodal attributes.

    Parameters
    ----------
    conversion : MeshConversion
        Converted geometry and node mapping.
    shaders : MeshShaderSet
        Shader choices with nodal data in source node order.
    disp : tuple of numpy.ndarray or None, default=None
        Floating-point components ``(disp_x, disp_y, disp_z)`` of shape
        ``(N,)`` for one frame or ``(N, T)`` for ``T`` frames, where
        ``N`` is the source node count.
    normal_type : NormalType, default=NormalType.exact
        Mesh normal mode shared by all shader choices.

    Returns
    -------
    Mesh
        Mesh ready for rasterisation.
    """
    if not isinstance(conversion, MeshConversion):
        raise TypeError("conversion must be a MeshConversion.")
    if not isinstance(shaders, MeshShaderSet):
        raise TypeError("shaders must be a MeshShaderSet.")

    geometry = conversion.geometry
    return Mesh(
        conversion.mesh_type,
        geometry.coords,
        np.ascontiguousarray(geometry.connect, dtype=np.uintp),
        _prepare_disp(
            disp,
            conversion.source_node_count,
            conversion.source_node_indices,
        ),
        _prepare_shader_set(
            shaders,
            conversion.source_node_count,
            conversion.source_node_indices,
        ),
        normal_type,
        normal_connect=normal_connect,
        normal_groups_num=normal_groups_num,
    )


def create_mesh_from_prepared(
    conversion: MeshConversion,
    shaders: MeshShaderSet,
    disp: tuple[np.ndarray, np.ndarray, np.ndarray] | None = None,
    normal_type: NormalType = NormalType.exact,
    normal_connect: np.ndarray | None = None,
    normal_groups_num: int | None = None,
) -> Mesh:
    """Create a Riley mesh from attributes indexed by converted mesh nodes.

    Parameters
    ----------
    conversion : MeshConversion
        Converted geometry and node mapping.
    shaders : MeshShaderSet
        Shader choices with nodal data in converted node order.
    disp : tuple of numpy.ndarray or None, default=None
        Floating-point components ``(disp_x, disp_y, disp_z)`` of shape
        ``(N,)`` for one frame or ``(N, T)`` for ``T`` frames, where
        ``N`` is the converted node count.
    normal_type : NormalType, default=NormalType.exact
        Mesh normal mode shared by all shader choices.

    Returns
    -------
    Mesh
        Mesh ready for rasterisation.
    """
    if not isinstance(conversion, MeshConversion):
        raise TypeError("conversion must be a MeshConversion.")

    nodes_num = conversion.geometry.coords.shape[0]
    identity = np.arange(nodes_num, dtype=np.uintp)
    geometry = conversion.geometry
    return Mesh(
        conversion.mesh_type,
        geometry.coords,
        np.ascontiguousarray(geometry.connect, dtype=np.uintp),
        _prepare_disp(disp, nodes_num, identity),
        _prepare_shader_set(shaders, nodes_num, identity),
        normal_type,
        normal_connect=normal_connect,
        normal_groups_num=normal_groups_num,
    )


def create_mesh(
    convention: ConnectConvention,
    mesh_type: MeshType,
    coords: np.ndarray,
    connect: np.ndarray,
    shaders: MeshShaderSet,
    disp: tuple[np.ndarray, np.ndarray, np.ndarray] | None = None,
    normal_type: NormalType = NormalType.exact,
    normal_connect: np.ndarray | None = None,
    normal_groups_num: int | None = None,
) -> Mesh:
    """Build a renderable Riley Mesh from raw coordinates and connectivity.

    Standardizes raw mesh connectivity, extracts boundary surfaces for 3D
    volume meshes, performs required topological conversions or order
    reductions, and bundles shader and displacement fields into a Riley
    Cython `Mesh`.

    Parameters
    ----------
    convention : ConnectConvention
        Conventions describing the input connectivity table format.
    mesh_type : MeshType
        Target Riley rasteriser mesh representation.
    coords : numpy.ndarray
        Floating-point array of shape ``(N, 3)``, one ``(x, y, z)`` row
        per source node.
    connect : numpy.ndarray
        Connectivity table of shape `(E, M)` or `(M, E)` with integer dtype,
        where `E` is elements and `M` is nodes per element.
    shaders : MeshShaderSet
        A set of direct and/or pipeline shader choices.
    disp : tuple of numpy.ndarray or None, default=None
        Floating-point components ``(disp_x, disp_y, disp_z)`` of shape
        ``(N,)`` for one frame or ``(N, T)`` for ``T`` frames, where
        ``N`` is the source node count.
    normal_type : NormalType, default=NormalType.exact
        Mesh normal mode shared by all shader choices. ``none`` skips normals;
        ``exact`` and ``averaged`` retain Riley's element-node methods.

    Returns
    -------
    Mesh
        Compiled Riley Cython mesh instance ready for rasterisation.

    Raises
    ------
    TypeError or MeshError or ValueError
        If inputs are incompatible, topology conversion fails, or array
        dimensions/dtypes do not meet requirements.
    """
    conversion = convert_mesh_for_render(
        convention, mesh_type, coords, connect
    )
    return create_mesh_from_conversion(
        conversion,
        shaders,
        disp,
        normal_type,
        normal_connect=normal_connect,
        normal_groups_num=normal_groups_num,
    )


__all__ = [
    "MeshConversion",
    "convert_mesh_for_render",
    "create_mesh",
    "create_mesh_from_conversion",
    "create_mesh_from_prepared",
    "load_csv",
    "remap_nodal_data",
]

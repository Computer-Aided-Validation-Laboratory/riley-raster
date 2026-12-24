// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------
const vecstack = @import("luca").lagomath.vectype;
const hullmultiroot = @import("hullmultiroot.zig");
const std = @import("std");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const ndarray = @import("luca").lagomath.ndarraytype;
const matslice = @import("luca").lagomath.matslice;
const vecslice = @import("luca").lagomath.vecslice;
const fieldtypes = @import("luca").fieldtypes;
const normals = @import("luca").normals;
const geometrykernels = @import("geometrykernels.zig");
const shadertypes = @import("luca").shadertypes;
const rasterfrontend = @import("rasterfrontend.zig");
const distortbounds = @import("luca").distortbounds;
const meshhit = @import("meshhit.zig");

// --------------------------------------------------------------------------------------
// Public Constants & Public Types
// --------------------------------------------------------------------------------------

pub const Coords = @import("luca").Coords;
pub const Connect = @import("luca").Connect;
pub const MeshInput = @import("luca").MeshInput;

// Static: Persistent multi-frame resources in the engine's memory.
// Coords/Fields: Node-order [total_nodes, ...]
// Shader UVs: Elem-order (gathered during static init as they are usually static).
pub const MeshStatic = struct {
    referenced_nodes_num: usize = 0,
    hit_selections: std.EnumArray(shadertypes.RenderRole, meshhit.MeshHitSelection) =
        .initFill(meshhit.MeshHitSelection.empty),
    scene_mesh_idx: usize = 0,
    mesh_type: geometrykernels.MeshType,
    normal_type: normals.NormalType = .exact,
    coords_orig: Coords,
    connect: Connect,
    disp: ?fieldtypes.Field,
    shaders: shadertypes.MeshShaderSetStatic,
};

pub const MultiRootHulls = struct {
    /// Maps a visible-element index to its multi-root slot, or `maxInt(u32)`.
    slot_by_visible_elem: vecslice.VecSlice(u32),
    leaves_pre_calc: []hullmultiroot.HullMultiRoot.BezierLeafPreCalc = &.{},
    leaves_on_the_fly: []hullmultiroot.HullMultiRoot.BezierLeafOnTheFly = &.{},
};

pub const MeshHulls = struct {
    /// Per-mesh adaptive hulls; see `MeshFrameWorkspace.hull_adaptive` for layout.
    hull_adaptive_by_mesh: []const ?ndarray.NDArray(F),
    /// Per-mesh multi-root hulls; see `MultiRootHulls`.
    hull_multiroot_by_mesh: []const ?MultiRootHulls,
};

// Workspace: Temporary node-order working area for the geometry pipeline.
// Coords: Node-order [total_nodes, 3]. Holds coords for a single frame after
// displacement.
pub const MeshFrameWorkspace = struct {
    coords_nodes: Coords,
    coords_nodes_def_world: ?Coords,
    vis_orig_elem_inds: []usize,
    elem_bboxes: []rasterfrontend.ElemBBox,
    root_classes: []rasterfrontend.ElemRootClass,
    elem_float_bboxes: ?[]distortbounds.DistortBounds = null,
    elems_in_image: usize,
    /// Shape `[visible_element][2][hull_point]`, with `x` then `y`.
    hull_adaptive: ?ndarray.NDArray(F),
    hull_multiroot: ?MultiRootHulls,
    vis_counts_by_chunk: []usize,
    vis_offsets_by_chunk: []usize,
};

// Frame: Wraps the Prep payload with per-frame spatial metadata.
// Prep means culled elem-order ndarray.NDArray data ready for the raster loop.
pub const MeshFrame = struct {
    mesh: ?MeshPrepared,
    mesh_type: geometrykernels.MeshType,
    elem_bboxes: []rasterfrontend.ElemBBox,
    root_classes: []rasterfrontend.ElemRootClass,
    elem_float_bboxes: ?[]distortbounds.DistortBounds = null,
    elems_in_image: usize,
    total_elems_num: usize,
    hull_adaptive: ?ndarray.NDArray(F),
    hull_multiroot: ?MultiRootHulls,
    frame_workspace: MeshFrameWorkspace,
};

/// Data gathered in visible-element order for one frame.
pub const MeshPrepared = struct {
    scene_mesh_idx: usize = 0,
    mesh_type: geometrykernels.MeshType,
    /// Shape `[visible_element][3][local_node]`, with `x`, `y`, then `z`.
    coords: ndarray.NDArray(F),
    hit_geometry: meshhit.MeshHitGeomPrepared = .{},
    shaders: shadertypes.MeshShaderSetPrepared,
};

pub const FrameGeomResult = struct {
    total_elems_num: usize,
    total_elems_in_image: usize,
};

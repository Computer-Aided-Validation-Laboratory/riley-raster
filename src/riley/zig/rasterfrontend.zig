// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const hulladaptive = @import("hulladaptive.zig");
const hullmultiroot = @import("hullmultiroot.zig");
const rotation = @import("rotation.zig");
const meshtypes = @import("meshtypes.zig");
const cameramodels = @import("cameramodels.zig");
const std = @import("std");
const vecstack = @import("vecstack.zig");
const vecsimd = @import("vecsimd.zig");
const ndarray = @import("ndarray.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const tol = buildconfig.config.tol;
const cameraprojops = @import("cameraprojops.zig");
const shapefun = @import("shapefun.zig");
const matstack = @import("matstack.zig");
const rasterconfig = @import("rasterconfig.zig");

const geometrykernels = @import("geometrykernels.zig");
const distortbounds = @import("distortbounds.zig");
const elemtilebinning = @import("elemtilebinning.zig");
const hulledge = @import("hulledge.zig");

pub const ElemRootClass = enum(u8) {
    one_root,
    multi_root,
};

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

pub fn boundIndMin(comptime T: type, val: F) T {
    const val_int = @as(isize, @intFromFloat(@floor(val)));
    return @as(T, @intCast(@max(0, val_int)));
}

pub fn boundIndMax(comptime T: type, val: F, max: T) T {
    const val_int = @as(isize, @intFromFloat(@ceil(val)));
    return @as(T, @intCast(@max(0, @min(val_int, @as(isize, @intCast(max))))));
}

pub fn Vec3Slices(comptime T: type) type {
    return struct {
        x: []T,
        y: []T,
        z: []T,
    };
}

pub fn RasterCoords2D(comptime N: usize) type {
    return struct {
        x: [N]F,
        y: [N]F,
    };
}

pub const ElemBBox = struct {
    elem_idx: usize,
    x_min: i32,
    x_max: i32,
    y_min: i32,
    y_max: i32,
};

pub const DistortElemBBox = struct {
    box_ints: ElemBBox,
    box_floats: distortbounds.DistortBounds,
};

pub fn calcVisibleDistortBBox(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
    hull: rasterconfig.SingleRootHullConfig,
    raster_halo_px: u16,
    ideal_sensor: distortbounds.DistortBounds,
    edge_spacing_px: F,
    root_class_out: ?*?ElemRootClass,
) ?DistortElemBBox {
    const N = comptime MT.getNodesNum();
    const coords = gatherElemNodeCoords(N, coords_nodes, connect, elem_idx);

    if (isElemBehindCamera(N, coords) or !isNodeZInvertible(N, coords)) {
        return null;
    }

    var ideal_bounds = distortbounds.DistortBounds.initEmpty();
    if (comptime MT == .tri3 or MT == .tri3opt) {
        const nodes = RasterCoords2D(N){ .x = coords.x, .y = coords.y };

        if (isTri3BackfaceRaster(nodes)) return null;

        ideal_bounds = distortbounds.DistortBounds.fromCoords2D(N, nodes);
    } else {
        const nodes = projectClipToIdealRaster(N, camera, coords);
        const root_class = classifyHighOrdFacing(N, nodes) orelse return null;
        if (root_class_out) |out| out.* = root_class;

        if (root_class == .multi_root) {
            const points = hullmultiroot.HullMultiRoot.buildPointsFromClip(N, camera, coords);

            if (points.count < 3) return null;

            for (0..points.count) |nn| {
                ideal_bounds.include(points.x[nn], points.y[nn]);
            }
        } else {
            ideal_bounds = singleRootIdealBounds(N, camera, coords, nodes, hull);
        }
    }

    const walk = ideal_bounds.intersect(ideal_sensor) orelse return null;

    var observed = distortbounds.sampleRectEdges(camera, walk, edge_spacing_px);

    if (!isOnScreen(
        camera,
        observed.x_min,
        observed.x_max,
        observed.y_min,
        observed.y_max,
        raster_halo_px,
    )) return null;

    const halo: F = @floatFromInt(raster_halo_px);
    const width: F = @floatFromInt(camera.pixels_num[0]);
    const height: F = @floatFromInt(camera.pixels_num[1]);
    observed = observed.intersect(.{
        .x_min = -halo,
        .x_max = width + halo,
        .y_min = -halo,
        .y_max = height + halo,
    }) orelse return null;

    return .{
        .box_ints = .{
            .elem_idx = elem_idx,
            .x_min = boundIndMinSigned(observed.x_min, -@as(i32, raster_halo_px)),
            .x_max = boundIndMaxSigned(
                observed.x_max,
                @as(i32, @intCast(camera.pixels_num[0])) + raster_halo_px,
            ),
            .y_min = boundIndMinSigned(observed.y_min, -@as(i32, raster_halo_px)),
            .y_max = boundIndMaxSigned(
                observed.y_max,
                @as(i32, @intCast(camera.pixels_num[1])) + raster_halo_px,
            ),
        },
        .box_floats = observed,
    };
}

pub const RasterContext = struct {
    camera: *const cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    frame_idx: usize,
    tile_size: u16,
};

//------------------------------------------------------------------------------------------
// Coordinate Transformations
//------------------------------------------------------------------------------------------

pub fn nodesToRasterRangeInPlace(
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *meshtypes.Coords,
    node_start: usize,
    node_end: usize,
) void {
    for (node_start..node_end) |nn| {
        const coord_world = coords_nodes.getVec3(nn);
        const coord_raster = transformWorldNodeToRaster(camera, coord_world);
        coords_nodes.mat.set(nn, 0, coord_raster.vec[0]);
        coords_nodes.mat.set(nn, 1, coord_raster.vec[1]);
        coords_nodes.mat.set(nn, 2, coord_raster.vec[2]);
    }
}

pub fn nodesToClipPxLengRangeInPlace(
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *meshtypes.Coords,
    node_start: usize,
    node_end: usize,
) void {
    for (node_start..node_end) |nn| {
        const coord_world = coords_nodes.getVec3(nn);
        const coord_clip = transformWorldNodeToClipPx(camera, coord_world);
        coords_nodes.mat.set(nn, 0, coord_clip.vec[0]);
        coords_nodes.mat.set(nn, 1, coord_clip.vec[1]);
        coords_nodes.mat.set(nn, 2, coord_clip.vec[2]);
    }
}

pub fn worldToRasterSIMD(
    comptime N: usize,
    comptime T: type,
    coord_world: vecsimd.Vec3SIMD(N, T),
    camera: *const cameraprojops.CameraPrepared,
) vecsimd.Vec3SIMD(N, T) {
    var coord_raster: vecsimd.Vec3SIMD(N, T) = vecsimd.mat44Mul(
        N,
        T,
        camera.world_to_cam_mat,
        coord_world,
    );

    const image_dist_simd: @Vector(N, T) = @splat(camera.image_dist);
    const inv_neg_z: @Vector(N, T) = @as(@Vector(N, T), @splat(1.0)) / (-coord_raster.z);

    coord_raster.x = image_dist_simd * coord_raster.x * inv_neg_z;
    coord_raster.y = image_dist_simd * coord_raster.y * inv_neg_z;

    coord_raster.x *= @splat(2.0 / camera.image_dims[0]);
    coord_raster.y *= @splat(2.0 / camera.image_dims[1]);

    const px_x = @as(T, @floatFromInt(camera.pixels_num[0]));
    const px_y = @as(T, @floatFromInt(camera.pixels_num[1]));
    const px_x_half_vec: @Vector(N, T) = @splat(px_x / 2.0);
    const px_y_half_vec: @Vector(N, T) = @splat(px_y / 2.0);
    const offsets = camera.calcRasterOffsets();
    coord_raster.x = px_x_half_vec * coord_raster.x + @as(@Vector(N, T), @splat(offsets.x_off));
    coord_raster.y = @as(@Vector(N, T), @splat(offsets.y_off)) - px_y_half_vec * coord_raster.y;
    coord_raster.z = -coord_raster.z;

    return coord_raster;
}

pub fn elemsToRasterSIMD(
    comptime N: usize,
    comptime T: type,
    camera: *const cameraprojops.CameraPrepared,
    dim_elem: usize,
    elem_coord_arr: *ndarray.NDArray(T),
) !void {
    for (0..elem_coord_arr.dims[dim_elem]) |ee| {
        const coords_world: vecsimd.Vec3SIMD(N, T) = try vecsimd.loadElemVec3SIMD(
            N,
            T,
            elem_coord_arr,
            ee,
        );
        const coords_raster = worldToRasterSIMD(N, T, coords_world, camera);
        try vecsimd.saveElemVec3SIMD(N, T, elem_coord_arr, ee, coords_raster);
    }
}

pub fn elemsToClipPxLengSIMD(
    comptime N: usize,
    comptime T: type,
    camera: *const cameraprojops.CameraPrepared,
    dim_elem: usize,
    elem_coord_arr: *ndarray.NDArray(T),
) !void {
    const x_scale = camera.image_dist *
        @as(F, @floatFromInt(camera.pixels_num[0])) / camera.image_dims[0];
    const y_scale = camera.image_dist *
        @as(F, @floatFromInt(camera.pixels_num[1])) / camera.image_dims[1];

    for (0..elem_coord_arr.dims[dim_elem]) |ee| {
        const coords_world = try vecsimd.loadElemVec3SIMD(
            N,
            F,
            elem_coord_arr,
            ee,
        );
        var coords_raster = vecsimd.mat44Mul(
            N,
            F,
            camera.world_to_cam_mat,
            coords_world,
        );
        coords_raster.x *= @splat(x_scale);
        coords_raster.y *= @splat(-y_scale);
        try vecsimd.saveElemVec3SIMD(
            N,
            F,
            elem_coord_arr,
            ee,
            vecsimd.Vec3SIMD(N, F){
                .x = coords_raster.x,
                .y = coords_raster.y,
                .z = -coords_raster.z,
            },
        );
    }
}

//------------------------------------------------------------------------------------------
// Culling & Visibility
//------------------------------------------------------------------------------------------

pub fn calcVisibleNodeBBoxTri3(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
) ?ElemBBox {
    return calcVisibleNodeBBoxTri3WithHalo(MT, camera, coords_nodes, connect, elem_idx, 0);
}

pub fn calcVisibleNodeBBoxTri3WithHalo(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
    raster_halo_px: u16,
) ?ElemBBox {
    comptime {
        if (MT != .tri3 and MT != .tri3opt) {
            @compileError("calcVisibleNodeBBoxTri3 only supps .tri3 and .tri3opt");
        }
    }

    const N = comptime MT.getNodesNum();
    const coords_ideal = gatherElemNodeCoords(N, coords_nodes, connect, elem_idx);

    if (isElemBehindCamera(N, coords_ideal)) {
        return null;
    }

    const coords_ideal_raster = RasterCoords2D(N){
        .x = coords_ideal.x,
        .y = coords_ideal.y,
    };

    if (isTri3BackfaceRaster(coords_ideal_raster)) {
        return null;
    }
    if (!isNodeZInvertible(N, coords_ideal)) {
        return null;
    }

    const coords_distorted = distortIdealRasterCoords(
        N,
        camera,
        coords_ideal_raster,
    );
    return calcBBoxFromRasterCoords(
        N,
        camera,
        elem_idx,
        coords_distorted,
        raster_halo_px,
    );
}

pub fn calcVisibleNodeBBoxHighOrd(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
    hull: rasterconfig.SingleRootHullConfig,
) ?ElemBBox {
    if (!cameraprojops.isNoDistort(camera.distort)) {
        const ideal_sensor = camera.ideal_sensor_bounds orelse
            distortbounds.idealSensorBounds(camera, 0) catch return null;
        const bounds = calcVisibleDistortBBox(
            MT,
            camera,
            coords_nodes,
            connect,
            elem_idx,
            hull,
            0,
            ideal_sensor,
            (rasterconfig.DistortionTuning{}).edge_spacing_px,
            null,
        ) orelse return null;
        return bounds.box_ints;
    }
    return calcVisibleNodeBBoxHighOrdWithHalo(
        MT,
        camera,
        coords_nodes,
        connect,
        elem_idx,
        hull,
        0,
        null,
    );
}

pub fn calcVisibleNodeBBoxHighOrdWithHalo(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
    hull: rasterconfig.SingleRootHullConfig,
    raster_halo_px: u16,
    root_class_out: ?*?ElemRootClass,
) ?ElemBBox {
    comptime {
        if (MT == .tri3) {
            @compileError("calcVisibleNodeBBoxHighOrd does not supp .tri3");
        }
    }

    const N = comptime MT.getNodesNum();
    const coords_clip = gatherElemNodeCoords(N, coords_nodes, connect, elem_idx);

    if (isElemBehindCamera(N, coords_clip)) {
        return null;
    }
    if (!isNodeZInvertible(N, coords_clip)) {
        return null;
    }

    const coords_ideal_raster = projectClipToIdealRaster(N, camera, coords_clip);
    const root_class = classifyHighOrdFacing(N, coords_ideal_raster) orelse
        return null;
    if (root_class_out) |out| out.* = root_class;

    if (root_class == .multi_root) {
        const points = hullmultiroot.HullMultiRoot.buildPointsFromClip(N, camera, coords_clip);
        if (points.count < 3) return null;
        var bounds = distortbounds.DistortBounds.initEmpty();
        for (0..points.count) |nn| {
            bounds.include(points.x[nn], points.y[nn]);
        }
        return calcBBoxFromBounds(camera, elem_idx, bounds, raster_halo_px);
    }

    return calcBBoxFromBounds(
        camera,
        elem_idx,
        singleRootIdealBounds(N, camera, coords_clip, coords_ideal_raster, hull),
        raster_halo_px,
    );
}

fn singleRootIdealBounds(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: ElemCoords(N),
    projected: RasterCoords2D(N),
    hull: rasterconfig.SingleRootHullConfig,
) distortbounds.DistortBounds {
    if (hull.mode != .off) {
        const points = hulladaptive.HullAdaptive.buildPointsFromClip(N, camera, coords, hull.fallback);
        return distortbounds.DistortBounds.fromCoords2D(points.x.len, points);
    }
    var bounds = distortbounds.DistortBounds.fromCoords2D(N, projected);
    const pad = hull.nodal_bbox_padding_fraction *
        @max(bounds.x_max - bounds.x_min, bounds.y_max - bounds.y_min);
    bounds.x_min -= pad;
    bounds.x_max += pad;
    bounds.y_min -= pad;
    bounds.y_max += pad;
    return bounds;
}

//------------------------------------------------------------------------------------------
// Elem Data Gathering
//------------------------------------------------------------------------------------------
pub fn ElemCoords(comptime N: usize) type {
    return struct {
        x: [N]F,
        y: [N]F,
        z: [N]F,
    };
}

pub fn gatherElemNodeCoords(
    comptime N: usize,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
) ElemCoords(N) {
    var coords_elem: ElemCoords(N) = undefined;
    const coord_inds = connect.getElem(elem_idx);

    for (0..N) |nn| {
        const node_idx = coord_inds[nn];
        coords_elem.x[nn] = coords_nodes.x(node_idx);
        coords_elem.y[nn] = coords_nodes.y(node_idx);
        coords_elem.z[nn] = coords_nodes.z(node_idx);
    }

    return coords_elem;
}

pub fn loadElemVec3Slices(
    comptime N: usize,
    comptime T: type,
    elem_array: *const ndarray.NDArray(T),
    elem_idx: usize,
) !Vec3Slices(T) {
    std.debug.assert(elem_array.dims.len == 3);
    std.debug.assert(elem_idx < elem_array.dims[0]);
    var start_slice: usize = elem_idx * elem_array.strides[0];
    const stride: usize = elem_array.strides[1];

    const x_slice = elem_array.slice[start_slice .. start_slice + N];
    start_slice += stride;
    const y_slice = elem_array.slice[start_slice .. start_slice + N];
    start_slice += stride;
    const z_slice = elem_array.slice[start_slice .. start_slice + N];

    return .{
        .x = x_slice,
        .y = y_slice,
        .z = z_slice,
    };
}

//------------------------------------------------------------------------------------------
// Raster Hull Generation
//------------------------------------------------------------------------------------------

pub fn prepareVisibleAdaptiveHullsRange(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    elem_coords: *const ndarray.NDArray(F),
    hull_adaptive: *ndarray.NDArray(F),
    root_classes: []const ElemRootClass,
    hull: rasterconfig.SingleRootHullConfig,
    visible_start: usize,
    visible_end: usize,
) void {
    if (MT == .tri3) return;

    const N = comptime MT.getNodesNum();
    const NH = comptime MT.getNumHullPoints();

    for (visible_start..visible_end) |pp| {
        if (root_classes[pp] == .multi_root) continue;
        var coords_elem: ElemCoords(N) = undefined;
        const sx = elem_coords.getSlice(&[_]usize{ pp, 0, 0 }, 1);
        const sy = elem_coords.getSlice(&[_]usize{ pp, 1, 0 }, 1);
        const sz = elem_coords.getSlice(&[_]usize{ pp, 2, 0 }, 1);
        for (0..N) |nn| {
            coords_elem.x[nn] = sx[nn];
            coords_elem.y[nn] = sy[nn];
            coords_elem.z[nn] = sz[nn];
        }

        const hull_points = hulladaptive.HullAdaptive.buildPointsFromClip(
            N,
            camera,
            coords_elem,
            hull.fallback,
        );
        for (0..NH) |nn| {
            hull_adaptive.set(&[_]usize{ pp, 0, nn }, hull_points.x[nn]);
            hull_adaptive.set(&[_]usize{ pp, 1, nn }, hull_points.y[nn]);
        }
    }
}

fn transformWorldNodeToRaster(
    camera: *const cameraprojops.CameraPrepared,
    coord_world: vecstack.Vec3T(F),
) vecstack.Vec3T(F) {
    var coord_raster = matstack.Mat44Ops.mulVec3(F, camera.world_to_cam_mat, coord_world);

    coord_raster.vec[0] = camera.image_dist * coord_raster.vec[0] /
        (-coord_raster.vec[2]);
    coord_raster.vec[1] = camera.image_dist * coord_raster.vec[1] /
        (-coord_raster.vec[2]);

    coord_raster.vec[0] = 2.0 * coord_raster.vec[0] / camera.image_dims[0];
    coord_raster.vec[1] = 2.0 * coord_raster.vec[1] / camera.image_dims[1];

    const offsets = camera.calcRasterOffsets();
    coord_raster.vec[0] = coord_raster.vec[0] * 0.5 *
        @as(F, @floatFromInt(camera.pixels_num[0])) + offsets.x_off;
    coord_raster.vec[1] = offsets.y_off - coord_raster.vec[1] * 0.5 *
        @as(F, @floatFromInt(camera.pixels_num[1]));
    coord_raster.vec[2] = -coord_raster.vec[2];

    return coord_raster;
}

fn transformWorldNodeToClipPx(
    camera: *const cameraprojops.CameraPrepared,
    coord_world: vecstack.Vec3T(F),
) vecstack.Vec3T(F) {
    const x_scale = camera.image_dist *
        @as(F, @floatFromInt(camera.pixels_num[0])) / camera.image_dims[0];
    const y_scale = camera.image_dist *
        @as(F, @floatFromInt(camera.pixels_num[1])) / camera.image_dims[1];

    var coord_clip = matstack.Mat44Ops.mulVec3(F, camera.world_to_cam_mat, coord_world);
    coord_clip.vec[0] *= x_scale;
    coord_clip.vec[1] *= -y_scale;
    coord_clip.vec[2] = -coord_clip.vec[2];
    return coord_clip;
}

fn isElemBehindCamera(
    comptime N: usize,
    coords_elem: ElemCoords(N),
) bool {
    var behind_camera = true;
    for (0..N) |nn| {
        if (coords_elem.z[nn] > tol.culling.behind_camera_z) {
            behind_camera = false;
            break;
        }
    }
    return behind_camera;
}

fn isNodeZInvertible(
    comptime N: usize,
    coords_elem: ElemCoords(N),
) bool {
    for (0..N) |nn| {
        if (coords_elem.z[nn] <= tol.culling.projective_z_min) {
            return false;
        }
    }
    return true;
}

fn isTri3Backface(coords_elem: ElemCoords(3)) bool {
    const signed_area = hulledge.edgeFun3Slices(0, 1, 2, &coords_elem.x, &coords_elem.y);
    return signed_area <= tol.culling.tri3_signed_area;
}

fn isTri3BackfaceRaster(coords_raster: RasterCoords2D(3)) bool {
    const signed_area = hulledge.edgeFun3Slices(0, 1, 2, &coords_raster.x, &coords_raster.y);
    return signed_area <= tol.culling.tri3_signed_area;
}

fn isHighOrdBackface(
    comptime N: usize,
    coords_raster: RasterCoords2D(N),
) bool {
    return classifyHighOrdFacing(N, coords_raster) == null;
}

pub fn classifyHighOrdFacing(
    comptime N: usize,
    coords_raster: RasterCoords2D(N),
) ?ElemRootClass {
    const nodal_derivs = comptime shapefun.getNodalDerivs(N);
    var determinants: [N + 1]F = undefined;
    var max_abs: F = 0.0;
    for (0..N) |nn| {
        var dx_dxi: F = 0.0;
        var dx_deta: F = 0.0;
        var dy_dxi: F = 0.0;
        var dy_deta: F = 0.0;

        for (0..N) |mm| {
            dx_dxi += nodal_derivs.dNu[nn][mm] * coords_raster.x[mm];
            dx_deta += nodal_derivs.dNv[nn][mm] * coords_raster.x[mm];
            dy_dxi += nodal_derivs.dNu[nn][mm] * coords_raster.y[mm];
            dy_deta += nodal_derivs.dNv[nn][mm] * coords_raster.y[mm];
        }

        const determinant = dx_dxi * dy_deta - dx_deta * dy_dxi;
        determinants[nn] = determinant;
        max_abs = @max(max_abs, @abs(determinant));
    }

    const centroid_xi: F = if (N == 6) 1.0 / 3.0 else 0.0;
    const centroid_eta: F = if (N == 6) 1.0 / 3.0 else 0.0;
    determinants[N] = projectedJacDetAt(
        N,
        coords_raster,
        centroid_xi,
        centroid_eta,
    );
    max_abs = @max(max_abs, @abs(determinants[N]));

    const margin = @max(
        tol.culling.projected_jacobian_abs,
        tol.culling.projected_jacobian_rel * max_abs,
    );
    var all_front = true;
    var all_back = true;
    for (determinants) |determinant| {
        if (!std.math.isFinite(determinant)) return .multi_root;
        if (determinant >= -margin) all_front = false;
        if (determinant <= margin) all_back = false;
    }
    if (all_back) return null;
    if (all_front) return .one_root;
    return .multi_root;
}

pub fn classifyElemFacing(
    comptime MT: geometrykernels.MeshType,
    camera: *const cameraprojops.CameraPrepared,
    coords_nodes: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    elem_idx: usize,
) ?ElemRootClass {
    comptime {
        if (MT == .tri3 or MT == .tri3opt) {
            @compileError("classifyElemFacing requires a Newton element");
        }
    }
    const N = comptime MT.getNodesNum();
    const coords_clip = gatherElemNodeCoords(N, coords_nodes, connect, elem_idx);
    const coords_raster = projectClipToIdealRaster(N, camera, coords_clip);
    return classifyHighOrdFacing(N, coords_raster);
}

pub fn projectedJacDetAt(
    comptime N: usize,
    coords_raster: RasterCoords2D(N),
    xi: F,
    eta: F,
) F {
    var weights: [N]F = undefined;
    var d_xi: [N]F = undefined;
    var d_eta: [N]F = undefined;
    shapefun.shapeFunc(N, xi, eta, &weights, &d_xi, &d_eta);
    var dx_dxi: F = 0.0;
    var dx_deta: F = 0.0;
    var dy_dxi: F = 0.0;
    var dy_deta: F = 0.0;
    for (0..N) |nn| {
        dx_dxi += d_xi[nn] * coords_raster.x[nn];
        dx_deta += d_eta[nn] * coords_raster.x[nn];
        dy_dxi += d_xi[nn] * coords_raster.y[nn];
        dy_deta += d_eta[nn] * coords_raster.y[nn];
    }
    return dx_dxi * dy_deta - dx_deta * dy_dxi;
}

pub fn projectedJacDetPhysical(
    comptime N: usize,
    nodes: Vec3Slices(F),
    xi: F,
    eta: F,
) F {
    var weights: [N]F = undefined;
    var d_xi: [N]F = undefined;
    var d_eta: [N]F = undefined;
    shapefun.shapeFunc(N, xi, eta, &weights, &d_xi, &d_eta);
    var x: F = 0;
    var y: F = 0;
    var z: F = 0;
    var x_xi: F = 0;
    var x_eta: F = 0;
    var y_xi: F = 0;
    var y_eta: F = 0;
    var z_xi: F = 0;
    var z_eta: F = 0;
    for (0..N) |nn| {
        x += weights[nn] * nodes.x[nn];
        y += weights[nn] * nodes.y[nn];
        z += weights[nn] * nodes.z[nn];
        x_xi += d_xi[nn] * nodes.x[nn];
        x_eta += d_eta[nn] * nodes.x[nn];
        y_xi += d_xi[nn] * nodes.y[nn];
        y_eta += d_eta[nn] * nodes.y[nn];
        z_xi += d_xi[nn] * nodes.z[nn];
        z_eta += d_eta[nn] * nodes.z[nn];
    }
    const dx_xi = x_xi * z - x * z_xi;
    const dx_eta = x_eta * z - x * z_eta;
    const dy_xi = y_xi * z - y * z_xi;
    const dy_eta = y_eta * z - y * z_eta;
    return (dx_xi * dy_eta - dx_eta * dy_xi) / (z * z * z * z);
}

fn isOnScreen(
    camera: *const cameraprojops.CameraPrepared,
    x_min: F,
    x_max: F,
    y_min: F,
    y_max: F,
    raster_halo_px: u16,
) bool {
    const halo: F = @floatFromInt(raster_halo_px);
    return x_min < @as(F, @floatFromInt(camera.pixels_num[0])) + halo and
        x_max >= -halo and
        y_min < @as(F, @floatFromInt(camera.pixels_num[1])) + halo and
        y_max >= -halo;
}

fn projectClipToIdealRaster(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords_clip: ElemCoords(N),
) RasterCoords2D(N) {
    const offsets = camera.calcRasterOffsets();
    var coords_ideal: RasterCoords2D(N) = undefined;
    for (0..N) |nn| {
        coords_ideal.x[nn] = coords_clip.x[nn] / coords_clip.z[nn] + offsets.x_off;
        coords_ideal.y[nn] = coords_clip.y[nn] / coords_clip.z[nn] + offsets.y_off;
    }
    return coords_ideal;
}

fn distortIdealRasterCoords(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords_ideal: RasterCoords2D(N),
) RasterCoords2D(N) {
    const focal_px = camera.calcFocalPx();
    const offsets = camera.calcRasterOffsets();
    var coords_distorted = coords_ideal;

    if (cameraprojops.isNoDistort(camera.distort)) {
        return coords_distorted;
    }

    for (0..N) |nn| {
        const x_ideal = (coords_ideal.x[nn] - offsets.x_off) / focal_px.fx;
        const y_ideal = (coords_ideal.y[nn] - offsets.y_off) / focal_px.fy;
        const distorted = cameramodels.fordDistortModelScal(
            camera.distort,
            x_ideal,
            y_ideal,
        );
        coords_distorted.x[nn] = distorted.x * focal_px.fx + offsets.x_off;
        coords_distorted.y[nn] = distorted.y * focal_px.fy + offsets.y_off;
    }

    return coords_distorted;
}

fn packHullPointsAsRasterCoords(
    comptime NH: usize,
    hull_points: anytype,
) RasterCoords2D(NH) {
    var coords_raster: RasterCoords2D(NH) = undefined;
    inline for (0..NH) |nn| {
        coords_raster.x[nn] = hull_points.x[nn];
        coords_raster.y[nn] = hull_points.y[nn];
    }
    return coords_raster;
}

fn calcBBoxFromRasterCoords(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    elem_idx: usize,
    coords_raster: RasterCoords2D(N),
    raster_halo_px: u16,
) ?ElemBBox {
    const x_min = std.mem.min(F, &coords_raster.x);
    const x_max = std.mem.max(F, &coords_raster.x);
    const y_min = std.mem.min(F, &coords_raster.y);
    const y_max = std.mem.max(F, &coords_raster.y);

    return calcBBoxFromBounds(
        camera,
        elem_idx,
        .{ .x_min = x_min, .x_max = x_max, .y_min = y_min, .y_max = y_max },
        raster_halo_px,
    );
}

fn calcBBoxFromBounds(
    camera: *const cameraprojops.CameraPrepared,
    elem_idx: usize,
    bounds: distortbounds.DistortBounds,
    raster_halo_px: u16,
) ?ElemBBox {
    if (!isOnScreen(
        camera,
        bounds.x_min,
        bounds.x_max,
        bounds.y_min,
        bounds.y_max,
        raster_halo_px,
    )) {
        return null;
    }

    return .{
        .elem_idx = elem_idx,
        .x_min = boundIndMinSigned(bounds.x_min, -@as(i32, raster_halo_px)),
        .x_max = boundIndMaxSigned(
            bounds.x_max,
            @as(i32, @intCast(camera.pixels_num[0])) + raster_halo_px,
        ),
        .y_min = boundIndMinSigned(bounds.y_min, -@as(i32, raster_halo_px)),
        .y_max = boundIndMaxSigned(
            bounds.y_max,
            @as(i32, @intCast(camera.pixels_num[1])) + raster_halo_px,
        ),
    };
}

pub fn boundIndMinSigned(val: F, min: i32) i32 {
    if (val <= @as(F, @floatFromInt(min))) return min;
    return @as(i32, @intFromFloat(@floor(val)));
}

pub fn boundIndMaxSigned(val: F, max: i32) i32 {
    if (val >= @as(F, @floatFromInt(max))) return max;
    return @as(i32, @intFromFloat(@ceil(val)));
}

//------------------------------------------------------------------------------------------
// Tests & Test Helpers
//------------------------------------------------------------------------------------------

fn initTestCullCamera(
    allocator: std.mem.Allocator,
) !cameraprojops.CameraPrepared {
    return try initTestCullCameraWithDistort(
        allocator,
        .{
            .brown_con = .{
                .k1 = 0.0,
                .k2 = 0.0,
                .k3 = 0.0,
                .p1 = 0.0,
                .p2 = 0.0,
            },
        },
    );
}

fn initTestCullCameraWithDistort(
    allocator: std.mem.Allocator,
    distort: cameramodels.DistortModel,
) !cameraprojops.CameraPrepared {
    return cameraprojops.CameraPrepared.init(
        allocator,
        .{
            .pixels_num = .{ 10, 10 },
            .pixels_size = .{ 0.01, 0.01 },
            .pos_world = vecstack.Vec3F.initZeros(),
            .rot_world = rotation.Rotation.init(0, 0, 0),
            .roi_cent_world = vecstack.Vec3F.initZeros(),
            .focal_length = 1.0,
            .sub_sample = 1,
            .distort = distort.paramsFromModel(),
        },
    );
}

fn initSingleElemConnect(
    comptime N: usize,
    allocator: std.mem.Allocator,
) !meshtypes.Connect {
    var connect = try meshtypes.Connect.initAlloc(allocator, 1, N);
    for (0..N) |nn| {
        connect.table_mem[nn] = nn;
    }
    return connect;
}

fn initElemCoords(
    comptime N: usize,
    allocator: std.mem.Allocator,
    x_coords: [N]F,
    y_coords: [N]F,
    z_coords: [N]F,
) !meshtypes.Coords {
    var coords = try meshtypes.Coords.initAlloc(allocator, N);
    for (0..N) |nn| {
        coords.mat.set(nn, 0, x_coords[nn]);
        coords.mat.set(nn, 1, y_coords[nn]);
        coords.mat.set(nn, 2, z_coords[nn]);
    }
    return coords;
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

fn initTestCullCameraManual(distort: cameramodels.DistortModel) cameraprojops.CameraPrepared {
    return .{
        .pixels_num = .{ 10, 10 },
        .principal_point_px = .{ 5, 5 },
        .pixels_size = .{ 0.01, 0.01 },
        .pos_world = vecstack.Vec3F.initZeros(),
        .rot_world = rotation.Rotation.init(0, 0, 0),
        .roi_cent_world = vecstack.Vec3F.initZeros(),
        .focal_length = 1.0,
        .sub_sample = 1,
        .background_value = 0.0,
        .sensor_size = .{ 0.1, 0.1 },
        .image_dims = .{ 0.1, 0.1 },
        .image_dist = 1.0,
        .cam_to_world_mat = matstack.Mat44F.initIdentity(),
        .world_to_cam_mat = matstack.Mat44F.initIdentity(),
        .distort = distort,
        .psf = .{ .pixel_box = .{} },
        .prep_psf = .{},
        .coord_sys = .opengl,
        .ideal_pixel_centers = undefined,
        .subpixel_center_map = .per_tile,
    };
}

test "fixed scalar and SIMD bounds recover the distorted triangle interior" {
    const outer_alloc = std.testing.allocator;
    var camera = initTestCullCameraManual(.{ .brown_con = .{
        .k1 = 1.0,
        .k2 = 0.0,
        .k3 = 0.0,
        .p1 = 0.0,
        .p2 = 0.0,
    } });
    camera.pixels_num = .{ 200, 200 };
    camera.principal_point_px = .{ 100, 100 };

    var coords = try initElemCoords(
        3,
        outer_alloc,
        .{ 110.0, 110.0, 120.0 },
        .{ 50.0, 150.0, 100.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer outer_alloc.free(coords.mem);
    var connect = try initSingleElemConnect(3, outer_alloc);
    defer connect.deinit(outer_alloc);

    const sensor = distortbounds.DistortBounds{
        .x_min = 0.0,
        .x_max = 200.0,
        .y_min = 0.0,
        .y_max = 200.0,
    };
    const bbox = (calcVisibleDistortBBox(
        .tri3,
        &camera,
        &coords,
        &connect,
        0,
        .{},
        0,
        sensor,
        1.0,
        null,
    )).?;
    const old_bbox = calcVisibleNodeBBoxTri3(
        .tri3,
        &camera,
        &coords,
        &connect,
        0,
    ).?;
    try std.testing.expectEqual(@as(i32, 112), old_bbox.x_min);
    try std.testing.expectEqual(@as(i32, 110), bbox.box_ints.x_min);
    const overlap = elemtilebinning.clipElemBBoxToTile(
        bbox.box_ints,
        bbox.box_floats,
        0,
        0,
        200,
        0,
        200,
    );
    try std.testing.expect(overlap.x_min <= 110 and overlap.x_max > 110);
    try std.testing.expect(overlap.y_min <= 100 and overlap.y_max > 100);
    const ideal = try camera.calcPinholeRasterPoint(110.5, 100.5);
    try std.testing.expect(ideal[0] > 110.0 and ideal[0] < 120.0);
    try std.testing.expect(ideal[1] > 50.0 and ideal[1] < 150.0);

    const rect = distortbounds.DistortBounds{
        .x_min = 110.0,
        .x_max = 120.0,
        .y_min = 50.0,
        .y_max = 150.0,
    };
    const scalar = distortbounds.sampleRectEdgesScalar(&camera, rect, 1.0);
    const simd = distortbounds.sampleRectEdgesSIMD(&camera, rect, 1.0);
    const bound_tol: F = if (F == f32) 1e-4 else 1e-10;
    try std.testing.expectApproxEqAbs(scalar.x_min, simd.x_min, bound_tol);
    try std.testing.expectApproxEqAbs(scalar.x_max, simd.x_max, bound_tol);
    try std.testing.expectApproxEqAbs(scalar.y_min, simd.y_min, bound_tol);
    try std.testing.expectApproxEqAbs(scalar.y_max, simd.y_max, bound_tol);
}

test "one-pixel fixed spacing resolves a smooth between-sample radial minimum" {
    var camera = initTestCullCameraManual(.{ .brown_con = .{
        .k1 = 0.3,
        .k2 = 0.0,
        .k3 = 0.0,
        .p1 = 0.0,
        .p2 = 0.0,
    } });
    camera.pixels_num = .{ 2000, 2000 };
    camera.principal_point_px = .{ 1000, 1000 };
    camera.pixels_size = .{ 0.001, 0.001 };
    const rect = distortbounds.DistortBounds{
        .x_min = 1600.0,
        .x_max = 1700.0,
        .y_min = 560.3,
        .y_max = 1560.3,
    };
    const scalar = distortbounds.sampleRectEdgesScalar(&camera, rect, 1.0);
    const simd = distortbounds.sampleRectEdgesSIMD(&camera, rect, 1.0);
    const exact_min: F = 1000.0 + 1000.0 * 0.6 * (1.0 + 0.3 * 0.6 * 0.6);
    const error_limit: F = if (F == f32) 0.002 else 0.0001;
    try std.testing.expect(scalar.x_min >= exact_min - error_limit);
    try std.testing.expect(scalar.x_min <= exact_min + error_limit);
    try std.testing.expectApproxEqAbs(scalar.x_min, simd.x_min, error_limit);
    try std.testing.expectEqual(
        @as(i32, 1664),
        boundIndMinSigned(scalar.x_min, 0),
    );
}

test "calcVisibleNodeBBoxTri3 on_screen" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 2.0, 4.0, 6.0 },
        .{ 2.0, 6.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0);
    try std.testing.expect(bbox != null);
}

test "calcVisibleNodeBBoxTri3 retains an element in the PSF halo" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);
    var coords = try initElemCoords(
        3,
        allocator,
        .{ -1.75, -1.75, -0.25 },
        .{ 2.0, 4.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    try std.testing.expect(
        calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0) == null,
    );
    const bbox = calcVisibleNodeBBoxTri3WithHalo(
        .tri3,
        &camera,
        &coords,
        &connect,
        0,
        2,
    ).?;
    try std.testing.expectEqual(@as(i32, -2), bbox.x_min);
    try std.testing.expect(bbox.x_max <= 0);
}

test "calcVisibleNodeBBoxTri3 uses the final pixel boundary for visibility" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);
    var coords = try initElemCoords(
        3,
        allocator,
        .{ 9.25, 9.25, 9.75 },
        .{ 2.0, 4.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0);
    try std.testing.expect(bbox != null);
    try std.testing.expectEqual(@as(i32, 9), bbox.?.x_min);
    try std.testing.expectEqual(@as(i32, 10), bbox.?.x_max);
}

test "calcVisibleNodeBBoxTri3 rejects an element beyond the final pixel boundary" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);
    var coords = try initElemCoords(
        3,
        allocator,
        .{ 10.0, 10.0, 10.5 },
        .{ 2.0, 4.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    try std.testing.expect(
        calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0) == null,
    );
}

test "calcVisibleNodeBBoxTri3 extends the final pixel boundary by the halo" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);
    var coords = try initElemCoords(
        3,
        allocator,
        .{ 10.25, 10.25, 11.75 },
        .{ 2.0, 4.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3WithHalo(
        .tri3,
        &camera,
        &coords,
        &connect,
        0,
        2,
    );
    try std.testing.expect(bbox != null);
    try std.testing.expectEqual(@as(i32, 10), bbox.?.x_min);
    try std.testing.expectEqual(@as(i32, 12), bbox.?.x_max);
}

test "calcVisibleNodeBBoxTri3 rejects an element beyond the halo boundary" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);
    var coords = try initElemCoords(
        3,
        allocator,
        .{ 12.0, 12.0, 12.5 },
        .{ 2.0, 4.0, 2.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    try std.testing.expect(
        calcVisibleNodeBBoxTri3WithHalo(
            .tri3,
            &camera,
            &coords,
            &connect,
            0,
            2,
        ) == null,
    );
}

test "calcVisibleNodeBBoxTri3 backface" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 2.0, 6.0, 4.0 },
        .{ 2.0, 2.0, 6.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0);
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxTri3 behind_camera" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 2.0, 4.0, 6.0 },
        .{ 2.0, 6.0, 2.0 },
        .{ -1.0, -1.0, -1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0);
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxTri3 noninvertible_z" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 100.0, 200.0, 100.0 },
        .{ 100.0, 100.0, 200.0 },
        .{ tol.culling.projective_z_min, 10.0, 10.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0);
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxHighOrd on_screen" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ -3.0, -1.0, 1.0, -2.0, 0.0, -1.0 },
        .{ -3.0, 1.0, -3.0, -1.0, -1.0, -3.0 },
        .{ 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxHighOrd(
        .tri6,
        &camera,
        &coords,
        &connect,
        0,
        .{},
    );
    try std.testing.expect(bbox != null);
}

test "calcVisibleNodeBBoxHighOrd backface" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ -3.0, 1.0, -1.0, -1.0, 0.0, -2.0 },
        .{ -3.0, -3.0, 1.0, -3.0, -1.0, -1.0 },
        .{ 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    const coords_clip = gatherElemNodeCoords(6, &coords, &connect, 0);
    const coords_ideal = projectClipToIdealRaster(6, &camera, coords_clip);
    try std.testing.expect(isHighOrdBackface(6, coords_ideal));
}

test "calcVisibleNodeBBoxHighOrd behind_camera" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ -3.0, 1.0, -1.0, -1.0, 0.0, -2.0 },
        .{ -3.0, -3.0, 1.0, -3.0, -1.0, -1.0 },
        .{ -1.0, -1.0, -1.0, -1.0, -1.0, -1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxHighOrd(
        .tri6,
        &camera,
        &coords,
        &connect,
        0,
        .{},
    );
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxHighOrd noninvertible_z" {
    const allocator = std.testing.allocator;
    const camera = try initTestCullCamera(allocator);
    defer camera.deinit(allocator);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ -0.5, 0.5, 0.0, 0.0, 0.25, -0.25 },
        .{ -0.5, -0.5, 0.5, -0.5, 0.0, 0.0 },
        .{ tol.culling.projective_z_min, 5.0, 5.0, 5.0, 5.0, 5.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxHighOrd(
        .tri6,
        &camera,
        &coords,
        &connect,
        0,
        .{},
    );
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxTri3 distorted_on_screen_shift" {
    const allocator = std.testing.allocator;
    const distort = cameramodels.DistortModel{
        .brown_con = .{
            .k1 = 0.05,
            .k2 = 0.0,
            .k3 = 0.0,
            .p1 = 0.0,
            .p2 = 0.0,
        },
    };
    var camera = initTestCullCameraManual(.{
        .brown_con = .{},
    });

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 1.0, 2.0, 3.0 },
        .{ 4.0, 6.0, 4.0 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox_none = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0).?;
    camera.distort = distort;
    const bbox_distorted = calcVisibleNodeBBoxTri3(.tri3, &camera, &coords, &connect, 0).?;

    try std.testing.expect(
        bbox_distorted.x_min != bbox_none.x_min or
            bbox_distorted.x_max != bbox_none.x_max or
            bbox_distorted.y_min != bbox_none.y_min or
            bbox_distorted.y_max != bbox_none.y_max,
    );
}

test "calcVisibleNodeBBoxTri3 distorted_off_screen_shift" {
    const allocator = std.testing.allocator;
    const distort = cameramodels.DistortModel{
        .brown_con = .{
            .k1 = 0.0,
            .k2 = 0.0,
            .k3 = 0.0,
            .p1 = 0.0,
            .p2 = 8.0,
        },
    };
    const camera_none = initTestCullCameraManual(.{
        .brown_con = .{},
    });
    const camera_distorted = initTestCullCameraManual(distort);

    var connect = try initSingleElemConnect(3, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        3,
        allocator,
        .{ 8.8, 9.0, 9.0 },
        .{ 4.5, 5.5, 4.5 },
        .{ 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox_none = calcVisibleNodeBBoxTri3(
        .tri3,
        &camera_none,
        &coords,
        &connect,
        0,
    );
    try std.testing.expect(bbox_none != null);
    const bbox_distorted = calcVisibleNodeBBoxTri3(
        .tri3,
        &camera_distorted,
        &coords,
        &connect,
        0,
    );
    try std.testing.expect(bbox_distorted == null);
}

test "high_order_distorted_hull_shift" {
    const distort = cameramodels.DistortModel{
        .brown_con = .{
            .k1 = 0.0,
            .k2 = 0.0,
            .k3 = 0.0,
            .p1 = 0.0,
            .p2 = 8.0,
        },
    };
    var camera = initTestCullCameraManual(.{
        .brown_con = .{},
    });
    const coords_clip = ElemCoords(6){
        .x = .{ 5.5, 6.5, 7.0, 6.0, 6.8, 6.2 },
        .y = .{ 4.0, 5.0, 4.0, 4.6, 4.6, 4.0 },
        .z = .{ 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
    };

    const hull_points_ideal = hulladaptive.HullAdaptive.buildPointsFromClip(
        6,
        &camera,
        coords_clip,
        .none,
    );
    const hull_ideal_raster = packHullPointsAsRasterCoords(6, hull_points_ideal);
    camera.distort = distort;
    const hull_distorted = distortIdealRasterCoords(6, &camera, hull_ideal_raster);

    var changed_coord = false;
    for (0..6) |nn| {
        if (@abs(hull_distorted.x[nn] - hull_ideal_raster.x[nn]) > 1e-9 or
            @abs(hull_distorted.y[nn] - hull_ideal_raster.y[nn]) > 1e-9)
        {
            changed_coord = true;
            break;
        }
    }

    try std.testing.expect(changed_coord);
}

test "calcVisibleNodeBBoxHighOrd distorted_off_screen_shift" {
    const allocator = std.testing.allocator;
    const distort = cameramodels.DistortModel{
        .brown_con = .{
            .k1 = 0.2,
            .k2 = 0.0,
            .k3 = 0.0,
            .p1 = 0.0,
            .p2 = 0.0,
        },
    };
    const camera_distorted = initTestCullCameraManual(distort);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ 3.5, 4.5, 4.5, 4.0, 4.5, 3.5 },
        .{ 4.0, 4.0, 5.0, 4.0, 4.5, 4.5 },
        .{ 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxHighOrd(
        .tri6,
        &camera_distorted,
        &coords,
        &connect,
        0,
        .{},
    );
    try std.testing.expect(bbox == null);
}

test "calcVisibleNodeBBoxHighOrd backface_uses_ideal_pinhole" {
    const allocator = std.testing.allocator;
    const distort = try cameramodels.DistortModel.init(.{
        .brown_con_ext = .{
            .k1 = -0.2,
            .k2 = 0.05,
            .k3 = 0.0,
            .k4 = 0.01,
            .k5 = 0.0,
            .k6 = 0.0,
            .p1 = 0.01,
            .p2 = -0.01,
        },
    });
    const camera = initTestCullCameraManual(distort);

    var connect = try initSingleElemConnect(6, allocator);
    defer connect.deinit(allocator);

    var coords = try initElemCoords(
        6,
        allocator,
        .{ -3.0, -1.0, 1.0, -2.0, 0.0, -1.0 },
        .{ -3.0, 1.0, -3.0, -1.0, -1.0, -3.0 },
        .{ 1.0, 1.0, 1.0, 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);

    const bbox = calcVisibleNodeBBoxHighOrd(
        .tri6,
        &camera,
        &coords,
        &connect,
        0,
        .{},
    );
    try std.testing.expect(bbox != null);
}

test "single-root hull modes select ideal binning bounds before distortion" {
    const allocator = std.testing.allocator;
    var coords = try initElemCoords(
        4,
        allocator,
        .{ -1.0, -1.0, 1.0, 1.0 },
        .{ -1.0, 1.0, 1.0, -1.0 },
        .{ 1.0, 1.0, 1.0, 1.0 },
    );
    defer allocator.free(coords.mem);
    var connect = try initSingleElemConnect(4, allocator);
    defer connect.deinit(allocator);
    const padded: rasterconfig.SingleRootHullConfig = .{
        .mode = .off,
        .nodal_bbox_padding_fraction = 0.25,
    };
    const pinhole = initTestCullCameraManual(.none);
    const bbox = calcVisibleNodeBBoxHighOrd(.quad4, &pinhole, &coords, &connect, 0, padded).?;
    try std.testing.expectEqual(@as(i32, 3), bbox.x_min);
    try std.testing.expectEqual(@as(i32, 7), bbox.x_max);
    try std.testing.expectEqual(@as(i32, 3), bbox.y_min);
    try std.testing.expectEqual(@as(i32, 7), bbox.y_max);

    const distorted = initTestCullCameraManual(.{ .brown_con = .{ .k1 = 2 } });
    const sensor: distortbounds.DistortBounds = .{
        .x_min = 0,
        .x_max = 10,
        .y_min = 0,
        .y_max = 10,
    };
    const adaptive = calcVisibleDistortBBox(.quad4, &distorted, &coords, &connect, 0, .{}, 0, sensor, 1, null).?;
    const binning_only = calcVisibleDistortBBox(
        .quad4,
        &distorted,
        &coords,
        &connect,
        0,
        .{ .mode = .on_binning_only },
        0,
        sensor,
        1,
        null,
    ).?;
    try std.testing.expectEqualDeep(adaptive, binning_only);
    const distorted_padded = calcVisibleDistortBBox(
        .quad4,
        &distorted,
        &coords,
        &connect,
        0,
        padded,
        0,
        sensor,
        1,
        null,
    ).?;
    const expected = distortbounds.sampleRectEdges(&distorted, .{
        .x_min = 3.5,
        .x_max = 6.5,
        .y_min = 3.5,
        .y_max = 6.5,
    }, 1);
    try std.testing.expectEqualDeep(expected, distorted_padded.box_floats);
}

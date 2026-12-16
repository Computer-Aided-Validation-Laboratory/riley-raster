// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const cameratypes = @import("../riley/zig/cameratypes.zig");
const meshtypes = @import("../riley/zig/meshtypes.zig");
const geometrykernels = @import("../riley/zig/geometrykernels.zig");
const riley = @import("../riley/zig/riley.zig");
const rasterconfig = @import("../riley/zig/rasterconfig.zig");
const rotation = @import("../riley/zig/rotation.zig");
const ndarray = @import("../riley/zig/ndarray.zig");
const shadertypes = @import("../riley/zig/shadertypes.zig");

pub const material_channels = [_]shadertypes.FuncChannel{
    .{ .builtin = .linear, .params = .{ .settings = .{ .linear = .{ .coeffs = .{ 0, 1, 0 } } } } },
    .{ .builtin = .linear, .params = .{ .settings = .{ .linear = .{ .coeffs = .{ 0, 0, 1 } } } } },
    .{ .builtin = .constant, .params = .{ .settings = .{ .constant = .{ .value = 1 } } } },
};

pub fn camera(size: [2]u32, focal_px: f64, principal: [2]f64) cameratypes.CameraInput {
    return .{
        .pixels_num = size,
        .pixels_size = .{ 1, 1 },
        .pos_world = .{ .vec = .{ 0, 0, 0 } },
        .roi_cent_world = .{ .vec = .{ 0, 0, -1 } },
        .rot_world = rotation.Rotation.init(0, 0, 0),
        .focal_length = focal_px,
        .principal_point_px = principal,
        .sub_sample = 1,
    };
}

pub fn parentNodes(comptime element: geometrykernels.MeshType) [element.getNodesNum()][2]f64 {
    return if (element == .tri3) .{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } } else geometrykernels.parentNodeCoords(element.getNodesNum());
}

pub fn render(
    alloc: std.mem.Allocator,
    io: std.Io,
    cameras: []const cameratypes.CameraInput,
    meshes: []const meshtypes.MeshInput,
    mode: rasterconfig.SolverMode,
) !ndarray.NDArray(f64) {
    return (try riley.raster(alloc, io, cameras, meshes, .{
        .save_strategy = .memory,
        .parallel = .{ .threads = 1 },
        .advanced = .{ .solver = .{ .mode = mode } },
    }, null)) orelse error.NoVerificationImage;
}

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");

const bench = @import("bench_multiroot_raster.zig");
const cameraops = @import("riley/zig/cameraframeops.zig");
const gk = @import("riley/zig/geometrykernels.zig");
const meshio = @import("riley/zig/meshio.zig");
const sceneops = @import("riley/zig/sceneops.zig");
const Rotation = @import("riley/zig/rotation.zig").Rotation;
const F = @import("riley/zig/buildconfig.zig").F;

const cylinder_root = "data/FE/cylinder/";
const cylinder_reference = cylinder_root ++ "cylinder_comp_out/";

pub fn main(init: std.process.Init) !void {
    return bench.run(init, loadCase);
}

fn loadCase(
    alloc: std.mem.Allocator,
    io: std.Io,
    args: bench.BenchArgs,
) !bench.MeshCase {
    const cylinder = args.scene == .cylinder;
    const mesh_type: gk.MeshType = switch (args.element_mix) {
        .quad4 => .quad4,
        .tri6 => .tri6,
        .quad8 => .quad8,
        .quad9 => .quad9,
        .mixed => return error.ExpectedMeshElementType,
    };
    const directory = if (cylinder) switch (mesh_type) {
        .tri6 => cylinder_reference,
        .quad4 => cylinder_root ++ "cylinder_quad4_out/",
        .quad8 => cylinder_root ++ "cylinder_quad8_out/",
        .quad9 => cylinder_root ++ "cylinder_quad9_out/",
        else => unreachable,
    } else try std.fmt.allocPrint(
        alloc,
        "data/bench/{s}_{s}/",
        .{ @tagName(mesh_type), @tagName(args.scene) },
    );
    const coords = try std.fs.path.join(alloc, &.{ directory, "coords.csv" });
    const connect = try std.fs.path.join(alloc, &.{ directory, "connect.csv" });
    const disp_paths = if (args.frame == .deformed) [3][]const u8{
        try std.fs.path.join(alloc, &.{ directory, "field_disp_x.csv" }),
        try std.fs.path.join(alloc, &.{ directory, "field_disp_y.csv" }),
        try std.fs.path.join(alloc, &.{ directory, "field_disp_z.csv" }),
    } else null;
    const data = try meshio.loadSimData(alloc, io, coords, connect, null, if (disp_paths) |*paths| paths else null);
    const disp = if (data.disp) |frames|
        try sceneops.selectFieldFrames(alloc, &frames, &.{frames.getTimeN() - 1})
    else
        null;
    const pixels = [2]u32{ args.width, args.height };
    const rotation = Rotation.init(0, 0, 0);
    var camera = bench.MeshCase{
        .mesh = .{
            .mesh_type = mesh_type,
            .coords = data.coords,
            .connect = data.connect,
            .disp = disp,
            .shaders = .{ .mono_direct = .{ .func = bench.checker } },
        },
        .camera = .{
            .pixels_num = pixels,
            .pixels_size = .{ 1, 1 },
            .pos_world = .{ .vec = .{ 0, 0, 5 + @sqrt(1.0 + 1.0 / (0.49 * 0.49)) } },
            .rot_world = rotation,
            .roi_cent_world = .{ .vec = .{ 0, 0, 5 } },
            .focal_length = @floatFromInt(@min(args.width, args.height)),
            .sub_sample = args.sub_sample,
        },
    };
    if (cylinder) {
        const reference = if (mesh_type == .tri6) data else try meshio.loadSimData(
            alloc,
            io,
            cylinder_reference ++ "coords.csv",
            cylinder_reference ++ "connect.csv",
            null,
            null,
        );
        const pitch = [2]F{ 3.45e-6, 3.45e-6 };
        const focal: F = 50e-3;
        camera.camera.pixels_size = pitch;
        camera.camera.focal_length = focal;
        camera.camera.roi_cent_world = sceneops.boundsCenter(&reference.coords);
        camera.camera.pos_world = cameraops.posFillFrameFromRot(&reference.coords, pixels, pitch, focal, rotation, 1.05);
    }
    return camera;
}

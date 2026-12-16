// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const geometrykernels = @import("../riley/zig/geometrykernels.zig");
const meshio = @import("../riley/zig/meshio.zig");
const sceneops = @import("../riley/zig/sceneops.zig");
const meshtypes = @import("../riley/zig/meshtypes.zig");
const fixture = @import("test_verif_render.zig");

fn makeMesh(
    element: geometrykernels.MeshType,
    coords: []f64,
    connectivity: []usize,
    value: f64,
) meshtypes.MeshInput {
    const count = element.getNodesNum();
    return .{
        .mesh_type = element,
        .coords = meshtypes.Coords.init(coords, coords.len / 3),
        .connect = meshtypes.Connect.init(connectivity, connectivity.len / count, count),
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = .{
            .builtin = .constant,
            .params = .{ .settings = .{ .constant = .{ .value = value } } },
        } } },
    };
}

pub fn run(allocator: std.mem.Allocator, io: std.Io) !void {
    try checkRabbitPair(.tri3, allocator, io);
    try checkRabbitPair(.tri6, allocator, io);
    try checkSeamAndWinding(allocator, io);
}

fn loadRabbit(
    comptime element: geometrykernels.MeshType,
    comptime model: []const u8,
    alloc: std.mem.Allocator,
    io: std.Io,
    value: f64,
) !meshtypes.MeshInput {
    const directory = "data/rabbits/" ++ model ++ "_" ++ @tagName(element) ++ "/";
    const data = try meshio.loadSimData(
        alloc,
        io,
        directory ++ "coords.csv",
        directory ++ "connectivity.csv",
        null,
        null,
    );
    return .{
        .mesh_type = element,
        .coords = data.coords,
        .connect = data.connect,
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = .{
            .builtin = .constant,
            .params = .{ .settings = .{ .constant = .{ .value = value } } },
        } } },
    };
}

fn checkRabbitPair(comptime other: geometrykernels.MeshType, allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const a = try loadRabbit(.tri3, "riley", alloc, io, 1);
    const b = try loadRabbit(other, "feebs", alloc, io, 0.5);
    const bounds = sceneops.boundsForCoords(&a.coords);
    const extent = @max(bounds.extent[0], bounds.extent[1]);
    for ([_]meshtypes.MeshInput{ a, b }, [_]f64{ 1, -1 }) |rabbit, side| {
        for (0..rabbit.coords.mat.rows_num) |i| {
            const x = rabbit.coords.mat.get(i, 0);
            const y = rabbit.coords.mat.get(i, 1);
            try std.testing.expectApproxEqAbs(@as(f64, 0), rabbit.coords.mat.get(i, 2), 1e-14);
            rabbit.coords.getVecSlice(i)[0] = (x - bounds.center[0] + side * 0.075 * bounds.extent[0]) / extent;
            rabbit.coords.getVecSlice(i)[1] = (y - bounds.center[1] - side * 0.10 * bounds.extent[1]) / extent;
            rabbit.coords.getVecSlice(i)[2] = -1;
        }
    }

    const depth_tolerance = buildconfig.config.tol.geometry.depth_buff_inv_z_cmp;
    const camera = fixture.camera(.{ 120, 60 }, 54, .{ 60, 30 });
    const mask_a = try fixture.render(alloc, io, &.{camera}, &.{a}, .singleroot);
    for ([_]f64{ 1e-3, 2 * depth_tolerance }) |gap| {
        for ([_]f64{ -1, 1 }) |sign| {
            var scratch = std.heap.ArenaAllocator.init(allocator);
            defer scratch.deinit();
            const local = scratch.allocator();
            const depth = 1 / (1 + sign * gap);
            for (0..b.coords.mat.rows_num) |i| b.coords.getVecSlice(i)[2] = -depth;
            const mask_b = try fixture.render(local, io, &.{camera}, &.{b}, .singleroot);
            const forward = try fixture.render(local, io, &.{camera}, &.{ a, b }, .singleroot);
            const reverse = try fixture.render(local, io, &.{camera}, &.{ b, a }, .singleroot);
            var overlap: usize = 0;
            for (mask_a.slice, mask_b.slice, forward.slice, reverse.slice) |ma, mb, f, r| {
                overlap += @intFromBool(ma != 0 and mb != 0);
                const expected = if (ma != 0 and (mb == 0 or sign < 0)) ma else mb;
                try std.testing.expectEqual(expected, f);
                try std.testing.expectEqual(expected, r);
            }
            try std.testing.expect(overlap > 10);
        }
    }
}

fn checkSeamAndWinding(allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const camera = fixture.camera(.{ 40, 32 }, 40, .{ 20, 16 });
    var coords = [_]f64{ -0.28, -0.27, -1, 0.23, -0.27, -1, 0.23, 0.23, -1, -0.28, 0.23, -1 };
    var connect = [_]usize{ 0, 1, 2, 0, 2, 3 };
    const mesh = makeMesh(.tri3, &coords, &connect, 1);
    const image = try fixture.render(alloc, io, &.{camera}, &.{mesh}, .singleroot);
    for (8..22) |y| {
        for (11..27) |x| {
            try std.testing.expectEqual(@as(f64, 1), image.get(&.{ 0, 0, 0, y, x }));
        }
    }
    connect = .{ 0, 2, 1, 0, 3, 2 };
    const reversed = try fixture.render(alloc, io, &.{camera}, &.{mesh}, .singleroot);
    for (reversed.slice) |value| try std.testing.expectEqual(@as(f64, 0), value);
}

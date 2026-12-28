// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
// --------------------------------------------------------------------------------------
const std = @import("std");
const luca = @import("luca");
const riley = @import("../riley/zig/riley.zig");
const F = @import("../riley/zig/buildconfig.zig").F;
const fixture = @import("../dev_support/fullfixtures.zig");
const tcfg = @import("../dev_support/testconfig.zig");
const common = @import("../dev_support/tests.zig");
const policy = @import("../dev_support/testpolicy.zig");

const Array = luca.lagomath.NDArray(F);
pub const Case = enum { hard_crease, smooth_seam };

pub fn goldDir(alloc: std.mem.Allocator, case: Case) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/cube_{s}", .{ policy.goldRoot(.full_uv_normals), @tagName(case) });
}

pub fn render(
    alloc: std.mem.Allocator,
    io: std.Io,
    scene: *const fixture.Scene1Prepared,
    case: Case,
    output_dir: ?[]const u8,
) !Array {
    const node_count = scene.coords.mat.rows_num;
    const elem_count = scene.connect.getElemsNum();
    const ids = try alloc.alloc(usize, elem_count * 3);
    const values = try Array.initFlat(alloc, &.{ 6 * node_count, 2 });
    @memset(values.slice, 0);
    const elemental = try Array.initFlat(alloc, &.{ elem_count, 3, 2 });

    // A planar UV chart per cube face. Adjacent faces share geometry but get
    // distinct charts. The same index table can group normals by face.
    for (0..elem_count) |ee| {
        const nodes = scene.connect.getElem(ee);
        const first = scene.coords.getVecSlice(nodes[0]);
        const second = scene.coords.getVecSlice(nodes[1]);
        const third = scene.coords.getVecSlice(nodes[2]);
        var axis: usize = 0;
        while (axis < 3 and (first[axis] != second[axis] or first[axis] != third[axis])) : (axis += 1) {}
        if (axis == 3) return error.NonPlanarCubeFace;
        const side: usize = @intFromBool(first[axis] > 0);
        const face = 2 * axis + side;
        for (nodes, 0..) |node, nn| {
            const point = scene.coords.getVecSlice(node);
            const idx = face * node_count + node;
            const u = std.math.clamp(0.5 + point[(axis + 1) % 3] / 0.02, 0, 1);
            const v = std.math.clamp(0.5 + point[(axis + 2) % 3] / 0.02, 0, 1);
            const uv = [2]F{ if (side == 0) u else 1 - u, v };
            ids[ee * 3 + nn] = idx;
            values.slice[idx * 2 ..][0..2].* = uv;
            elemental.slice[(ee * 3 + nn) * 2 ..][0..2].* = uv;
        }
    }
    const index_table = luca.IndexTable.init(ids, elem_count, 3);
    const uv_input: luca.UVInput = if (output_dir != null)
        .{ .elemental = elemental }
    else
        .{ .indexed = .{ .values = values, .connect = index_table } };

    const stages = [_]luca.ShaderPipeStageInput{
        .{ .shader = .{ .shader = .{ .func = .{
            .builtin = .checker,
            .coord_mode = .uv,
            .uvs = uv_input,
            .params = .{ .coord_scale = .{ 5, 4 }, .settings = .{ .checker = .{} } },
            .output_offset = 0.2,
        } }, .register_dest = .{ .kind = .channel, .index = 0 } } },
        .{ .shader = .{ .shader = .{ .func = .{
            .builtin = .lambertian_normal_z,
            .params = .{ .settings = .{ .lambertian_normal_z = .{ .coeffs = .{ 0.2, 0.8 } } } },
        } }, .register_dest = .{ .kind = .parameter, .index = 0 } } },
    };
    const mesh: luca.MeshInput = .{
        .mesh_type = .tri3,
        .coords = scene.coords,
        .connect = scene.connect,
        .disp = null,
        .normals = .{ .avg = if (case == .hard_crease) .{
            .connect = index_table,
            .groups_num = 6 * node_count,
        } else null },
        .shaders = .{ .mono_pipe = .{
            .stages = &stages,
            .resolver = .{ .modulate = .{
                .register_sources = &.{.{ .kind = .channel, .index = 0 }},
                .factor = .{ .kind = .parameter, .index = 0 },
            } },
        } },
    };
    var camera = scene.camera_input;
    camera.output_files = tcfg.GOLD_OUTPUT_FILES;
    var config = tcfg.getRasterConfig(if (output_dir != null) .gold_gen else .testing);
    config.validation = .full;
    config.save_strategy = if (output_dir != null) .both else .memory;
    return (try riley.raster(alloc, io, &.{camera}, &.{mesh}, config, output_dir)) orelse error.NoResult;
}

pub fn run(allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var scene = try fixture.prepareScene1(alloc, io);
    defer scene.deinit(alloc);

    const hard = try render(alloc, io, &scene, .hard_crease, null);
    const smooth = try render(alloc, io, &scene, .smooth_seam, null);
    var max_diff: F = 0;
    for (hard.slice, smooth.slice) |flat, average| max_diff = @max(max_diff, @abs(flat - average));
    try std.testing.expect(max_diff > 0.02);

    for ([_]Case{ .hard_crease, .smooth_seam }, [_]Array{ hard, smooth }) |case, image| {
        const dir = try goldDir(alloc, case);
        const gold = try common.findGoldPath(alloc, io, dir, 0, 0, 0, false);
        try common.compareNDArrayToGold(
            alloc,
            io,
            &image,
            0,
            0,
            0,
            1,
            gold,
            tcfg.FULL_GOLD_REL_TOL,
            tcfg.FULL_GOLD_ABS_TOL,
        );
    }
}

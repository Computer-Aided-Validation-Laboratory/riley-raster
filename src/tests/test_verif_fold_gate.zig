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
const csvio = @import("../riley/zig/csvio.zig");
const fieldtypes = @import("../riley/zig/fieldtypes.zig");
const geometrykernels = @import("../riley/zig/geometrykernels.zig");
const meshtypes = @import("../riley/zig/meshtypes.zig");
const shaderops = @import("../riley/zig/shaderops.zig");
const shadertypes = @import("../riley/zig/shadertypes.zig");
const rasterconfig = @import("../riley/zig/rasterconfig.zig");
const fixture = @import("test_verif_render.zig");

// verif/verif_f_cases.json: nominal moderate Case F strips, A/C at o15
// and B at o01. Roots come from analytic_strip_roots in
// verif/multiroot_population.py, ordered by positive camera depth.
// Probe kinds are miss, single hit, overlap hit, near-fold hit and near-fold miss.
// Geometry rows contain node count, family (1-based), direction (0 = front-to-front),
// focal scale and 27 world-coordinate entries with zero padding.
// Probe rows contain geometry index, probe kind, normalized ray, root count,
// and up to two analytic (depth, native xi, native eta) triples in depth order.
const geometry_path = "gold/verif/fold_gate_geometry.csv";
const probes_path = "gold/verif/fold_gate_probes.csv";
const probes_per_case = 5;
const sweep_geometry_path = "gold/verif/fold_sweep_geometry.csv";
const sweep_probes_path = "gold/verif/fold_sweep_probes.csv";
const probe_cols = 11;

pub fn run(allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const geometries = try csvio.loadScalarCsv2D(alloc, io, geometry_path);
    const probes = try csvio.loadScalarCsv2D(alloc, io, probes_path);
    try std.testing.expectEqualSlices(usize, &.{ 18, 31 }, geometries.dims);
    try std.testing.expectEqualSlices(usize, &.{ 18 * probes_per_case, 11 }, probes.dims);

    for (0..geometries.dims[0]) |index| {
        const geometry = geometries.slice[index * 31 ..][0..31];
        const rows = probes.slice[index * probes_per_case * 11 ..][0 .. probes_per_case * 11];
        const elements = [_]usize{ 6, 8, 9 };
        try std.testing.expectEqual(@as(f64, @floatFromInt(elements[index / 6])), geometry[0]);
        try std.testing.expectEqual(@as(f64, @floatFromInt(index / 2 % 3 + 1)), geometry[1]);
        try std.testing.expectEqual(@as(f64, @floatFromInt(index % 2)), geometry[2]);
        for (0..probes_per_case) |probe_index| {
            const row = rows[probe_index * 11 ..][0..11];
            try std.testing.expectEqual(@as(f64, @floatFromInt(index)), row[0]);
            try std.testing.expectEqual(@as(f64, @floatFromInt(probe_index)), row[1]);
            try std.testing.expectEqual(([_]f64{ 0, 1, 2, 2, 0 })[probe_index], row[4]);
            if (row[4] == 2) try std.testing.expect(row[5] < row[8]);
        }
        switch (@as(usize, @intFromFloat(geometry[0]))) {
            6 => try checkCase(.tri6, allocator, io, index, geometry, rows, 24),
            8 => try checkCase(.quad8, allocator, io, index, geometry, rows, 24),
            9 => try checkCase(.quad9, allocator, io, index, geometry, rows, 24),
            else => return error.InvalidFoldFixture,
        }
    }

    // Two polarities of the existing bilinear Quad4 fold. The fixed rays are
    // solved by eliminating v = w * (1 + 0.1*u) from the projected equations.
    for ([_]f64{ -1, 1 }, 18..) |polarity, index| {
        var geometry: [16]f64 = undefined;
        const focal: f64 = 100;
        geometry[3] = focal;
        for (fixture.parentNodes(.quad4), 0..) |point, i| {
            const u = point[0];
            const v = point[1];
            geometry[4 + 3 * i ..][0..3].* = .{
                20 * u * (v + 0.5) / focal, 20 * polarity * v / focal, -(1 + 0.1 * u),
            };
        }
        const rays = [_][2]f64{ .{ 0, 20 }, .{ 0.25, 5 }, .{ -0.5, -0.4 }, .{ -0.5, -0.01 }, .{ -0.5, 0.01 } };
        const expected_counts = [_]f64{ 0, 1, 2, 2, 0 };
        // The first miss uses w=0 and an out-of-range horizontal solution.
        var rows: [probes_per_case][11]f64 = @splat(@splat(0));
        for (rays, &rows, expected_counts) |ray, *row, expected_count| {
            const w = ray[0];
            const x = ray[1];
            row[2] = x / focal;
            row[3] = -20 * polarity * w / focal;
            const a = 0.1 * w;
            const b = w + 0.5 - 0.1 * x / 20;
            const c = -x / 20;
            const disc = b * b - 4 * a * c;
            var count: usize = 0;
            if (disc >= 0) {
                const roots: []const f64 = if (a == 0) &.{-c / b} else &.{ (-b - @sqrt(disc)) / (2 * a), (-b + @sqrt(disc)) / (2 * a) };
                for (roots) |u| {
                    const depth = 1 + 0.1 * u;
                    const v = w * depth;
                    if (@abs(u) > 1 or @abs(v) > 1) continue;
                    row[5 + count * 3 ..][0..3].* = .{ depth, u, v };
                    count += 1;
                }
            }
            if (count == 2 and row[5] > row[8]) std.mem.swap([3]f64, row[5..8], row[8..11]);
            row[4] = @floatFromInt(count);
            try std.testing.expectEqual(expected_count, row[4]);
        }
        try checkCase(.quad4, allocator, io, index, &geometry, @as(*[probes_per_case * 11]f64, @ptrCast(&rows)), 24);
    }
    try runSweep(alloc, allocator, io);
}

// Three additional geometries per element/family/facing combination.
// Two trailing geometry columns identify the zero-based source manifest row
// and variant: rotated, small focal-length view, or large distance view.
fn runSweep(data_alloc: std.mem.Allocator, allocator: std.mem.Allocator, io: std.Io) !void {
    const geometries = try csvio.loadScalarCsv2D(data_alloc, io, sweep_geometry_path);
    const probes = try csvio.loadScalarCsv2D(data_alloc, io, sweep_probes_path);
    try std.testing.expectEqualSlices(usize, &.{ 54, 33 }, geometries.dims);
    try std.testing.expectEqualSlices(usize, &.{ 1096, probe_cols }, probes.dims);
    var cursor: usize = 0;
    for (0..geometries.dims[0]) |index| {
        const geometry = geometries.slice[index * 33 ..][0..33];
        const elements = [_]usize{ 6, 8, 9 };
        try std.testing.expectEqual(@as(f64, @floatFromInt(elements[index / 18])), geometry[0]);
        try std.testing.expectEqual(@as(f64, @floatFromInt(index / 6 % 3 + 1)), geometry[1]);
        try std.testing.expectEqual(@as(f64, @floatFromInt(index / 3 % 2)), geometry[2]);
        try std.testing.expectEqual(@as(f64, @floatFromInt(index % 3 + 1)), geometry[32]);
        const first = cursor;
        var counts = [3]usize{ 0, 0, 0 };
        while (cursor < probes.dims[0]) : (cursor += 1) {
            const row = probes.slice[cursor * probe_cols ..][0..probe_cols];
            if (row[0] != @as(f64, @floatFromInt(index))) break;
            try std.testing.expectEqual(@as(f64, @floatFromInt(cursor - first)), row[1]);
            const root_count: usize = @intFromFloat(row[4]);
            try std.testing.expect(root_count <= 2);
            counts[root_count] += 1;
            if (root_count == 2) try std.testing.expect(row[5] < row[8]);
        }
        for (counts) |count| try std.testing.expect(count > 0);
        const rows = probes.slice[first * probe_cols .. cursor * probe_cols];
        errdefer std.debug.print("F sweep manifest row {d}, variant {d}\n", .{ geometry[31], geometry[32] });
        switch (@as(usize, @intFromFloat(geometry[0]))) {
            6 => try checkCase(.tri6, allocator, io, index, geometry, rows, 40),
            8 => try checkCase(.quad8, allocator, io, index, geometry, rows, 40),
            9 => try checkCase(.quad9, allocator, io, index, geometry, rows, 40),
            else => return error.InvalidFoldFixture,
        }
    }
    try std.testing.expectEqual(probes.dims[0], cursor);
}

fn checkCase(
    comptime element: geometrykernels.MeshType,
    allocator: std.mem.Allocator,
    io: std.Io,
    index: usize,
    geometry: []const f64,
    rows: []const f64,
    crop: u32,
) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const node_count = element.getNodesNum();
    const coords = try alloc.dupe(f64, geometry[4..][0 .. 3 * node_count]);
    var connect: [node_count]usize = undefined;
    const parents = fixture.parentNodes(element);
    var fields = try fieldtypes.Field.initAlloc(alloc, 1, node_count, 4);
    for (parents, &connect, 0..) |parent, *node, i| {
        node.* = i;
        fields.array.set(&.{ 0, i, 0 }, parent[0]);
        fields.array.set(&.{ 0, i, 1 }, parent[1]);
        fields.array.set(&.{ 0, i, 2 }, 1);
        fields.array.set(&.{ 0, i, 3 }, -coords[3 * i + 2]);
    }
    var stages: [1]shadertypes.ShaderPipeStageInput = undefined;
    const mesh: meshtypes.MeshInput = .{
        .mesh_type = element,
        .coords = meshtypes.Coords.init(coords, node_count),
        .connect = meshtypes.Connect.init(&connect, 1, node_count),
        .disp = null,
        .shaders = .{ .multifield_pipe = shaderops.identityMulti(4, .{ .nodal = .{ .field = fields } }, &stages) },
    };
    const cameras = try alloc.alloc(cameratypes.CameraInput, rows.len / probe_cols);
    const sample = crop / 2;
    const pixel_center = @as(f64, @floatFromInt(sample)) + 0.5;
    const focal = geometry[3];
    for (cameras, 0..) |*cam, i| {
        const row = rows[i * probe_cols ..][0..probe_cols];
        cam.* = fixture.camera(.{ crop, crop }, focal, .{ pixel_center - focal * row[2], pixel_center - focal * row[3] });
        cam.render_format = .{ .multifield = 4 };
    }
    for ([_]rasterconfig.SolverMode{ .multiroot_fast, .multiroot_robust }) |mode| {
        const image = try fixture.render(alloc, io, cameras, &.{mesh}, mode);
        for (0..cameras.len) |i| {
            const row = rows[i * probe_cols ..][0..probe_cols];
            const expected_hit = row[4] != 0;
            const hit = image.get(&.{ i, 0, 2, sample, sample }) != 0;
            errdefer std.debug.print("F fixture {d} probe {d} mode {s}, roots={d}, coverage={any}\n", .{
                index, i, @tagName(mode), row[4], hit,
            });
            try std.testing.expectEqual(expected_hit, hit);
            if (expected_hit) {
                try std.testing.expectApproxEqAbs(row[6], image.get(&.{ i, 0, 0, sample, sample }), 2e-7);
                try std.testing.expectApproxEqAbs(row[7], image.get(&.{ i, 0, 1, sample, sample }), 2e-7);
                try std.testing.expectApproxEqAbs(row[5], image.get(&.{ i, 0, 3, sample, sample }), 1e-9);
            }
        }
    }
}

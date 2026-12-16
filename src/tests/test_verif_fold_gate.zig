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

// Nominal moderate Case F strips, families A/C at o15 and B at o01.
// Geometry rows contain node count, family (1-based), direction (0 = front-to-front),
// focal scale and 27 world-coordinate entries with zero padding.
// Probe rows contain geometry index, probe kind, normalized ray, root count,
// and up to two analytic (depth, native xi, native eta) triples in depth order.
const geometry_path = "gold/verif/fold_gate_geometry.csv";
const probes_path = "gold/verif/fold_gate_probes.csv";
const probes_per_case = 5;

pub fn run(allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const geometries = try csvio.loadScalarCsv2D(alloc, io, geometry_path);
    const probes = try csvio.loadScalarCsv2D(alloc, io, probes_path);
    try std.testing.expectEqual([2]usize{ 18, 31 }, geometries.dims);
    try std.testing.expectEqual([2]usize{ 18 * probes_per_case, 11 }, probes.dims);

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
            6 => try checkCase(.tri6, allocator, io, index, geometry, rows),
            8 => try checkCase(.quad8, allocator, io, index, geometry, rows),
            9 => try checkCase(.quad9, allocator, io, index, geometry, rows),
            else => return error.InvalidFoldFixture,
        }
    }
}

fn checkCase(
    comptime element: geometrykernels.MeshType,
    allocator: std.mem.Allocator,
    io: std.Io,
    index: usize,
    geometry: []const f64,
    rows: []const f64,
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
    var cameras: [probes_per_case]cameratypes.CameraInput = undefined;
    const focal = geometry[3];
    for (&cameras, 0..) |*cam, i| {
        const row = rows[i * 11 ..][0..11];
        cam.* = fixture.camera(.{ 24, 24 }, focal, .{ 12.5 - focal * row[2], 12.5 - focal * row[3] });
        cam.render_format = .{ .multifield = 4 };
    }
    for ([_]rasterconfig.SolverMode{ .multiroot_fast, .multiroot_robust }) |mode| {
        const image = try fixture.render(alloc, io, &cameras, &.{mesh}, mode);
        for (0..probes_per_case) |i| {
            const row = rows[i * 11 ..][0..11];
            const expected_hit = row[4] != 0;
            const hit = image.get(&.{ i, 0, 2, 12, 12 }) != 0;
            errdefer std.debug.print("F fixture {d} probe {d} mode {s}, roots={d}, coverage={any}\n", .{
                index, i, @tagName(mode), row[4], hit,
            });
            try std.testing.expectEqual(expected_hit, hit);
            if (expected_hit) {
                try std.testing.expectApproxEqAbs(row[6], image.get(&.{ i, 0, 0, 12, 12 }), 1e-6);
                try std.testing.expectApproxEqAbs(row[7], image.get(&.{ i, 0, 1, 12, 12 }), 1e-6);
                try std.testing.expectApproxEqAbs(row[5], image.get(&.{ i, 0, 3, 12, 12 }), 1e-9);
            }
        }
    }
}

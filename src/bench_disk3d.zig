// SPDX-License-Identifier: MIT
//! Mesh-based preparation and deterministic reference-XYZ replay for snapped 3D disks.
const std = @import("std");
const builtin = @import("builtin");
const buildconfig = @import("riley/zig/buildconfig.zig");
const buildoptions = @import("riley/zig/buildoptions.zig");
const geometrykernels = @import("riley/zig/geometrykernels.zig");
const meshtypes = @import("riley/zig/meshtypes.zig");
const speckledisk3d = @import("riley/zig/speckledisk3d.zig");

// The standalone campaign build supplies these values; zig build uses its normal wrapper.
pub const build_options = struct {
    const campaign_options = @import("campaign_options");
    pub const values: buildoptions.Options = .{
        .precision = @field(buildoptions.Precision, campaign_options.precision),
        .simd = @field(buildoptions.SimdMode, campaign_options.simd),
        .enable_all_evaluators = true,
    };
};

const F = buildconfig.F;
const Bits = @Int(.unsigned, @bitSizeOf(F));
const Coord = [3]F;
const Mode = enum { bench, capture, check };
const Scene = enum { plate, curved };
const Case = struct {
    scene: Scene,
    cells: usize,
    cell_size: F,
    radius: F,
    jitter: F,
    occupancy: F,
    mesh_type: geometrykernels.MeshType = .tri3,
};
const cases = std.EnumArray(enum {
    plate_fixed,
    plate_sparse,
    plate_dense,
    curved_fixed,
    curved_sparse,
    curved_dense,
    plate_partial_fixed,
    plate_full_jitter,
    curved_partial_fixed,
    curved_full_jitter,
    warped_sparse,
    warped_dense,
    empty,
}, Case).init(.{
    .plate_fixed = .{ .scene = .plate, .cells = 6, .cell_size = 0.125, .radius = 0.04375, .jitter = 0, .occupancy = 1 },
    .plate_sparse = .{ .scene = .plate, .cells = 6, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 0.7 },
    .plate_dense = .{ .scene = .plate, .cells = 12, .cell_size = 0.0625, .radius = 0.021875, .jitter = 0.005, .occupancy = 1 },
    .curved_fixed = .{ .scene = .curved, .cells = 8, .cell_size = 0.125, .radius = 0.04375, .jitter = 0, .occupancy = 1 },
    .curved_sparse = .{ .scene = .curved, .cells = 8, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 0.7 },
    .curved_dense = .{ .scene = .curved, .cells = 14, .cell_size = 0.0625, .radius = 0.021875, .jitter = 0.005, .occupancy = 1 },
    .plate_partial_fixed = .{ .scene = .plate, .cells = 6, .cell_size = 0.125, .radius = 0.04375, .jitter = 0, .occupancy = 0.7 },
    .plate_full_jitter = .{ .scene = .plate, .cells = 6, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 1 },
    .curved_partial_fixed = .{ .scene = .curved, .cells = 8, .cell_size = 0.125, .radius = 0.04375, .jitter = 0, .occupancy = 0.7 },
    .curved_full_jitter = .{ .scene = .curved, .cells = 8, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 1 },
    .warped_sparse = .{ .scene = .curved, .cells = 6, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 0.7, .mesh_type = .quad4 },
    .warped_dense = .{ .scene = .curved, .cells = 8, .cell_size = 0.0625, .radius = 0.021875, .jitter = 0.005, .occupancy = 1, .mesh_type = .quad4 },
    // Zero occupancy is invalid; this positive occupancy yields no disks for the fixed seed.
    .empty = .{ .scene = .curved, .cells = 8, .cell_size = 0.125, .radius = 0.04375, .jitter = 0.01, .occupancy = 1e-12 },
});
const seed = 0xa511e9b3;
const scope = "snapped-disk3d-mesh-replay-v1";

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 4 and args.len != 5) return error.ExpectedModeCaseAndSide;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.UnknownMode;
    if (args.len != @as(usize, if (mode == .bench) 4 else 5)) return error.WrongArgumentCount;
    const case_id = std.meta.stringToEnum(@TypeOf(cases).Key, args[2]) orelse return error.UnknownCase;
    const side = try std.fmt.parseUnsigned(usize, args[3], 10);
    if (side < 16 or side > 1024 or side % 16 != 0) return error.InvalidSide;
    const case = cases.get(case_id);
    const params: speckledisk3d.Disk3DParams = .{
        .cell_size = case.cell_size,
        .radius = case.radius,
        .jitter = case.jitter,
        .occupancy = case.occupancy,
        .seed = seed,
    };
    const io = init.io;
    const coords, const connect = try makeMesh(alloc, case);
    const replay_len = side * side;
    const extra = if (mode == .bench) 0 else coords.mem.len / 3 + connect.table_mem.len;
    const input = try alloc.alloc(Coord, replay_len + extra);
    fillReplay(input[0..replay_len], side, case.cells, &coords, &connect);
    if (extra != 0) fillEdges(input[replay_len..], &coords, &connect);
    const output = try alloc.alloc(Bits, input.len);
    @memset(output, 0);
    std.mem.doNotOptimizeAway(output);

    var outer = std.heap.ArenaAllocator.init(init.gpa);
    defer outer.deinit();
    const setup_start = std.Io.Timestamp.now(io, .awake);
    const prepared = blk: {
        var scratch = std.heap.ArenaAllocator.init(init.gpa);
        defer scratch.deinit();
        break :blk try speckledisk3d.Prepared.init(outer.allocator(), scratch.allocator(), params, case.mesh_type, &coords, &connect);
    };
    const setup_ns = setup_start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds;
    const eval_start = std.Io.Timestamp.now(io, .awake);
    replay(&prepared, input, output);
    const eval_ns = eval_start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds;

    const bytes = std.mem.sliceAsBytes(output);
    if (mode == .capture) {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[4], .data = bytes });
    } else if (mode == .check) {
        const expected = try std.Io.Dir.cwd().readFileAlloc(io, args[4], alloc, .limited(bytes.len + 1));
        if (expected.len != bytes.len) return error.ReferenceLengthMismatch;
        for (output, 0..) |actual, index| {
            const offset = index * @sizeOf(Bits);
            const want: Bits = @bitCast(expected[offset..][0..@sizeOf(Bits)].*);
            if (actual != want) {
                std.debug.print("{s}:{d} XYZ={any} expected={x} actual={x}\n", .{ args[2], index, input[index], want, actual });
                return error.SampleBitsDiffer;
            }
        }
    }
    var foreground_samples: usize = 0;
    if (mode != .bench) {
        const foreground: Bits = @bitCast(params.foreground);
        const background: Bits = @bitCast(params.background);
        for (output) |bits| {
            if (bits == foreground) foreground_samples += 1 else if (bits != background) return error.UnexpectedSample;
        }
        if (case_id == .empty and foreground_samples != 0) return error.ExpectedEmptyPattern;
    }
    const coords_hash = hash(std.mem.sliceAsBytes(input));
    const samples_hash = hash(bytes);
    const json = try std.json.Stringify.valueAlloc(alloc, .{
        .scope = scope,
        .mode = @tagName(mode),
        .case = @tagName(case_id),
        .scene = @tagName(case.scene),
        .side = side,
        .factors = case,
        .seed = seed,
        .mesh_type = @tagName(case.mesh_type),
        .elements = connect.getElemsNum(),
        .nodes = coords.mem.len / 3,
        .mesh_coords_hash = hash(std.mem.sliceAsBytes(coords.mem)),
        .mesh_connect_hash = hash(std.mem.sliceAsBytes(connect.table_mem)),
        .samples = input.len,
        .edge_samples = extra,
        .foreground_samples = if (mode == .bench) null else foreground_samples,
        .coords_hash = coords_hash,
        .samples_hash = samples_hash,
        .replay_coords_hash = if (extra == 0) coords_hash else hash(std.mem.sliceAsBytes(input[0..replay_len])),
        .replay_samples_hash = if (extra == 0) samples_hash else hash(std.mem.sliceAsBytes(output[0..replay_len])),
        .setup_ns = if (mode == .bench) setup_ns else null,
        .eval_ns = if (mode == .bench) eval_ns else null,
        .build = .{
            .zig = builtin.zig_version_string,
            .precision = @typeName(F),
            .simd = @tagName(buildconfig.default_simd),
            .simd_width = buildconfig.SimdWidth,
            .optimize = @tagName(builtin.mode),
            .arch = @tagName(builtin.cpu.arch),
            .cpu = builtin.cpu.model.name,
            .os = @tagName(builtin.os.tag),
            .endian = @tagName(builtin.cpu.arch.endian()),
        },
    }, .{});
    try std.Io.File.stdout().writeStreamingAll(io, json);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn makeMesh(alloc: std.mem.Allocator, case: Case) !struct { meshtypes.Coords, meshtypes.Connect } {
    const count = case.cells;
    const stride = count + 1;
    const coords = try meshtypes.Coords.initAlloc(alloc, stride * stride);
    const triangle = case.mesh_type == .tri3;
    const elems = if (triangle) 2 * count * count else count * count;
    const connect = try meshtypes.Connect.initAlloc(alloc, elems, case.mesh_type.getNodesNum());
    for (0..stride) |row| {
        const y = 2 * (@as(F, @floatFromInt(row)) / @as(F, @floatFromInt(count))) - 1;
        for (0..stride) |col| {
            const x = 2 * (@as(F, @floatFromInt(col)) / @as(F, @floatFromInt(count))) - 1;
            const tilt = 0.125 * x - 0.25 * y;
            const z = switch (case.scene) {
                .plate => tilt,
                .curved => tilt + 0.45 * x * x + 0.30 * y * y + 0.2 * x * y,
            };
            coords.getVecSlice(row * stride + col)[0..3].* = .{ x, y, z };
            if (row == count or col == count) continue;
            const node = row * stride + col;
            const cell = row * count + col;
            if (triangle) {
                connect.getElem(2 * cell)[0..3].* = .{ node, node + 1, node + stride + 1 };
                connect.getElem(2 * cell + 1)[0..3].* = .{ node, node + stride + 1, node + stride };
            } else {
                connect.getElem(cell)[0..4].* = .{ node, node + 1, node + stride + 1, node + stride };
            }
        }
    }
    return .{ coords, connect };
}

fn fillReplay(input: []Coord, side: usize, cells: usize, coords: *const meshtypes.Coords, connect: *const meshtypes.Connect) void {
    const tile = 16;
    const scale = @as(F, @floatFromInt(cells)) / @as(F, @floatFromInt(side));
    const triangle = connect.getNodesPerElem() == 3;
    var index: usize = 0;
    for (0..side / tile) |tile_y| {
        for (0..side / tile) |tile_x| {
            for (0..tile) |row| {
                const v = (@as(F, @floatFromInt(tile_y * tile + row)) + 0.5) * scale;
                const cell_y: usize = @intFromFloat(v);
                const y = v - @floor(v);
                for (0..tile) |col| {
                    const u = (@as(F, @floatFromInt(tile_x * tile + col)) + 0.5) * scale;
                    const cell_x: usize = @intFromFloat(u);
                    const x = u - @floor(u);
                    const cell = cell_y * cells + cell_x;
                    const weights: [4]F = if (!triangle)
                        .{ (1 - x) * (1 - y), x * (1 - y), x * y, (1 - x) * y }
                    else if (x >= y) .{ 1 - x, x - y, y, 0 } else .{ 1 - y, x, y - x, 0 };
                    const elem = if (triangle) 2 * cell + @intFromBool(x < y) else cell;
                    input[index] = @splat(0);
                    for (connect.getElem(elem), weights[0..connect.getNodesPerElem()]) |node, weight| {
                        const xyz = coords.getVecSlice(node);
                        for (0..3) |axis| input[index][axis] += weight * xyz[axis];
                    }
                    index += 1;
                }
            }
        }
    }
}

fn fillEdges(input: []Coord, coords: *const meshtypes.Coords, connect: *const meshtypes.Connect) void {
    const nodes = coords.mem.len / 3;
    for (input[0..nodes], 0..) |*xyz, node| xyz.* = coords.getVecSlice(node)[0..3].*;
    for (0..connect.getElemsNum()) |elem| {
        const face = connect.getElem(elem);
        for (face, 0..) |node, edge| {
            const a = coords.getVecSlice(node);
            const b = coords.getVecSlice(face[(edge + 1) % face.len]);
            for (0..3) |axis| input[nodes + face.len * elem + edge][axis] = (a[axis] + b[axis]) * 0.5;
        }
    }
}

noinline fn replay(prepared: *const speckledisk3d.Prepared, input: []const Coord, output: []Bits) void {
    for (input, output) |xyz, *dst| dst.* = @bitCast(prepared.sample(xyz));
}

fn hash(bytes: []const u8) [32]u8 {
    var digest: [std.crypto.hash.Blake3.digest_length]u8 = undefined;
    std.crypto.hash.Blake3.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest[0..16].*, .lower);
}

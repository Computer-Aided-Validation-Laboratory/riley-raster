// SPDX-License-Identifier: MIT
//! Evaluator-only replay of deterministic reference XYZ, in tile/raster order.
const std = @import("std");
const builtin = @import("builtin");
const speckle3d = @import("riley/zig/speckle3d.zig");
const buildconfig = @import("riley/zig/buildconfig.zig");
const buildoptions = @import("riley/zig/buildoptions.zig");
const campaign_options = @import("campaign_options");

pub const build_options = struct {
    pub const values: buildoptions.Options = .{
        .precision = @field(buildoptions.Precision, campaign_options.precision),
        .simd = @field(buildoptions.SimdMode, campaign_options.simd),
        .enable_all_evaluators = true,
    };
};

const F = buildconfig.F;
const Bits = @Int(.unsigned, @bitSizeOf(F));
const Coord = [3]F;
const Lattice = if (@hasDecl(speckle3d, "GradientLattice")) speckle3d.GradientLattice else void;
const lattice_byte_budget = 8 * 1024 * 1024;
const Scene = enum { plate, sphere };
const Mode = enum { bench, capture, check };
const Case = struct { scene: Scene, params: speckle3d.Perlin3DParams };
const cases = std.EnumArray(enum { plate_hard, plate_soft, sphere_hard, sphere_soft }, Case).init(.{
    .plate_hard = .{ .scene = .plate, .params = .{ .cell_size = 0.25, .transition_width = 0 } },
    .plate_soft = .{ .scene = .plate, .params = .{ .cell_size = 0.61, .transition_width = 0.22, .threshold = 0.11, .seed = 7 } },
    .sphere_hard = .{ .scene = .sphere, .params = .{ .cell_size = 0.053, .transition_width = 0, .threshold = -0.09 } },
    .sphere_soft = .{ .scene = .sphere, .params = .{ .cell_size = 0.02, .transition_width = 0.32, .threshold = 0.04, .seed = 13, .foreground = 0.83, .background = 0.16 } },
});

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len < 5) return error.ExpectedModeEvaluatorCaseAndSide;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.UnknownMode;
    const case_id = std.meta.stringToEnum(@TypeOf(cases).Key, args[3]) orelse return error.UnknownCase;
    const side = try std.fmt.parseUnsigned(usize, args[4], 10);
    if (side < 16 or side > 4096 or side % 16 != 0) return error.InvalidSide;
    if (args.len != @as(usize, if (mode == .bench) 5 else 6)) return error.WrongArgumentCount;
    const case = cases.get(case_id);
    const params: speckle3d.Speckle3DParams = .{ .perlin = case.params };
    try params.validate();
    const prepared = params.prepare();
    const coords = try alloc.alloc(Coord, side * side + edge_count);
    const replay_len = fillReplay(coords, side, case.scene);
    const len = if (mode == .bench) replay_len else replay_len + edge_count;
    if (mode != .bench) fillEdges(coords[replay_len..len], case.params.cell_size);
    var max_abs: f64 = 0;
    for (coords[0..len]) |xyz| {
        for (xyz) |axis| max_abs = @max(max_abs, @abs(axis));
    }
    try speckle3d.validateReferenceRange(params, max_abs);
    const input = coords[0..len];
    const output = try alloc.alloc(Bits, len);
    // Fault in output pages before starting the clock. The sink keeps the pre-touch live.
    @memset(output, 0);
    std.mem.doNotOptimizeAway(output);

    const evaluate = selectEvaluator(args[2], false) orelse return error.UnknownEvaluator;
    const timed_len = if (isContainedLattice(args[2])) replay_len else len;
    const evaluate_edges = if (timed_len < len) selectEvaluator(args[2], true) else null;
    const io = init.io;
    var lattice: ?Lattice = null;
    var lattice_bytes: ?usize = null;
    var lattice_build_ns: ?i96 = null;
    if (comptime Lattice != void) {
        if (isLattice(args[2])) {
            var min = input[0];
            var max = input[0];
            for (input[1..replay_len]) |xyz| {
                inline for (0..3) |axis| {
                    min[axis] = @min(min[axis], xyz[axis]);
                    max[axis] = @max(max[axis], xyz[axis]);
                }
            }
            const build_start = std.Io.Timestamp.now(io, .awake);
            const layout = std.meta.stringToEnum(Lattice.Layout, latticeLayoutName(args[2])) orelse return error.UnknownEvaluator;
            lattice = try Lattice.initWith(alloc, layout, &prepared, min, max, lattice_byte_budget) orelse return error.LatticeExceedsReplayBudget;
            lattice_build_ns = build_start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds;
            lattice_bytes = lattice.?.byteSize();
        }
    }
    defer if (comptime Lattice != void) {
        if (lattice) |*table| table.deinit(alloc);
    };
    const start = std.Io.Timestamp.now(io, .awake);
    const lattice_ptr = if (lattice) |*table| table else null;
    evaluate(&prepared, lattice_ptr, input[0..timed_len], output[0..timed_len]);
    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds;

    // The timed replay supplied the bounds. Edge cases intentionally run checked.
    if (evaluate_edges) |checked| checked(&prepared, lattice_ptr, input[timed_len..], output[timed_len..]);
    const bytes = std.mem.sliceAsBytes(output);
    if (mode == .capture) {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[5], .data = bytes });
    } else if (mode == .check) {
        const expected = try std.Io.Dir.cwd().readFileAlloc(io, args[5], alloc, .limited(bytes.len + 1));
        if (expected.len != bytes.len) return error.ReferenceLengthMismatch;
        for (output, 0..) |actual, index| {
            const offset = index * @sizeOf(Bits);
            const want: Bits = @bitCast(expected[offset..][0..@sizeOf(Bits)].*);
            if (actual != want) {
                std.debug.print("{s}:{d} XYZ={any} expected={x} actual={x}\n", .{ args[3], index, input[index], want, actual });
                return error.SampleBitsDiffer;
            }
        }
    }
    const json = try std.json.Stringify.valueAlloc(alloc, .{
        .scope = "xyz-replay-evaluator-v1",
        .mode = @tagName(mode),
        .evaluator = args[2],
        .case = @tagName(case_id),
        .scene = @tagName(case.scene),
        .side = side,
        .params = case.params,
        .samples = len,
        .edge_samples = len - replay_len,
        .coords_hash = hash(std.mem.sliceAsBytes(input)),
        .samples_hash = hash(bytes),
        .replay_coords_hash = if (mode != .bench) hash(std.mem.sliceAsBytes(input[0..replay_len])) else null,
        .replay_samples_hash = if (mode != .bench) hash(std.mem.sliceAsBytes(output[0..replay_len])) else null,
        .eval_ns = if (mode == .bench) elapsed else null,
        .lattice_bytes = lattice_bytes,
        .lattice_build_ns = lattice_build_ns,
        .build = .{
            .zig = builtin.zig_version_string,
            .precision = @typeName(F),
            .simd = @tagName(buildconfig.default_simd),
            .simd_width = buildconfig.SimdWidth,
            .experimental = buildconfig.enable_all_evaluators,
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

const Evaluate = *const fn (*const speckle3d.Prepared, ?*const Lattice, []const Coord, []Bits) void;

fn isLattice(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "lattice_");
}

const contained_suffix = "_contained";

fn isContainedLattice(name: []const u8) bool {
    return isLattice(name) and std.mem.endsWith(u8, name, contained_suffix);
}

fn latticeLayoutName(name: []const u8) []const u8 {
    return if (isContainedLattice(name)) name[0 .. name.len - contained_suffix.len] else name;
}

fn selectEvaluator(name: []const u8, checked: bool) ?Evaluate {
    inline for (campaign_options.evaluators) |tag| {
        if (std.mem.eql(u8, name, tag)) {
            if (comptime isContainedLattice(tag)) {
                const layout_name = comptime latticeLayoutName(tag);
                return if (checked) evaluatePacket(layout_name, false) else evaluatePacket(layout_name, true);
            }
            return evaluatorFor(tag);
        }
    }
    return null;
}

fn evaluatorFor(comptime tag: []const u8) Evaluate {
    if (comptime std.mem.eql(u8, tag, "production")) return evaluateScalar(null);
    if (comptime std.mem.startsWith(u8, tag, "packet_") or isLattice(tag)) return evaluatePacket(tag, false);
    if (comptime @hasDecl(speckle3d, "Evaluator") and @hasDecl(speckle3d.Prepared, "sampleWith")) {
        return evaluateScalar(tag);
    }
    if (comptime std.mem.eql(u8, tag, "baseline")) return evaluateScalar(null);
    @compileError("Evaluator API unavailable for " ++ tag);
}

fn evaluateScalar(comptime evaluator: ?[]const u8) Evaluate {
    return struct {
        noinline fn run(prepared: *const speckle3d.Prepared, _: ?*const Lattice, coords: []const Coord, output: []Bits) void {
            for (coords, output) |xyz, *dst| {
                const sample = if (evaluator) |tag|
                    prepared.sampleWith(@field(speckle3d.Evaluator, tag), xyz)
                else
                    prepared.sample(xyz);
                dst.* = @bitCast(sample);
            }
        }
    }.run;
}

fn evaluatePacket(comptime evaluator: []const u8, comptime contained: bool) Evaluate {
    return struct {
        const lanes = buildconfig.SimdWidth;
        const V = @Vector(lanes, F);
        const Mask = @Vector(lanes, bool);
        fn sample(prepared: *const speckle3d.Prepared, lattice: ?*const Lattice, coords: [3]V, active: Mask) V {
            if (comptime isLattice(evaluator)) {
                const layout = @field(Lattice.Layout, evaluator);
                return if (contained)
                    lattice.?.samplePacketContained(layout, lanes, coords, active)
                else
                    lattice.?.samplePacket(layout, lanes, coords, active);
            }
            return prepared.samplePacketWith(@field(speckle3d.PacketEvaluator, evaluator), lanes, coords, active);
        }

        noinline fn run(prepared: *const speckle3d.Prepared, lattice: ?*const Lattice, coords: []const Coord, output: []Bits) void {
            const full = coords.len - coords.len % lanes;
            var start: usize = 0;
            while (start < full) : (start += lanes) {
                const xyz = coords[start..][0..lanes];
                var packet: [3]V = undefined;
                inline for (0..3) |axis| {
                    inline for (0..lanes) |lane| packet[axis][lane] = xyz[lane][axis];
                }
                const values = sample(prepared, lattice, packet, @as(Mask, @splat(true)));
                output[start..][0..lanes].* = @bitCast(values);
            }
            if (start < coords.len) {
                var packet: [3][lanes]F = @splat(@as([lanes]F, @splat(0)));
                var active: [lanes]bool = @splat(false);
                for (coords[start..], 0..) |xyz, lane| {
                    inline for (0..3) |axis| packet[axis][lane] = xyz[axis];
                    active[lane] = true;
                }
                const values: [lanes]Bits = @bitCast(sample(prepared, lattice, .{
                    packet[0], packet[1], packet[2],
                }, active));
                @memcpy(output[start..], values[0 .. coords.len - start]);
            }
        }
    }.run;
}

fn fillReplay(coords: []Coord, side: usize, scene: Scene) usize {
    const tile = 16;
    const scale = 2 / @as(F, @floatFromInt(side));
    var count: usize = 0;
    for (0..side / tile) |tile_y| {
        for (0..side / tile) |tile_x| {
            for (0..tile) |row| {
                const v = (@as(F, @floatFromInt(tile_y * tile + row)) + 0.5) * scale - 1;
                for (0..tile) |col| {
                    const u = (@as(F, @floatFromInt(tile_x * tile + col)) + 0.5) * scale - 1;
                    coords[count] = switch (scene) {
                        .plate => .{ 20 * u, 20 * v, 1.7 * u - 2.3 * v + 0.013 },
                        .sphere => xyz: {
                            const r2 = u * u + v * v;
                            if (r2 >= 1) continue;
                            break :xyz .{ u, v, @sqrt(1 - r2) - 0.375 };
                        },
                    };
                    count += 1;
                }
            }
        }
    }
    return count;
}

const face_cells = [_]F{ -0x1p15, -257, -2, -1, 0, 1, 2, 257, 0x1p15 };
const edge_count = 6 + 2 * 3 * 3 * face_cells.len;

fn fillEdges(coords: []Coord, cell_size: F) void {
    coords[0..6].* = .{
        .{ 0, 0, 0 },
        .{ -0.0, -0.0, -0.0 },
        .{ -cell_size, cell_size, 2 * cell_size },
        .{ 0.5 * cell_size, -0.5 * cell_size, 0.5 * cell_size },
        .{ -0.5 * cell_size, 0.5 * cell_size, -0.5 * cell_size },
        .{ 0x1p18 * cell_size, -0x1p18 * cell_size, 0x1p18 * cell_size },
    };
    var next: usize = 6;
    for (0..3) |axis| {
        for (face_cells) |cell| {
            const face = cell * cell_size;
            for ([_]F{ std.math.nextAfter(F, face, -std.math.inf(F)), face, std.math.nextAfter(F, face, std.math.inf(F)) }) |pos| {
                // Both lattice-edge and general face intersections.
                coords[next] = .{ -cell_size, 0, cell_size };
                coords[next + 1] = .{ 0.375 * cell_size, -0.625 * cell_size, 0.1875 * cell_size };
                coords[next][axis] = pos;
                coords[next + 1][axis] = pos;
                next += 2;
            }
        }
    }
}

fn hash(bytes: []const u8) [32]u8 {
    var digest: [16]u8 = undefined;
    std.crypto.hash.Blake3.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

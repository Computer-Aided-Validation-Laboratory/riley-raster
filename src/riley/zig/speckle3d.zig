// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
//! Procedural speckles in reference-mesh XYZ, with optional mesh-static gradient storage.
const std = @import("std");
const builtin = @import("builtin");
const F = @import("buildconfig.zig").F;
const speckleconfig = @import("speckleconfig.zig");
const speckledisk3d = @import("speckledisk3d.zig");
const speckleops = @import("speckleops.zig");

pub const Evaluator = enum { cell_hash, gradient_lattice };

pub const Sampler = union(enum) {
    cell_hash: Prepared,
    gradient_lattice: GradientLattice,
    disk: *const speckledisk3d.Prepared,

    pub fn sample(self: *const Sampler, coords: [3]F) F {
        return switch (self.*) {
            .disk => |disk| disk.sample(coords),
            inline else => |*sampler| sampler.sample(coords),
        };
    }

    pub fn samplePacket(self: *const Sampler, comptime lanes: usize, coords: [3]@Vector(lanes, F), active: @Vector(lanes, bool)) @Vector(lanes, F) {
        return switch (self.*) {
            .disk => |disk| blk: {
                const mask: [lanes]bool = active;
                const x: [lanes]F = coords[0];
                const y: [lanes]F = coords[1];
                const z: [lanes]F = coords[2];
                var values: [lanes]F = @splat(0);
                for (0..lanes) |lane| {
                    if (mask[lane]) values[lane] = disk.sample(.{ x[lane], y[lane], z[lane] });
                }
                break :blk values;
            },
            inline else => |*sampler| sampler.samplePacket(lanes, coords, active),
        };
    }
};

pub const Perlin3DParams = struct {
    /// Lattice spacing in reference-mesh units. Must resolve at the mesh's distance from the origin.
    cell_size: F,
    seed: u32 = speckleconfig.default_seed,
    threshold: F = 0,
    transition_width: F = speckleconfig.default_perlin_transition_width,
    foreground: F = 0,
    background: F = 1,
};

pub const Speckle3DParams = union(enum) {
    perlin: Perlin3DParams,
    disk: speckledisk3d.Disk3DParams,

    pub fn validate(self: Speckle3DParams) !void {
        switch (self) {
            .perlin => |params| {
                if (!std.math.isFinite(params.cell_size) or params.cell_size <= 0)
                    return error.InvalidSpeckleCellSize;
                try speckleops.validatePerlinControls(params.threshold, params.transition_width);
                try speckleops.validateColors(params.foreground, params.background);
                try speckleops.validateColorContrast(params.foreground, params.background);
            },
            .disk => |params| try params.validate(),
        }
    }

    /// Prepare validated Perlin parameters.
    pub fn prepare(self: Speckle3DParams) Prepared {
        const params = self.perlin;
        return .{
            .cell_size = params.cell_size,
            .seed = params.seed,
            .threshold = params.threshold,
            .transition_width = params.transition_width,
            .background = params.background,
            .color_delta = params.foreground - params.background,
        };
    }
};

/// Validate the coordinate-resolution contract for Perlin sampling.
pub fn validateReferenceRange(params: Speckle3DParams, max_abs_coord: f64) !void {
    const cell_size = params.perlin.cell_size;
    if (!std.math.isFinite(cell_size) or cell_size <= 0) return error.InvalidSpeckleCellSize;

    // Leave at least two fractional bits in cell units at the renderer's coordinate precision.
    const max_abs_cell = 0.25 / std.math.floatEps(F);
    if (max_abs_coord > std.math.floatMax(F) or max_abs_coord / cell_size > max_abs_cell)
        return error.Speckle3DCoordinateRange;
}

const PacketBackend = enum { avx2, avx512 };

fn packetBackend(comptime lanes: usize) ?PacketBackend {
    const cpu = builtin.cpu;
    if (cpu.arch != .x86_64 or lanes * @bitSizeOf(F) != 512) return null;
    const hash_lanes = std.simd.suggestVectorLength(u64);
    if (hash_lanes == 8 and cpu.hasAll(.x86, &.{ .avx512dq, .avx512vpopcntdq })) return .avx512;
    if (hash_lanes == 4 and cpu.model == &std.Target.x86.cpu.x86_64_v3 and cpu.has(.x86, .avx2)) return .avx2;
    return null;
}

pub const Prepared = struct {
    cell_size: F,
    seed: u32,
    threshold: F,
    transition_width: F,
    background: F,
    color_delta: F,

    /// Coordinates are in undeformed mesh units, relative to the XYZ origin.
    /// The reference-coordinate range must have passed `validateReferenceRange`.
    pub fn sample(self: *const Prepared, coords: [3]F) F {
        const x = splitAxis(coords[0], self.cell_size, 0x9e3779b185ebca87);
        const y = splitAxis(coords[1], self.cell_size, 0xc2b2ae3d27d4eb4f);
        const z = splitAxis(coords[2], self.cell_size, 0x165667b19e3779f9);
        const seed: u64 = self.seed;
        const dx = x.frac - 1;
        const dy = y.frac - 1;
        const dz = z.frac - 1;
        const fx = fade(x.frac);
        const fy = fade(y.frac);
        const fz = fade(z.frac);

        const n000 = gradientDot(seed ^ x.lo ^ y.lo ^ z.lo, x.frac, y.frac, z.frac);
        const n100 = gradientDot(seed ^ x.hi ^ y.lo ^ z.lo, dx, y.frac, z.frac);
        const n010 = gradientDot(seed ^ x.lo ^ y.hi ^ z.lo, x.frac, dy, z.frac);
        const n110 = gradientDot(seed ^ x.hi ^ y.hi ^ z.lo, dx, dy, z.frac);
        const n001 = gradientDot(seed ^ x.lo ^ y.lo ^ z.hi, x.frac, y.frac, dz);
        const n101 = gradientDot(seed ^ x.hi ^ y.lo ^ z.hi, dx, y.frac, dz);
        const n011 = gradientDot(seed ^ x.lo ^ y.hi ^ z.hi, x.frac, dy, dz);
        const n111 = gradientDot(seed ^ x.hi ^ y.hi ^ z.hi, dx, dy, dz);
        const nz0 = lerp(lerp(n000, n100, fx), lerp(n010, n110, fx), fy);
        const nz1 = lerp(lerp(n001, n101, fx), lerp(n011, n111, fx), fy);
        const noise = lerp(nz0, nz1, fz) * @sqrt(@as(F, 0.5));

        const coverage: F = if (self.transition_width == 0)
            @floatFromInt(@intFromBool(noise >= self.threshold))
        else blk: {
            const t = @min(1, @max(0, (noise - self.threshold) / self.transition_width + 0.5));
            break :blk t * t * (3 - 2 * t);
        };
        return self.background + coverage * self.color_delta;
    }

    /// Active coordinates follow the same range contract as `sample`. Inactive results are +0.
    pub fn samplePacket(
        self: *const Prepared,
        comptime lanes: usize,
        coords: [3]@Vector(lanes, F),
        active: @Vector(lanes, bool),
    ) @Vector(lanes, F) {
        if (comptime packetBackend(lanes)) |backend| {
            const count = @popCount(@as(@Int(.unsigned, lanes), @bitCast(@intFromBool(active))));
            // On v3 the hash spans multiple 256-bit vectors, so sparse masks favor scalar.
            const use_packet = if (backend == .avx2)
                count >= (if (F == f64) 5 else 8)
            else
                F == f64 or count != 1;
            if (use_packet) return self.sampleHashPacket(backend, lanes, coords, active);
        }
        const mask: [lanes]bool = active;
        const x: [lanes]F = coords[0];
        const y: [lanes]F = coords[1];
        const z: [lanes]F = coords[2];
        var values: [lanes]F = @splat(0);
        for (0..lanes) |lane| {
            if (mask[lane]) values[lane] = self.sample(.{ x[lane], y[lane], z[lane] });
        }
        return values;
    }

    fn sampleHashPacket(
        self: *const Prepared,
        comptime backend: PacketBackend,
        comptime lanes: usize,
        coords: [3]@Vector(lanes, F),
        active: @Vector(lanes, bool),
    ) @Vector(lanes, F) {
        @setFloatMode(.strict);
        const V = @Vector(lanes, F);
        const Keys = @Vector(lanes, u64);
        const zero: V = @splat(0);
        const one: V = @splat(1);
        if (!@reduce(.Or, active)) return zero;
        const x = splitPacketAxis(lanes, @select(F, active, coords[0], zero), self.cell_size, 0x9e3779b185ebca87);
        const y = splitPacketAxis(lanes, @select(F, active, coords[1], zero), self.cell_size, 0xc2b2ae3d27d4eb4f);
        const z = splitPacketAxis(lanes, @select(F, active, coords[2], zero), self.cell_size, 0x165667b19e3779f9);
        const seed: Keys = @splat(self.seed);
        const dx = x.frac - one;
        const dy = y.frac - one;
        const dz = z.frac - one;
        const fx = fadePacket(lanes, x.frac);
        const fy = fadePacket(lanes, y.frac);
        const fz = fadePacket(lanes, z.frac);
        const n000 = packetDot(backend, lanes, seed ^ x.lo ^ y.lo ^ z.lo, x.frac, y.frac, z.frac);
        const n100 = packetDot(backend, lanes, seed ^ x.hi ^ y.lo ^ z.lo, dx, y.frac, z.frac);
        const n010 = packetDot(backend, lanes, seed ^ x.lo ^ y.hi ^ z.lo, x.frac, dy, z.frac);
        const n110 = packetDot(backend, lanes, seed ^ x.hi ^ y.hi ^ z.lo, dx, dy, z.frac);
        const n001 = packetDot(backend, lanes, seed ^ x.lo ^ y.lo ^ z.hi, x.frac, y.frac, dz);
        const n101 = packetDot(backend, lanes, seed ^ x.hi ^ y.lo ^ z.hi, dx, y.frac, dz);
        const n011 = packetDot(backend, lanes, seed ^ x.lo ^ y.hi ^ z.hi, x.frac, dy, dz);
        const n111 = packetDot(backend, lanes, seed ^ x.hi ^ y.hi ^ z.hi, dx, dy, dz);
        return finishPacket(self, lanes, .{ fx, fy, fz }, .{ n000, n100, n010, n110, n001, n101, n011, n111 }, active);
    }
};

// Mesh-static gradient storage, shared across frames and cameras.
pub const GradientLattice = struct {
    prepared: Prepared,
    min_cell: [3]f64,
    max_cell: [3]f64,
    stride_y: usize,
    stride_z: usize,
    storage: []const Entry,

    const Entry = if (F == f32) u32 else u8;
    pub const max_table_bytes: usize = @min(8 * 1024 * 1024 * 1024, std.math.maxInt(isize));

    /// Bounds are inclusive reference XYZ, previously validated for `prepared`.
    /// A lattice larger than the byte budget is declined without allocating.
    pub fn init(
        alloc: std.mem.Allocator,
        prepared: *const Prepared,
        min_coords: [3]F,
        max_coords: [3]F,
        max_bytes: usize,
    ) !?GradientLattice {
        return initWithScratch(alloc, alloc, prepared, min_coords, max_coords, max_bytes);
    }

    pub fn initWithScratch(
        outer_alloc: std.mem.Allocator,
        local_alloc: std.mem.Allocator,
        prepared: *const Prepared,
        min_coords: [3]F,
        max_coords: [3]F,
        max_bytes: usize,
    ) !?GradientLattice {
        @setFloatMode(.strict);
        const budget = @min(max_bytes, max_table_bytes);
        var min_cell: [3]f64 = undefined;
        var max_cell: [3]f64 = undefined;
        var dims: [3]usize = undefined;
        var count: usize = 1;
        for (0..3) |axis| {
            min_cell[axis] = @floor(@as(f64, min_coords[axis]) / @as(f64, prepared.cell_size));
            max_cell[axis] = @floor(@as(f64, max_coords[axis]) / @as(f64, prepared.cell_size));
            std.debug.assert(min_cell[axis] <= max_cell[axis]);
            // Include the upper corner of the last cell.
            const span = max_cell[axis] - min_cell[axis];
            const dim = span + 2;
            if (dim > @as(f64, @floatFromInt(budget / count))) return null;
            dims[axis] = @intFromFloat(dim);
            count *= dims[axis];
        }
        const cell_count = (dims[0] - 1) * (dims[1] - 1) * (dims[2] - 1);
        if (F == f32 and (cell_count - 1 > std.math.maxInt(u32) or
            cell_count > (budget - count) / @sizeOf(u32))) return null;
        const id_alloc = if (F == f32) local_alloc else outer_alloc;
        const ids = try id_alloc.alloc(u8, count);
        errdefer id_alloc.free(ids);
        for (0..dims[2]) |zz| {
            const z = latticeKey(min_cell[2] + @as(f64, @floatFromInt(zz))) *% 0x165667b19e3779f9;
            for (0..dims[1]) |yy| {
                const y = latticeKey(min_cell[1] + @as(f64, @floatFromInt(yy))) *% 0xc2b2ae3d27d4eb4f;
                const row = ids[(zz * dims[1] + yy) * dims[0] ..][0..dims[0]];
                for (row, 0..) |*id, xx| {
                    const x = latticeKey(min_cell[0] + @as(f64, @floatFromInt(xx))) *% 0x9e3779b185ebca87;
                    const key = @as(u64, prepared.seed) ^ x ^ y ^ z;
                    id.* = gradientId(key);
                }
            }
        }
        var lattice: GradientLattice = .{
            .prepared = prepared.*,
            .min_cell = min_cell,
            .max_cell = max_cell,
            .stride_y = dims[0],
            .stride_z = dims[0] * dims[1],
            .storage = undefined,
        };
        if (F == f32) {
            const records = try outer_alloc.alloc(u32, cell_count);
            defer local_alloc.free(ids);
            const sy = lattice.stride_y;
            const sz = lattice.stride_z;
            var cell: usize = 0;
            for (0..dims[2] - 1) |zz| {
                for (0..dims[1] - 1) |yy| {
                    for (0..dims[0] - 1) |xx| {
                        const vertex = zz * sz + yy * sy + xx;
                        var word: u32 = 0;
                        inline for (0..8) |corner| {
                            const offset = (corner & 1) + ((corner >> 1) & 1) * sy + (corner >> 2) * sz;
                            const id = ids[vertex + offset];
                            // Each byte is one operand-axis or sign bitplane, ordered by corner.
                            word |= @as(u32, @intFromBool(id >= 8)) << corner;
                            word |= @as(u32, @intFromBool(id < 4)) << (corner + 8);
                            word |= @as(u32, id & 1) << (corner + 16);
                            word |= @as(u32, (id >> 1) & 1) << (corner + 24);
                        }
                        records[cell] = word;
                        cell += 1;
                    }
                }
            }
            lattice.stride_y = dims[0] - 1;
            lattice.stride_z = (dims[0] - 1) * (dims[1] - 1);
            lattice.storage = records;
        } else {
            lattice.storage = ids;
        }
        return lattice;
    }

    pub fn deinit(self: *GradientLattice, alloc: std.mem.Allocator) void {
        alloc.free(self.storage);
        self.* = undefined;
    }

    pub fn byteSize(self: *const GradientLattice) usize {
        return std.mem.sliceAsBytes(self.storage).len;
    }

    pub fn sample(self: *const GradientLattice, coords: [3]F) F {
        return self.samplePacket(1, .{ .{coords[0]}, .{coords[1]}, .{coords[2]} }, .{true})[0];
    }

    /// Any active lane outside the prepared cells sends the whole packet to cell hashing.
    pub fn samplePacket(
        self: *const GradientLattice,
        comptime lanes: usize,
        coords: [3]@Vector(lanes, F),
        active: @Vector(lanes, bool),
    ) @Vector(lanes, F) {
        @setFloatMode(.strict);
        const V = @Vector(lanes, F);
        const D = @Vector(lanes, f64);
        const Offsets = @Vector(lanes, u32);
        const Mask = @Vector(lanes, bool);
        const zero: V = @splat(0);
        const one: V = @splat(1);
        if (!@reduce(.Or, active)) return zero;
        const scale: D = @splat(self.prepared.cell_size);
        var fractions: [3]V = undefined;
        var relative: [3]D = undefined;
        var inside: Mask = @splat(true);
        inline for (0..3) |axis| {
            const scaled: D = @as(D, @floatCast(@select(F, active, coords[axis], zero))) / scale;
            const cell = @floor(scaled);
            const origin: D = @splat(self.min_cell[axis]);
            relative[axis] = cell - origin;
            inside &= (cell >= origin) & (cell <= @as(D, @splat(self.max_cell[axis])));
            fractions[axis] = @floatCast(scaled - cell);
        }
        if (!@reduce(.And, inside | !active))
            return self.prepared.samplePacket(lanes, coords, active);
        const x, const y, const z = fractions;
        const dx = x - one;
        const dy = y - one;
        const dz = z - one;
        const fx = fadePacket(lanes, x);
        const fy = fadePacket(lanes, y);
        const fz = fadePacket(lanes, z);
        const n000, const n100, const n010, const n110, const n001, const n101, const n011, const n111 = if (F == f32) blk: {
            // Exact integer arithmetic in f64; preparation limits the record index to u32.
            const offset: Offsets = @intFromFloat(self.exactIndices(lanes, relative, active));
            const words = loadLatticeRecords(lanes, self.storage, offset);
            break :blk [8]V{
                recordDot(lanes, 0, words, x, y, z),
                recordDot(lanes, 1, words, dx, y, z),
                recordDot(lanes, 2, words, x, dy, z),
                recordDot(lanes, 3, words, dx, dy, z),
                recordDot(lanes, 4, words, x, y, dz),
                recordDot(lanes, 5, words, dx, y, dz),
                recordDot(lanes, 6, words, x, dy, dz),
                recordDot(lanes, 7, words, dx, dy, dz),
            };
        } else blk: {
            const id00, const id10, const id01, const id11 = ids: {
                if (self.storage.len - 1 > std.math.maxInt(u32)) {
                    const wide: @Vector(lanes, usize) = @intFromFloat(self.exactIndices(lanes, relative, active));
                    break :ids self.loadIds(usize, lanes, wide);
                }
                var offsets: [3]Offsets = undefined;
                inline for (0..3) |axis| {
                    offsets[axis] = @intFromFloat(@select(f64, active, relative[axis], @as(D, @splat(0))));
                }
                const sy: Offsets = @splat(@intCast(self.stride_y));
                const sz: Offsets = @splat(@intCast(self.stride_z));
                break :ids self.loadIds(u32, lanes, offsets[0] + offsets[1] * sy + offsets[2] * sz);
            };
            const n000 = decodeDots(lanes, id00[0], x, y, z);
            const n100 = decodeDots(lanes, id00[1], dx, y, z);
            const n010 = decodeDots(lanes, id10[0], x, dy, z);
            const n110 = decodeDots(lanes, id10[1], dx, dy, z);
            const n001 = decodeDots(lanes, id01[0], x, y, dz);
            const n101 = decodeDots(lanes, id01[1], dx, y, dz);
            const n011 = decodeDots(lanes, id11[0], x, dy, dz);
            const n111 = decodeDots(lanes, id11[1], dx, dy, dz);
            break :blk [8]V{ n000, n100, n010, n110, n001, n101, n011, n111 };
        };
        return finishPacket(&self.prepared, lanes, .{ fx, fy, fz }, .{ n000, n100, n010, n110, n001, n101, n011, n111 }, active);
    }

    fn exactIndices(self: *const GradientLattice, comptime lanes: usize, relative: [3]@Vector(lanes, f64), active: @Vector(lanes, bool)) @Vector(lanes, f64) {
        const D = @Vector(lanes, f64);
        const sy: D = @splat(@floatFromInt(self.stride_y));
        const sz: D = @splat(@floatFromInt(self.stride_z));
        const index = @mulAdd(D, relative[2], sz, @mulAdd(D, relative[1], sy, relative[0]));
        return @select(f64, active, index, @as(D, @splat(0)));
    }

    fn loadIds(self: *const GradientLattice, comptime Index: type, comptime lanes: usize, offsets: @Vector(lanes, Index)) [4][2]@Vector(lanes, u64) {
        const first = offsets[0];
        const last = offsets[lanes - 1];
        const use_first = offsets == @as(@Vector(lanes, Index), @splat(first));
        const use_last = offsets == @as(@Vector(lanes, Index), @splat(last));
        const sy: Index = @intCast(self.stride_y);
        const sz: Index = @intCast(self.stride_z);
        if (@reduce(.And, use_first | use_last)) return .{
            self.loadSharedPair(lanes, first, last, use_first, 0),
            self.loadSharedPair(lanes, first, last, use_first, sy),
            self.loadSharedPair(lanes, first, last, use_first, sz),
            self.loadSharedPair(lanes, first, last, use_first, sy + sz),
        };
        return .{
            self.loadPair(Index, lanes, offsets, 0),
            self.loadPair(Index, lanes, offsets, sy),
            self.loadPair(Index, lanes, offsets, sz),
            self.loadPair(Index, lanes, offsets, sy + sz),
        };
    }

    fn loadSharedPair(self: *const GradientLattice, comptime lanes: usize, first: usize, last: usize, use_first: @Vector(lanes, bool), row: usize) [2]@Vector(lanes, u64) {
        const Pair = @Vector(lanes, u16);
        const a: Pair = @splat(std.mem.readInt(u16, self.storage[(first + row)..][0..2], .little));
        const b: Pair = @splat(std.mem.readInt(u16, self.storage[(last + row)..][0..2], .little));
        return unpackPairs(lanes, @select(u16, use_first, a, b));
    }

    fn loadPair(self: *const GradientLattice, comptime Index: type, comptime lanes: usize, offsets: [lanes]Index, row: Index) [2]@Vector(lanes, u64) {
        var pairs: [lanes]u16 = undefined;
        inline for (0..lanes) |lane| {
            const offset = offsets[lane] + row;
            pairs[lane] = std.mem.readInt(u16, self.storage[offset..][0..2], .little);
        }
        return unpackPairs(lanes, pairs);
    }
};

fn unpackPairs(comptime lanes: usize, bits: @Vector(lanes, u16)) [2]@Vector(lanes, u64) {
    const Pair = @Vector(lanes, u16);
    const Keys = @Vector(lanes, u64);
    return .{ @as(Keys, bits & @as(Pair, @splat(255))), @as(Keys, bits >> @splat(8)) };
}

fn loadLatticeRecords(comptime lanes: usize, records: []const u32, offsets: [lanes]u32) @Vector(lanes, u32) {
    var words: [lanes]u32 = undefined;
    inline for (0..lanes) |lane| words[lane] = records[offsets[lane]];
    return words;
}

fn recordDot(
    comptime lanes: usize,
    comptime corner: u5,
    words: @Vector(lanes, u32),
    x: @Vector(lanes, F),
    y: @Vector(lanes, F),
    z: @Vector(lanes, F),
) @Vector(lanes, F) {
    const V = @Vector(lanes, F);
    const Words = @Vector(lanes, u32);
    const Bits = @Vector(lanes, FloatBits);
    const zero: Words = @splat(0);
    const one: Words = @splat(1);
    const u = @select(F, (words & @as(Words, @splat(1 << corner))) != zero, y, x);
    const v = @select(F, (words & @as(Words, @splat(1 << (corner + 8)))) != zero, y, z);
    const u_signs: Bits = @as(Bits, (words >> @splat(corner + 16)) & one);
    const v_signs: Bits = @as(Bits, (words >> @splat(corner + 24)) & one);
    const u_bits = @as(Bits, @bitCast(u)) ^ (u_signs << @splat(float_sign_shift));
    const v_bits = @as(Bits, @bitCast(v)) ^ (v_signs << @splat(float_sign_shift));
    return @as(V, @bitCast(u_bits)) + @as(V, @bitCast(v_bits));
}

const Axis = struct { frac: F, lo: u64, hi: u64 };

fn splitAxis(coord: F, cell_size: F, prime: u64) Axis {
    const scaled = @as(f64, coord) / @as(f64, cell_size);
    std.debug.assert(std.math.isFinite(scaled));
    const cell = @floor(scaled);
    return .{
        .frac = @floatCast(scaled - cell),
        .lo = latticeKey(cell) *% prime,
        .hi = latticeKey(cell + 1) *% prime,
    };
}

fn latticeKey(cell: f64) u64 {
    const bits: u64 = @bitCast(if (cell == 0) @as(f64, 0) else cell);
    // Move the sign into the low bit so two negative axes do not cancel under XOR.
    return std.math.rotl(u64, bits, 1);
}

fn gradientId(key: u64) u8 {
    // SplitMix64 finalizer; choose among the twelve signed cube-edge directions.
    var bits = (key ^ (key >> 30)) *% 0xbf58476d1ce4e5b9;
    bits = (bits ^ (bits >> 27)) *% 0x94d049bb133111eb;
    return @intCast((bits ^ (bits >> 31)) % 12);
}

fn gradientDot(key: u64, x: F, y: F, z: F) F {
    const id = gradientId(key);
    const u = if (id < 8) x else y;
    const v = if (id < 4) y else z;
    return (if (id & 1 == 0) u else -u) + (if (id & 2 == 0) v else -v);
}

const FloatBits = @Int(.unsigned, @bitSizeOf(F));
const float_sign_shift = @bitSizeOf(F) - 1;

fn PacketAxis(comptime lanes: usize) type {
    return struct { frac: @Vector(lanes, F), lo: @Vector(lanes, u64), hi: @Vector(lanes, u64) };
}

fn splitPacketAxis(comptime lanes: usize, coords: @Vector(lanes, F), cell_size: F, prime: u64) PacketAxis(lanes) {
    const D = @Vector(lanes, f64);
    const scaled = @as(D, @floatCast(coords)) / @as(D, @splat(cell_size));
    const cell = @floor(scaled);
    return .{
        .frac = @floatCast(scaled - cell),
        .lo = packetLatticeKeys(lanes, cell, prime),
        .hi = packetLatticeKeys(lanes, cell + @as(D, @splat(1)), prime),
    };
}

fn packetLatticeKeys(comptime lanes: usize, cells: @Vector(lanes, f64), prime: u64) @Vector(lanes, u64) {
    const D = @Vector(lanes, f64);
    const Keys = @Vector(lanes, u64);
    const zero: D = @splat(0);
    const bits: Keys = @bitCast(@select(f64, cells == zero, zero, cells));
    const rotated = (bits << @splat(1)) | (bits >> @splat(63));
    return rotated *% @as(Keys, @splat(prime));
}

fn packetDot(comptime backend: PacketBackend, comptime lanes: usize, keys: @Vector(lanes, u64), x: @Vector(lanes, F), y: @Vector(lanes, F), z: @Vector(lanes, F)) @Vector(lanes, F) {
    const hashes = finalizePacketHash(lanes, keys);
    if (backend == .avx512) {
        const Keys = @Vector(lanes, u64);
        const V = @Vector(lanes, F);
        const Bits = @Vector(lanes, FloatBits);
        // Complementing the odd-position bits biases the modulo-3 count by 31.
        // Index two predicate masks instead of reconstructing the gradient ID.
        const count: @Vector(lanes, u6) = @intCast(@popCount((hashes & @as(Keys, @splat(~@as(u64, 3)))) ^ @as(Keys, @splat(0xaaaa_aaaa_aaaa_aaa8))));
        const ones: Keys = @splat(1);
        const group0 = ((@as(Keys, @splat(countMask(0))) >> count) & ones) != @as(Keys, @splat(0));
        const group2 = ((@as(Keys, @splat(countMask(2))) >> count) & ones) != @as(Keys, @splat(0));
        const u = @select(F, group2, y, x);
        const v = @select(F, group0, y, z);
        const u_signs: Bits = @truncate(hashes);
        const v_signs: Bits = @truncate(hashes >> @splat(1));
        const u_bits = @as(Bits, @bitCast(u)) ^ (u_signs << @splat(float_sign_shift));
        const v_bits = @as(Bits, @bitCast(v)) ^ (v_signs << @splat(float_sign_shift));
        return @as(V, @bitCast(u_bits)) + @as(V, @bitCast(v_bits));
    }
    return decodeDots(lanes, mod12(lanes, hashes), x, y, z);
}

fn finalizePacketHash(comptime lanes: usize, keys: @Vector(lanes, u64)) @Vector(lanes, u64) {
    const Keys = @Vector(lanes, u64);
    var bits = (keys ^ (keys >> @splat(30))) *% @as(Keys, @splat(0xbf58476d1ce4e5b9));
    bits = (bits ^ (bits >> @splat(27))) *% @as(Keys, @splat(0x94d049bb133111eb));
    return bits ^ (bits >> @splat(31));
}

fn decodeDots(comptime lanes: usize, ids: @Vector(lanes, u64), x: @Vector(lanes, F), y: @Vector(lanes, F), z: @Vector(lanes, F)) @Vector(lanes, F) {
    const Keys = @Vector(lanes, u64);
    const Floats = @Vector(lanes, F);
    const Bits = @Vector(lanes, FloatBits);
    const u = @select(F, ids < @as(Keys, @splat(8)), x, y);
    const v = @select(F, ids < @as(Keys, @splat(4)), y, z);
    const u_signs: Bits = @truncate(ids & @as(Keys, @splat(1)));
    const v_signs: Bits = @truncate((ids >> @splat(1)) & @as(Keys, @splat(1)));
    const u_bits = @as(Bits, @bitCast(u)) ^ (u_signs << @splat(float_sign_shift));
    const v_bits = @as(Bits, @bitCast(v)) ^ (v_signs << @splat(float_sign_shift));
    return @as(Floats, @bitCast(u_bits)) + @as(Floats, @bitCast(v_bits));
}

inline fn finishPacket(
    self: *const Prepared,
    comptime lanes: usize,
    fades: [3]@Vector(lanes, F),
    dots: [8]@Vector(lanes, F),
    active: @Vector(lanes, bool),
) @Vector(lanes, F) {
    @setFloatMode(.strict);
    const V = @Vector(lanes, F);
    const zero: V = @splat(0);
    const one: V = @splat(1);
    const fx, const fy, const fz = fades;
    const n000, const n100, const n010, const n110, const n001, const n101, const n011, const n111 = dots;
    const nz0 = lerpPacket(lanes, lerpPacket(lanes, n000, n100, fx), lerpPacket(lanes, n010, n110, fx), fy);
    const nz1 = lerpPacket(lanes, lerpPacket(lanes, n001, n101, fx), lerpPacket(lanes, n011, n111, fx), fy);
    const noise = lerpPacket(lanes, nz0, nz1, fz) * @as(V, @splat(@sqrt(@as(F, 0.5))));
    const threshold: V = @splat(self.threshold);
    const coverage: V = if (self.transition_width == 0)
        @select(F, noise >= threshold, one, zero)
    else blk: {
        const width: V = @splat(self.transition_width);
        const t = @min(one, @max(zero, (noise - threshold) / width + @as(V, @splat(0.5))));
        break :blk t * t * (@as(V, @splat(3)) - @as(V, @splat(2)) * t);
    };
    const values = @as(V, @splat(self.background)) + coverage * @as(V, @splat(self.color_delta));
    return @select(F, active, values, zero);
}

fn fadePacket(comptime lanes: usize, t: @Vector(lanes, F)) @Vector(lanes, F) {
    const V = @Vector(lanes, F);
    return t * t * t * (t * (t * @as(V, @splat(6)) - @as(V, @splat(15))) + @as(V, @splat(10)));
}

fn lerpPacket(comptime lanes: usize, a: @Vector(lanes, F), b: @Vector(lanes, F), t: @Vector(lanes, F)) @Vector(lanes, F) {
    return a + t * (b - a);
}

fn mod12(comptime lanes: usize, hashes: @Vector(lanes, u64)) @Vector(lanes, u64) {
    const Keys = @Vector(lanes, u64);
    const Parts = @Vector(lanes, u32);
    // (hash >> 2) mod 3: 2^30 = 2^60 = 1 mod 3. The three parts sum to at most 2^31.
    const low: Parts = @truncate((hashes >> @splat(2)) & @as(Keys, @splat(0x3fffffff)));
    const mid: Parts = @truncate((hashes >> @splat(32)) & @as(Keys, @splat(0x3fffffff)));
    const high: Parts = @truncate(hashes >> @splat(62));
    const group = (low + mid + high) % @as(Parts, @splat(3));
    return (@as(Keys, group) << @splat(2)) | (hashes & @as(Keys, @splat(3)));
}

fn countMask(comptime group: u32) u64 {
    comptime var mask: u64 = 0;
    inline for (0..63) |count| if ((count + 2) % 3 == group) {
        mask |= @as(u64, 1) << count;
    };
    return mask;
}

fn fade(t: F) F {
    return t * t * t * (t * (t * 6 - 15) + 10);
}

fn lerp(a: F, b: F, t: F) F {
    return a + t * (b - a);
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "3D Perlin matches signed cell midpoint references for different Z and seeds" {
    const cases = [_]struct { seed: u32, z: F, twice_dot_sum: F }{
        .{ .seed = 7, .z = -1, .twice_dot_sum = -6 },
        .{ .seed = 7, .z = 1, .twice_dot_sum = 2 },
        .{ .seed = 8, .z = -1, .twice_dot_sum = 2 },
    };
    for (cases) |case| {
        var params = Speckle3DParams{ .perlin = .{
            .cell_size = 2,
            .seed = case.seed,
            .transition_width = 1,
            .foreground = 1,
            .background = 0,
        } };
        const prepared = params.prepare();
        const coords = [3]F{ -1, 1, case.z };
        // Independently summed signed gradient dots. At a midpoint every corner
        // has weight 1/8, with displacements +/-1/2 and unit-diagonal gradients.
        const noise = case.twice_dot_sum / (16 * @sqrt(@as(F, 2)));
        // Smoothstep on [noise + 1/2] in terms of centered noise.
        const expected = 0.5 + 1.5 * noise - 2 * noise * noise * noise;
        const actual = prepared.sample(coords);
        try std.testing.expectApproxEqAbs(expected, actual, 4 * std.math.floatEps(F));
        _ = prepared.sample(.{ 0, 0, 0 });
        try std.testing.expectEqual(actual, prepared.sample(coords));
        params.perlin.cell_size = 1;
        try std.testing.expectEqual(actual, params.prepare().sample(.{ -0.5, 0.5, case.z * 0.5 }));
    }
}

test "3D Perlin is continuous with a continuous slope across negative and zero faces" {
    const prepared = (Speckle3DParams{ .perlin = .{
        .cell_size = 1,
        .transition_width = 2,
    } }).prepare();
    const step: F = 0x1p-10;
    for (0..3) |axis| {
        for ([_]F{ -2, 0, 2 }) |face| {
            var coords = [3]F{ -0.375, 0.25, -0.625 };
            coords[axis] = face;
            const center = prepared.sample(coords);
            if (face == 0) {
                coords[axis] = -0.0;
                try std.testing.expectEqual(center, prepared.sample(coords));
            }
            coords[axis] = face - step;
            const left = prepared.sample(coords);
            coords[axis] = face + step;
            const right = prepared.sample(coords);
            try std.testing.expectApproxEqAbs(center, left, step);
            try std.testing.expectApproxEqAbs(center, right, step);
            try std.testing.expectApproxEqAbs(center - left, right - center, 2 * step * step);
        }
    }
}

test "3D Perlin transition and colors at analytic zero-noise vertices" {
    var params = Speckle3DParams{ .perlin = .{
        .cell_size = 0.5,
        .foreground = 0.875,
        .background = 0.125,
        .transition_width = 1,
    } };
    // Gradient noise is zero at every vertex, including beyond signed integer range.
    const corner = [3]F{ -1.5, 1, 0x1p70 };
    try std.testing.expectEqual(@as(F, 0.5), params.prepare().sample(corner));
    params.perlin.threshold = 0.25;
    try std.testing.expectEqual(@as(F, 0.2421875), params.prepare().sample(corner));
    params.perlin.threshold = 0.5;
    try std.testing.expectEqual(params.perlin.background, params.prepare().sample(corner));
    params.perlin.threshold = -0.5;
    try std.testing.expectEqual(params.perlin.foreground, params.prepare().sample(corner));
    params.perlin.transition_width = 0;
    params.perlin.threshold = 0;
    try std.testing.expectEqual(params.perlin.foreground, params.prepare().sample(corner));
    params.perlin.threshold = 0.25;
    try std.testing.expectEqual(params.perlin.background, params.prepare().sample(corner));
}

test "3D Perlin packet dots preserve signed zeros before interpolation" {
    for (0..256) |key| {
        for ([_]F{ 0.0, -0.0, 0.375 }) |x| {
            for ([_]F{ 0.0, -0.0, 0.625 }) |y| {
                for ([_]F{ 0.0, -0.0, -0.875 }) |z| {
                    const expected: FloatBits = @bitCast(gradientDot(key, x, y, z));
                    // Give each lane the same key and offsets to isolate gradient decoding.
                    inline for (std.enums.values(PacketBackend)) |backend| {
                        const dots: [2]F = packetDot(backend, 2, @splat(key), @splat(x), @splat(y), @splat(z));
                        for (dots) |dot| {
                            try std.testing.expectEqual(expected, @as(FloatBits, @bitCast(dot)));
                        }
                    }
                }
            }
        }
    }
}

test "3D Perlin modulo-12 reduction matches across full hash width" {
    var prng = std.Random.DefaultPrng.init(0xad63224e4fd1862b);
    const random = prng.random();
    var keys = [8]u64{ 0, 11, 12, 1 << 32, 1 << 62, 1 << 63, std.math.maxInt(u64) - 1, std.math.maxInt(u64) };
    for (0..1024) |_| {
        const ids: [8]u64 = mod12(8, keys);
        for (keys, ids) |key, id| try std.testing.expectEqual(key % 12, id);
        for (&keys) |*key| key.* = random.int(u64);
    }
}

fn expectPacketBits(prepared: *const Prepared, coords: [3]F) !void {
    const expected: FloatBits = @bitCast(prepared.sample(coords));
    inline for (std.enums.values(PacketBackend)) |backend| {
        const actual: [2]F = prepared.sampleHashPacket(backend, 2, .{ @splat(coords[0]), @splat(coords[1]), @splat(coords[2]) }, @splat(true));
        for (actual) |value| try std.testing.expectEqual(expected, @as(FloatBits, @bitCast(value)));
    }
}

test "3D Perlin hash packets match scalar bits across the validated range and controls" {
    const inf = std.math.inf(F);
    const tiny = std.math.nextAfter(F, 0, 1);
    const cell_limit: F = 0.25 / std.math.floatEps(F);
    var prng = std.Random.DefaultPrng.init(0xf23720843b9054d1);
    const random = prng.random();
    const controls = [_]struct { threshold: F, width: F, foreground: F, background: F }{
        .{ .threshold = 0, .width = 2, .foreground = 1, .background = 0 },
        .{ .threshold = 0.125, .width = 0.25, .foreground = 0.125, .background = 0.875 },
        .{ .threshold = -0.125, .width = 0, .foreground = 0, .background = 1 },
        .{ .threshold = 0, .width = 0, .foreground = 1, .background = 0 },
        .{ .threshold = -tiny, .width = tiny, .foreground = 0, .background = 1 },
        .{ .threshold = tiny, .width = tiny, .foreground = 1, .background = 0 },
    };
    for ([_]F{ 0x1p-60, 0.5, 1, 0.7, 0x1p60 }) |cell_size| {
        const limit = cell_limit * cell_size;
        const inside_limit = std.math.nextAfter(F, limit, 0);
        for ([_]u32{ 0, 7, 8, speckleconfig.default_seed, std.math.maxInt(u32) }) |seed| {
            for (controls) |control| {
                const params = Speckle3DParams{ .perlin = .{
                    .cell_size = cell_size,
                    .seed = seed,
                    .threshold = control.threshold,
                    .transition_width = control.width,
                    .foreground = control.foreground,
                    .background = control.background,
                } };
                try params.validate();
                try validateReferenceRange(params, limit);
                const prepared = params.prepare();
                for (0..128) |_| {
                    var coords: [3]F = undefined;
                    for (&coords) |*coord| {
                        const scale = if (random.boolean()) 64 * cell_size else inside_limit;
                        coord.* = (2 * random.float(F) - 1) * scale;
                    }
                    try expectPacketBits(&prepared, coords);
                }
                for ([_]F{ -2, -1, 0, 1, 2 }) |cell| {
                    const face = cell * cell_size;
                    const near = [3]F{
                        std.math.nextAfter(F, face, -inf), face, std.math.nextAfter(F, face, inf),
                    };
                    for (near) |x| for (near) |y| for (near) |z| {
                        try expectPacketBits(&prepared, .{ x, y, z });
                    };
                }
                try expectPacketBits(&prepared, .{ -0.0, 0.0, -0.0 });
                try expectPacketBits(&prepared, .{ limit, -inside_limit, cell_size * 0.375 });
                try expectPacketBits(&prepared, .{ inside_limit, -limit, -cell_size * 0.625 });
            }
        }
    }
}

test "3D Perlin hash packets match scalar bits with mixed and empty masks" {
    const lanes = @import("buildconfig.zig").SimdWidth;
    var prng = std.Random.DefaultPrng.init(0xaed83b5387d6ab31);
    const random = prng.random();
    const tiny = std.math.nextAfter(F, 0, 1);
    for ([_]F{ 0, tiny, 0.19, 2 }) |width| {
        for ([_]F{ 0, tiny, -0.125, 0.125 }) |threshold| {
            const params: Speckle3DParams = .{ .perlin = .{
                .cell_size = 0.5,
                .seed = random.int(u32),
                .threshold = threshold,
                .transition_width = width,
            } };
            const prepared = params.prepare();
            for (0..256) |iteration| {
                var coords: [3][lanes]F = undefined;
                var active: [lanes]bool = undefined;
                for (0..lanes) |lane| {
                    const live = switch (iteration % 4) {
                        0 => false,
                        1 => true,
                        2 => lane == iteration % lanes,
                        else => random.boolean(),
                    };
                    active[lane] = live;
                    for (&coords) |*axis| {
                        axis[lane] = if (!live) std.math.nan(F) else switch (random.int(u3)) {
                            0 => -0.0,
                            1 => 0,
                            2 => -tiny,
                            3 => tiny,
                            4 => 0x1p18,
                            5 => -0x1p18,
                            else => 20 * random.float(F) - 10,
                        };
                    }
                }
                inline for (std.enums.values(PacketBackend)) |backend| {
                    const actual: [lanes]F = prepared.sampleHashPacket(backend, lanes, .{
                        coords[0], coords[1], coords[2],
                    }, active);
                    for (0..lanes) |lane| {
                        const expected = if (active[lane])
                            prepared.sample(.{ coords[0][lane], coords[1][lane], coords[2][lane] })
                        else
                            0;
                        try std.testing.expectEqual(@as(FloatBits, @bitCast(expected)), @as(FloatBits, @bitCast(actual[lane])));
                    }
                }
            }
        }
    }
}

test "3D Perlin population-count lookup covers every reachable count" {
    for (0..63) |count| {
        const shift: u6 = @intCast(count);
        const group = (count + 2) % 3;
        try std.testing.expectEqual(group == 0, ((countMask(0) >> shift) & 1) != 0);
        try std.testing.expectEqual(group == 2, ((countMask(2) >> shift) & 1) != 0);
    }
}

test "3D Perlin validates every control error" {
    const valid = Speckle3DParams{ .perlin = .{ .cell_size = 1 } };
    try valid.validate();
    const cases = .{
        .{ "cell_size", 0, error.InvalidSpeckleCellSize },
        .{ "cell_size", std.math.inf(F), error.InvalidSpeckleCellSize },
        .{ "threshold", std.math.nan(F), error.InvalidSpecklePerlinThreshold },
        .{ "transition_width", -0.1, error.InvalidSpecklePerlinTransitionWidth },
        .{ "transition_width", std.math.inf(F), error.InvalidSpecklePerlinTransitionWidth },
        .{ "foreground", -1, error.InvalidSpeckleForeground },
        .{ "background", 2, error.InvalidSpeckleBackground },
        .{ "foreground", 1, error.SpeckleColorsMustDiffer },
    };
    inline for (cases) |case| {
        var params = valid;
        @field(params.perlin, case[0]) = case[1];
        try std.testing.expectError(case[2], params.validate());
    }
}

test "3D Perlin bounded lattice matches cell hashing inside, outside, and across faces" {
    const lanes = @import("buildconfig.zig").SimdWidth;
    const inf = std.math.inf(F);
    const tiny = std.math.nextAfter(F, 0, 1);
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4363e4c12dc78d9a);
    const random = prng.random();
    for ([_]F{ 0.5, 0.7, 0x1p-60 }) |cell_size| {
        for ([_]F{ 0, tiny, 0.19, 2 }) |width| {
            const params: Speckle3DParams = .{ .perlin = .{
                .cell_size = cell_size,
                .threshold = -0.13,
                .transition_width = width,
                .foreground = 0.91,
                .background = 0.123,
                .seed = random.int(u32),
            } };
            const prepared = params.prepare();
            const lo: [3]F = .{ -3 * cell_size, 0, -4 * cell_size };
            const hi: [3]F = .{ 2 * cell_size, 4 * cell_size, 3 * cell_size };
            try std.testing.expect((try GradientLattice.init(alloc, &prepared, lo, hi, 32)) == null);
            var failing = std.testing.FailingAllocator.init(alloc, .{ .fail_index = 0 });
            try std.testing.expectError(error.OutOfMemory, GradientLattice.init(failing.allocator(), &prepared, lo, hi, 4096));
            var lattice = (try GradientLattice.init(alloc, &prepared, lo, hi, 4096)).?;
            defer lattice.deinit(alloc);
            for (0..128) |iteration| {
                var xyz: [3][lanes]F = undefined;
                var active: [lanes]bool = undefined;
                for (0..lanes) |lane| {
                    active[lane] = (iteration % 8 != 0) and (lane != 3 or iteration % 2 == 0);
                    for (0..3) |axis| {
                        xyz[axis][lane] = if (!active[lane]) std.math.nan(F) else if (iteration % 8 == 2)
                            (if (axis == 0 and lane >= lanes / 2) @as(F, -1.25) else @as(F, 0.25)) * cell_size
                        else switch (random.int(u3)) {
                            0 => -0.0,
                            1 => lo[axis],
                            2 => std.math.nextAfter(F, hi[axis], -inf),
                            3 => hi[axis],
                            4 => if (iteration % 2 == 0) lo[axis] else std.math.nextAfter(F, lo[axis], -inf),
                            5 => if (iteration % 2 == 0) hi[axis] else hi[axis] + 2 * cell_size,
                            else => lo[axis] + (hi[axis] - lo[axis]) * random.float(F),
                        };
                    }
                }
                const actual: [lanes]F = lattice.samplePacket(lanes, .{ xyz[0], xyz[1], xyz[2] }, active);
                for (0..lanes) |lane| {
                    const expected = if (active[lane]) prepared.sample(.{ xyz[0][lane], xyz[1][lane], xyz[2][lane] }) else 0;
                    try std.testing.expectEqual(@as(FloatBits, @bitCast(expected)), @as(FloatBits, @bitCast(actual[lane])));
                }
            }
        }
    }
}

test "3D Perlin point lattice accepts signed zero and enforces the peak byte budget" {
    const alloc = std.testing.allocator;
    const params: Speckle3DParams = .{ .perlin = .{ .cell_size = 1, .seed = 7 } };
    const prepared = params.prepare();
    const peak_bytes: u32 = if (F == f32) 12 else 8;
    const kept_bytes: usize = if (F == f32) 4 else 8;
    try std.testing.expect((try GradientLattice.init(alloc, &prepared, .{ 0, 0, 0 }, .{ -0.0, 0, 0 }, peak_bytes - 1)) == null);
    var lattice = (try GradientLattice.init(alloc, &prepared, .{ 0, 0, 0 }, .{ -0.0, 0, 0 }, peak_bytes)).?;
    defer lattice.deinit(alloc);
    try std.testing.expectEqual(@as(usize, kept_bytes), lattice.byteSize());
    const coords = .{ .{ 0.0, -0.0 }, .{ -0.0, 0.0 }, .{ 0.0, -0.0 } };
    const actual = lattice.samplePacket(2, coords, .{ true, true });
    const expected: FloatBits = @bitCast(prepared.sample(.{ 0, 0, 0 }));
    try std.testing.expectEqual(expected, @as(FloatBits, @bitCast(actual[0])));
    try std.testing.expectEqual(expected, @as(FloatBits, @bitCast(actual[1])));
}

test "3D Perlin production lattice declines oversized bounds without allocating" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const params: Speckle3DParams = .{ .perlin = .{ .cell_size = 1 } };
    const prepared = params.prepare();
    try std.testing.expect((try GradientLattice.init(
        failing.allocator(),
        &prepared,
        .{ -8192, -8192, -8192 },
        .{ 8192, 8192, 8192 },
        GradientLattice.max_table_bytes,
    )) == null);
}

test "3D Perlin packed lattice frees its vertex scratch when record allocation fails" {
    if (F != f32) return error.SkipZigTest;
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 1 });
    const params: Speckle3DParams = .{ .perlin = .{ .cell_size = 1, .seed = 7 } };
    const prepared = params.prepare();
    try std.testing.expectError(error.OutOfMemory, GradientLattice.init(
        failing.allocator(),
        &prepared,
        .{ 0, 0, 0 },
        .{ 1, 1, 1 },
        128,
    ));
}

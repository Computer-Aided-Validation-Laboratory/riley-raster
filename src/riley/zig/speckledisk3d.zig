// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
// --------------------------------------------------------------------------------------
//! Mesh-static hard disks from spheres snapped to the reference surface.
const std = @import("std");
const F = @import("buildconfig.zig").F;
const geometrykernels = @import("geometrykernels.zig");
const meshtypes = @import("meshtypes.zig");
const speckleconfig = @import("speckleconfig.zig");
const specklediskgeom = @import("specklediskgeom.zig");
const speckleops = @import("speckleops.zig");

pub const Disk3DParams = struct {
    radius: F,
    cell_size: F,
    occupancy: F = 1,
    jitter: F = 0,
    seed: u32 = speckleconfig.default_seed,
    foreground: F = 0,
    background: F = 1,

    pub fn validate(self: Disk3DParams) !void {
        if (!std.math.isFinite(self.cell_size) or self.cell_size <= 0)
            return error.InvalidSpeckleCellSize;
        if (!std.math.isFinite(self.occupancy) or self.occupancy <= 0 or self.occupancy > 1)
            return error.InvalidSpeckleOccupancy;
        if (!std.math.isFinite(self.radius) or self.radius <= 0)
            return error.InvalidSpeckleRadius;
        if (!std.math.isFinite(self.jitter) or self.jitter < 0 or self.jitter > 0.5 * @as(f64, self.radius))
            return error.InvalidSpeckleJitter;
        const min_radius = @as(f64, self.radius) - self.jitter;
        const max_radius = @as(f64, self.radius) + self.jitter;
        if (min_radius * min_radius == 0 or !std.math.isFinite(max_radius * max_radius))
            return error.InvalidSpeckleRadius;
        try speckleops.validateColors(self.foreground, self.background);
        try speckleops.validateColorContrast(self.foreground, self.background);
    }
};

pub const Prepared = struct {
    spheres: []const Sphere,
    grid: ?QueryGrid = null,
    foreground: F,
    background: F,

    pub fn init(
        outer_alloc: std.mem.Allocator,
        local_alloc: std.mem.Allocator,
        params: Disk3DParams,
        mesh_type: geometrykernels.MeshType,
        coords: *const meshtypes.Coords,
        connect: *const meshtypes.Connect,
    ) !Prepared {
        try params.validate();
        std.debug.assert(connect.getNodesPerElem() == mesh_type.getNodesNum());

        const max_radius = @as(f64, params.radius) + params.jitter;
        var owners: std.AutoHashMapUnmanaged(Cell, Owner) = .empty;
        defer owners.deinit(local_alloc);
        const reserve_count = @min(32768, connect.getElemsNum() *| 2);
        try owners.ensureTotalCapacity(local_alloc, @intCast(reserve_count));
        var snapped: std.ArrayList(Sphere) = .empty;
        defer snapped.deinit(local_alloc);

        for (0..connect.getElemsNum()) |elem_idx| {
            var nodes: [9][3]f64 = @splat(@splat(0));
            for (connect.getElem(elem_idx), 0..) |node_idx, local_idx| {
                const point: [3]f64 = .{ coords.x(node_idx), coords.y(node_idx), coords.z(node_idx) };
                for (point) |coord| {
                    if (!std.math.isFinite(coord)) return error.Speckle3DCoordinateRange;
                }
                nodes[local_idx] = point;
            }
            const patch = specklediskgeom.Patch.init(mesh_type, nodes);
            const bounds = try CellBounds.init(patch.lo, patch.hi, max_radius, params.cell_size);

            var cell = bounds.lo;
            while (cell[2] <= bounds.hi[2]) : (cell[2] += 1) {
                cell[1] = bounds.lo[1];
                while (cell[1] <= bounds.hi[1]) : (cell[1] += 1) {
                    cell[0] = bounds.lo[0];
                    while (cell[0] <= bounds.hi[0]) : (cell[0] += 1) {
                        const sphere = drawSphere(cell, params) orelse continue;
                        var box_point: [3]f64 = undefined;
                        for (0..3) |axis| {
                            box_point[axis] = @min(patch.hi[axis], @max(patch.lo[axis], sphere.xyz[axis]));
                        }
                        if (distanceSq(sphere.xyz, box_point) > sphere.radius_sq) continue;
                        const point = patch.closest(sphere.xyz, sphere.radius_sq) orelse continue;
                        const dist_sq = distanceSq(sphere.xyz, point);

                        if (owners.count() == max_owner_cells) return error.Speckle3DCoordinateRange;
                        const entry = try owners.getOrPut(local_alloc, cell);
                        if (!entry.found_existing) entry.value_ptr.* = .{ .sphere = null };
                        const owner = entry.value_ptr;
                        if (owner.snapped_idx) |idx| {
                            // Elements are visited in order; an exact tie keeps the first hit.
                            if (dist_sq >= owner.best_dist_sq) continue;
                            snapped.items[idx].xyz = point;
                        } else {
                            owner.snapped_idx = snapped.items.len;
                            try snapped.append(local_alloc, .{ .xyz = point, .radius_sq = sphere.radius_sq });
                        }
                        owner.best_dist_sq = dist_sq;
                    }
                }
            }
        }
        const spheres = try outer_alloc.dupe(Sphere, snapped.items);
        errdefer outer_alloc.free(spheres);
        return .{
            .spheres = spheres,
            .grid = try QueryGrid.init(outer_alloc, spheres, @as(f64, params.cell_size) * 0.5),
            .foreground = params.foreground,
            .background = params.background,
        };
    }

    pub fn deinit(self: *Prepared, outer_alloc: std.mem.Allocator) void {
        if (self.grid) |grid| grid.deinit(outer_alloc);
        self.grid = null;
        outer_alloc.free(self.spheres);
        self.spheres = &.{};
    }

    pub fn sample(self: *const Prepared, coords: [3]F) F {
        const point: [3]f64 = .{ coords[0], coords[1], coords[2] };
        if (self.grid) |*grid| {
            for (grid.find(point)) |idx| {
                const sphere = self.spheres[idx];
                if (distanceSq(point, sphere.xyz) < sphere.radius_sq) return self.foreground;
            }
            return self.background;
        }
        for (self.spheres) |sphere| {
            if (distanceSq(point, sphere.xyz) < sphere.radius_sq) return self.foreground;
        }
        return self.background;
    }
};

// Index projected XY overlaps only; every candidate still gets the exact XYZ test.
// If the directory would be too sparse, use the exact sphere list directly.
const QueryGrid = struct {
    inv_size: f64,
    lo: [3]f64,
    hi: [3]f64,
    stride_y: usize,
    stride_z: usize,
    ends: []const usize,
    indices: []const usize,

    const BinBounds = struct { lo: [3]f64, hi: [3]f64 };

    fn sphereBounds(sphere: Sphere, inv_size: f64) BinBounds {
        const inf = std.math.inf(f64);
        const radius = std.math.nextAfter(f64, @sqrt(sphere.radius_sq), inf);
        var bounds: BinBounds = undefined;
        for (0..3) |axis| {
            if (axis == 2) {
                bounds.lo[axis] = 0;
                bounds.hi[axis] = 0;
                continue;
            }
            bounds.lo[axis] = @floor(std.math.nextAfter(f64, sphere.xyz[axis] - radius, -inf) * inv_size);
            bounds.hi[axis] = @floor(std.math.nextAfter(f64, sphere.xyz[axis] + radius, inf) * inv_size);
        }
        return bounds;
    }

    fn init(alloc: std.mem.Allocator, spheres: []const Sphere, bin_size: f64) !?QueryGrid {
        if (spheres.len < 8) return null;
        var grid: QueryGrid = undefined;
        const parts = std.math.frexp(bin_size);
        const exponent = parts.exponent - @as(i32, @intFromBool(parts.significand == 0.5));
        if (exponent < -1022 or exponent > 1022) return null;
        grid.inv_size = std.math.ldexp(@as(f64, 1), -exponent);
        grid.lo = @splat(std.math.inf(f64));
        grid.hi = @splat(-std.math.inf(f64));
        for (spheres) |sphere| {
            const bounds = sphereBounds(sphere, grid.inv_size);
            for (0..3) |axis| {
                grid.lo[axis] = @min(grid.lo[axis], bounds.lo[axis]);
                grid.hi[axis] = @max(grid.hi[axis], bounds.hi[axis]);
            }
        }
        const limit = @min(1 << 22, spheres.len *| 32 +| 128);
        var count: usize = 1;
        for (0..3) |axis| {
            const width = grid.hi[axis] - grid.lo[axis] + 1;
            if (!(width >= 1 and width <= @as(f64, @floatFromInt(limit / count)))) return null;
            if (axis == 1) grid.stride_y = count;
            if (axis == 2) grid.stride_z = count;
            count *= @intFromFloat(width);
        }
        const ends = try alloc.alloc(usize, count);
        errdefer alloc.free(ends);
        @memset(ends, 0);
        grid.ends = ends;
        for (spheres) |sphere| grid.insert(sphere, 0, ends, null);
        var total: usize = 0;
        for (ends) |*end| {
            const num = end.*;
            end.* = total;
            total = try std.math.add(usize, total, num);
        }
        const indices = try alloc.alloc(usize, total);
        errdefer alloc.free(indices);
        grid.indices = indices;
        for (spheres, 0..) |sphere, idx| grid.insert(sphere, idx, ends, indices);
        return grid;
    }

    fn insert(grid: *const QueryGrid, sphere: Sphere, idx: usize, ends: []usize, indices: ?[]usize) void {
        const bounds = sphereBounds(sphere, grid.inv_size);
        var lo: [3]usize = undefined;
        var hi: [3]usize = undefined;
        for (0..3) |axis| {
            lo[axis] = @intFromFloat(bounds.lo[axis] - grid.lo[axis]);
            hi[axis] = @intFromFloat(bounds.hi[axis] - grid.lo[axis]);
        }
        for (lo[2]..hi[2] + 1) |z| {
            for (lo[1]..hi[1] + 1) |y| {
                const base = z * grid.stride_z + y * grid.stride_y;
                for (ends[base + lo[0] .. base + hi[0] + 1]) |*end| {
                    if (indices) |items| items[end.*] = idx;
                    end.* += 1;
                }
            }
        }
    }

    fn find(grid: *const QueryGrid, point: [3]f64) []const usize {
        var bin: [3]usize = undefined;
        for (0..3) |axis| {
            const value = if (axis == 2) 0 else @floor(point[axis] * grid.inv_size);
            if (!(value >= grid.lo[axis] and value <= grid.hi[axis])) return &.{};
            bin[axis] = @intFromFloat(value - grid.lo[axis]);
        }
        const idx = bin[0] + bin[1] * grid.stride_y + bin[2] * grid.stride_z;
        const start = if (idx == 0) 0 else grid.ends[idx - 1];
        return grid.indices[start..grid.ends[idx]];
    }

    fn deinit(grid: QueryGrid, alloc: std.mem.Allocator) void {
        alloc.free(grid.ends);
        alloc.free(grid.indices);
    }
};

const Cell = [3]i64;
const Sphere = struct { xyz: [3]f64, radius_sq: f64 };
const Owner = struct {
    sphere: ?Sphere,
    snapped_idx: ?usize = null,
    best_dist_sq: f64 = undefined,
};

// Leave room for the u32 hash-map capacity and its load factor.
const max_owner_cells = 1 << 30;

const CellBounds = struct {
    lo: Cell,
    hi: Cell,

    fn init(lo: [3]f64, hi: [3]f64, radius: f64, cell_size: f64) !CellBounds {
        var bounds: CellBounds = undefined;
        var count: usize = 1;
        for (0..3) |axis| {
            const lo_cell = (lo[axis] - radius) / cell_size;
            const hi_cell = (hi[axis] + radius) / cell_size;
            // As for 3D Perlin, retain at least two fractional cell bits at renderer precision.
            const max_abs_cell = 0.25 / std.math.floatEps(F);
            if (!std.math.isFinite(lo_cell) or !std.math.isFinite(hi_cell) or
                @max(@abs(lo_cell), @abs(hi_cell)) > max_abs_cell)
                return error.Speckle3DCoordinateRange;
            if (radius * radius < std.math.floatMin(f64)) {
                // Subnormal squares do not have a relative error bound; keep the original halo.
                bounds.lo[axis] = @as(i64, @intFromFloat(@floor(lo_cell))) - 1;
                bounds.hi[axis] = @as(i64, @intFromFloat(@floor(hi_cell))) + 1;
            } else {
                // Allow roundoff in drawing a center and converting expanded bounds to cell units.
                const pad = 16 * std.math.floatEps(f64) * @max(1, @abs(lo_cell), @abs(hi_cell));
                bounds.lo[axis] = @intFromFloat(@floor(lo_cell - pad));
                bounds.hi[axis] = @intFromFloat(@floor(hi_cell + pad));
            }
            const width: u64 = @intCast(bounds.hi[axis] - bounds.lo[axis] + 1);
            if (width > max_owner_cells / count) return error.Speckle3DCoordinateRange;
            count *= @intCast(width);
        }
        return bounds;
    }
};

fn drawSphere(cell: Cell, params: Disk3DParams) ?Sphere {
    const x: u64 = @bitCast(cell[0]);
    const y: u64 = @bitCast(cell[1]);
    const z: u64 = @bitCast(cell[2]);
    const key = (x *% 0x9e3779b185ebca87) ^ (y *% 0xc2b2ae3d27d4eb4f) ^
        (z *% 0x165667b19e3779f9) ^ @as(u64, params.seed);
    if (hashUnit(key +% 0x9e3779b97f4a7c15, 53) >= params.occupancy) return null;
    const radius = @as(f64, params.radius) + @as(f64, params.jitter) * (2 * hashUnit(key +% 0x3c6ef372fe94f82a, 24) - 1);
    var xyz: [3]f64 = undefined;
    for (cell, 0..) |idx, axis| {
        const stream: u64 = axis + 3;
        const offset = hashUnit(key +% (stream *% 0x9e3779b97f4a7c15), 24);
        xyz[axis] = (@as(f64, @floatFromInt(idx)) + offset) * params.cell_size;
    }
    return .{ .xyz = xyz, .radius_sq = radius * radius };
}

fn hashUnit(key: u64, comptime bits: comptime_int) f64 {
    const a = (key ^ (key >> 30)) *% 0xbf58476d1ce4e5b9;
    const b = (a ^ (a >> 27)) *% 0x94d049bb133111eb;
    return @as(f64, @floatFromInt((b ^ (b >> 31)) >> (64 - bits))) / (1 << bits);
}

fn distanceSq(a: [3]f64, b: [3]f64) f64 {
    const dx = a[0] - b[0];
    const dy = a[1] - b[1];
    const dz = a[2] - b[2];
    return dx * dx + dy * dy + dz * dz;
}

test "Disk3D validates physical controls and representable owner bounds" {
    const valid: Disk3DParams = .{ .radius = 0.5, .cell_size = 1, .jitter = 0.25 };
    try valid.validate();
    var params = valid;
    params.jitter = 0.26;
    try std.testing.expectError(error.InvalidSpeckleJitter, params.validate());
    params = valid;
    params.cell_size = std.math.inf(F);
    try std.testing.expectError(error.InvalidSpeckleCellSize, params.validate());
    params = valid;
    params.occupancy = 0;
    try std.testing.expectError(error.InvalidSpeckleOccupancy, params.validate());
    params = valid;
    params.radius = 0;
    try std.testing.expectError(error.InvalidSpeckleRadius, params.validate());
    params = valid;
    params.foreground = params.background;
    try std.testing.expectError(error.SpeckleColorsMustDiffer, params.validate());
    try std.testing.expectError(error.Speckle3DCoordinateRange, CellBounds.init(.{ -1e30, 0, 0 }, .{ -1e30, 0, 0 }, 1, 1));
    try std.testing.expectError(error.Speckle3DCoordinateRange, CellBounds.init(@splat(-1000), @splat(1000), 1, 1));
}

test "Disk3D signed owner hash fixes anchored center, occupancy and jitter independently" {
    const cell: Cell = .{ -2, 3, -1 };
    var params: Disk3DParams = .{ .radius = 0.5, .cell_size = 2, .jitter = 0.125, .seed = 37, .occupancy = 0.8 };
    const scale: f64 = 16777216.0;
    const radius = 0.5 + 0.125 * (2.0 * 2436185 / scale - 1.0);
    const expected = Sphere{
        .xyz = .{ 2.0 * (-2.0 + 14395257 / scale), 2.0 * (3.0 + 5010773 / scale), 2.0 * (-1.0 + 3863812 / scale) },
        .radius_sq = radius * radius,
    };
    try std.testing.expectEqual(expected, drawSphere(cell, params).?);
    params.occupancy = 0.7;
    try std.testing.expectEqual(@as(?Sphere, null), drawSphere(cell, params));
    params.occupancy = 1;
    try std.testing.expectEqual(expected, drawSphere(cell, params).?);
    params.seed = 38;
    try std.testing.expectEqual([3]f64{ 2.0 * (-2.0 + 1885782 / scale), 2.0 * (3.0 + 5411151 / scale), 2.0 * (-1.0 + 15119986 / scale) }, drawSphere(cell, params).?.xyz);
}

test "Disk3D snaps each owner once and matches an analytic rectangular surface" {
    const allocator = std.testing.allocator;
    var coord_mem = [_]F{ -1.5, -1.25, 0.25, 1.5, -1.25, 0.25, 1.5, 1.25, 0.25, -1.5, 1.25, 0.25 };
    var connect_mem = [_]usize{ 0, 1, 2, 0, 2, 3 };
    const coords = meshtypes.Coords.init(&coord_mem, 4);
    const connect = meshtypes.Connect.init(&connect_mem, 2, 3);
    const params: Disk3DParams = .{ .radius = 0.625, .jitter = 0.125, .cell_size = 0.75, .occupancy = 0.72 };
    var prepared = try Prepared.init(allocator, allocator, params, .tri3, &coords, &connect);
    defer prepared.deinit(allocator);

    // Brute force a fixed cube, independent of element bounds and closest-point geometry.
    var reference: std.ArrayList(Sphere) = .empty;
    defer reference.deinit(allocator);
    for (0..9) |z| {
        for (0..9) |y| {
            for (0..9) |x| {
                const owner: Cell = .{ @as(i64, @intCast(x)) - 4, @as(i64, @intCast(y)) - 4, @as(i64, @intCast(z)) - 4 };
                const sphere = drawSphere(owner, params) orelse continue;
                const px = std.math.clamp(sphere.xyz[0], -1.5, 1.5);
                const py = std.math.clamp(sphere.xyz[1], -1.25, 1.25);
                const dx = sphere.xyz[0] - px;
                const dy = sphere.xyz[1] - py;
                const dz = sphere.xyz[2] - 0.25;
                if (dx * dx + dy * dy + dz * dz <= sphere.radius_sq)
                    try reference.append(allocator, .{ .xyz = .{ px, py, 0.25 }, .radius_sq = sphere.radius_sq });
            }
        }
    }
    try std.testing.expect(reference.items.len > 0);
    try std.testing.expectEqual(reference.items.len, prepared.spheres.len);
    for (reference.items) |expected| {
        var matches: usize = 0;
        for (prepared.spheres) |actual| {
            if (actual.radius_sq == expected.radius_sq and distanceSq(actual.xyz, expected.xyz) < 1e-24) matches += 1;
        }
        try std.testing.expectEqual(@as(usize, 1), matches);
    }
    for (0..9) |z| {
        for (0..25) |y| {
            for (0..29) |x| {
                const xyz: [3]F = .{
                    @as(F, @floatFromInt(x)) * 0.125 - 1.75,
                    @as(F, @floatFromInt(y)) * 0.125 - 1.5,
                    @as(F, @floatFromInt(z)) * 0.25 - 0.75,
                };
                var color = params.background;
                for (reference.items) |sphere| {
                    const dx = @as(f64, xyz[0]) - sphere.xyz[0];
                    const dy = @as(f64, xyz[1]) - sphere.xyz[1];
                    const dz = @as(f64, xyz[2]) - 0.25;
                    if (dx * dx + dy * dy + dz * dz < sphere.radius_sq) {
                        color = params.foreground;
                        break;
                    }
                }
                try std.testing.expectEqual(color, prepared.sample(xyz));
            }
        }
    }
}

test "Disk3D retains tangent owners and uses element order only for ties" {
    const allocator = std.testing.allocator;
    const params: Disk3DParams = .{ .radius = 0.125, .cell_size = 1, .seed = 37 };
    const origin = drawSphere(.{ 0, 0, 0 }, params).?.xyz;
    const x: F = @floatCast(origin[0]);
    const y: F = @floatCast(origin[1]);
    const z: F = @floatCast(origin[2]);
    for ([_]F{ 0.125, 0.0625 }) |lower_distance| {
        var coord_mem = [_]F{
            x, y, z + 0.125,          x + 0.125, y, z + 0.125,          x, y + 0.125, z + 0.125,
            x, y, z - lower_distance, x + 0.125, y, z - lower_distance, x, y + 0.125, z - lower_distance,
        };
        const coords = meshtypes.Coords.init(&coord_mem, 6);
        for (0..2) |first| {
            const a = 3 * first;
            const b = 3 - a;
            var connect_mem = [_]usize{ a, a + 1, a + 2, b, b + 1, b + 2 };
            const connect = meshtypes.Connect.init(&connect_mem, 2, 3);
            var prepared = try Prepared.init(allocator, allocator, params, .tri3, &coords, &connect);
            defer prepared.deinit(allocator);
            var matches: usize = 0;
            for (prepared.spheres) |sphere| {
                if (sphere.xyz[0] != x or sphere.xyz[1] != y) continue;
                const expected_z = if (first == 0 and lower_distance == 0.125) z + 0.125 else z - lower_distance;
                try std.testing.expectEqual(@as(f64, expected_z), sphere.xyz[2]);
                matches += 1;
            }
            try std.testing.expectEqual(@as(usize, 1), matches);
        }
    }
}

test "Disk3D sampling uses a strict Euclidean union and preserves endpoint colors" {
    const prepared: Prepared = .{
        .spheres = &.{ .{ .xyz = .{ 0, 0, 0 }, .radius_sq = 1 }, .{ .xyz = .{ 0, 0, 1 }, .radius_sq = 0.25 } },
        .foreground = 0.8,
        .background = 0.2,
    };
    try std.testing.expectEqual(prepared.foreground, prepared.sample(.{ 0, 0, 0.75 }));
    try std.testing.expectEqual(prepared.foreground, prepared.sample(.{ 0, 0, 1 }));
    try std.testing.expectEqual(prepared.background, prepared.sample(.{ 0, 0, 1.5 }));
    try std.testing.expectEqual(prepared.background, prepared.sample(.{ 0.75, 0.75, 0 }));
    try std.testing.expectEqual(prepared.background, prepared.sample(.{ 1, 0, 0 }));
}

test "Disk3D projected cells agree bitwise with the list at hard edges and across stacked layers" {
    const alloc = std.testing.allocator;
    var spheres: [10]Sphere = undefined;
    for (&spheres, 0..) |*sphere, idx| {
        const col: f64 = @floatFromInt(idx % 5);
        const layer: f64 = @floatFromInt(idx / 5);
        sphere.* = .{ .xyz = .{ -2.125 + col * 0.5, -0.125, 3 * layer }, .radius_sq = 0.015625 };
    }
    const grid = (try QueryGrid.init(alloc, &spheres, 0.2)).?;
    defer grid.deinit(alloc);
    const list: Prepared = .{ .spheres = &spheres, .foreground = -0.0, .background = 0.875 };
    var indexed = list;
    indexed.grid = grid;
    const Bits = @Int(.unsigned, @bitSizeOf(F));
    const inf = std.math.inf(F);
    for (spheres) |sphere| {
        const edge: F = @floatCast(sphere.xyz[0] - 0.125);
        const points = [_]F{ std.math.nextAfter(F, edge, -inf), edge, std.math.nextAfter(F, edge, inf) };
        for (points) |x| {
            for ([_]F{ 0, 0.125, 0.25, 3 }) |height| {
                const xyz: [3]F = .{ x, -0.125, @as(F, @floatCast(sphere.xyz[2])) + height };
                try std.testing.expectEqual(@as(Bits, @bitCast(list.sample(xyz))), @as(Bits, @bitCast(indexed.sample(xyz))));
            }
        }
    }
    var sparse = spheres;
    sparse[0].xyz[0] = -1e6;
    try std.testing.expect((try QueryGrid.init(alloc, &sparse, 0.2)) == null);
}

test "Disk3D subnormal radius squares retain the original owner halo" {
    const radius = 2e-162;
    const bounds = try CellBounds.init(@splat(0), @splat(0), radius, 1e-161);
    try std.testing.expectEqual(@as(Cell, @splat(-2)), bounds.lo);
    try std.testing.expectEqual(@as(Cell, @splat(1)), bounds.hi);
}

test "Disk3D releases both scratch and persistent allocations on failure" {
    const Probe = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var coord_mem = [_]F{ 0, 0, 0, 2, 0, 0, 0, 2, 0 };
            var connect_mem = [_]usize{ 0, 1, 2 };
            const coords = meshtypes.Coords.init(&coord_mem, 3);
            const connect = meshtypes.Connect.init(&connect_mem, 1, 3);
            var prepared = try Prepared.init(allocator, allocator, .{ .radius = 0.75, .cell_size = 1 }, .tri3, &coords, &connect);
            defer prepared.deinit(allocator);
            try std.testing.expect(prepared.spheres.len > 0);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Probe.run, .{});
}

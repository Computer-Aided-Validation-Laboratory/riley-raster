// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------

const std = @import("std");
const bernstein = @import("bernstein.zig");
const elemfacing = @import("elemfacing.zig");
const rasterconfig = @import("rasterconfig.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;

pub const Certificate = enum(u8) { unknown, injective };

const UV = [2]usize;
const triangle = [6]UV{ .{ 0, 0 }, .{ 2, 0 }, .{ 0, 2 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const quad = [9]UV{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 }, .{ 1, 0 }, .{ 2, 1 }, .{ 1, 2 }, .{ 0, 1 }, .{ 1, 1 } };
const bilinear = [4]UV{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const Vec3 = @Vector(3, f64);
const eps = std.math.floatEps(f64);

pub fn classify(
    comptime N: usize,
    config: rasterconfig.MultirootPatchCertificate,
    controls: elemfacing.Controls(bernstein.controlCount(N)),
    parent_scale: Vec3,
) Certificate {
    @setFloatMode(.strict);
    if (config == .bernstein) return .unknown;
    const lattice = comptime if (N == 6) triangle else if (N == 4) bilinear else quad;
    var points: [lattice.len]Vec3 = undefined;
    var scale = parent_scale;
    for (&points, 0..) |*point, ii| {
        point.* = .{ controls.x[ii], controls.y[ii], controls.z[ii] };
        scale = @max(scale, @abs(point.*));
    }
    if (@reduce(.Or, !(scale < @as(Vec3, @splat(0x1p100))))) return .unknown;

    // Child nodal restriction uses dyadic weights with absolute sum <= 9.
    // The nodal-to-Bernstein transform has absolute row sum <= 9.
    const err = @as(Vec3, @splat(1024 * eps)) * scale;
    const near = buildconfig.config.tol.culling.projective_z_min;
    for (points) |point| {
        if (!(point[2] > near + 2 * err[2])) return .unknown;
    }

    const unique = switch (config) {
        .bernstein => unreachable,
        .bernstein_solzhu => compatible(lattice, &points, scale),
        .bernstein_jac => normalisedJacobian(N, lattice, &points, scale, err[2]),
    };
    return if (unique) .injective else .unknown;
}

fn orient(a: UV, b: UV, c: UV) i32 {
    const bx = @as(i32, @intCast(b[0])) - @as(i32, @intCast(a[0]));
    const by = @as(i32, @intCast(b[1])) - @as(i32, @intCast(a[1]));
    const cx = @as(i32, @intCast(c[0])) - @as(i32, @intCast(a[0]));
    const cy = @as(i32, @intCast(c[1])) - @as(i32, @intCast(a[1]));
    return bx * cy - by * cx;
}

fn orientedTriplets(comptime lattice: anytype) []const [3]u8 {
    return comptime blk: {
        var count = 0;
        var triplets: [84][3]u8 = undefined;
        for (0..lattice.len) |ii| {
            for (ii + 1..lattice.len) |jj| {
                for (jj + 1..lattice.len) |kk| {
                    const sign = orient(lattice[ii], lattice[jj], lattice[kk]);
                    if (sign == 0) continue;
                    triplets[count] = if (sign > 0)
                        .{ ii, jj, kk }
                    else
                        .{ ii, kk, jj };
                    count += 1;
                }
            }
        }
        const result = triplets[0..count].*;
        break :blk &result;
    };
}

fn compatible(comptime lattice: anytype, points: *const [lattice.len]Vec3, scale: Vec3) bool {
    @setFloatMode(.strict);
    const triplets = comptime orientedTriplets(lattice);
    // Each vertex pair belongs to a tested triple, so strict signs also
    // establish that the projected vertices are distinct.
    const margin = (32768 * eps) * scale[0] * scale[1] * scale[2];
    var first = true;
    var reflected = false;
    for (triplets) |ijk| {
        const a = points[ijk[0]];
        const b = points[ijk[1]];
        const c = points[ijk[2]];
        const det = a[0] * (b[1] * c[2] - b[2] * c[1]) +
            a[1] * (b[2] * c[0] - b[0] * c[2]) +
            a[2] * (b[0] * c[1] - b[1] * c[0]);
        if (!(@abs(det) > margin)) return false;
        if (first) reflected = det < 0;
        if ((det < 0) != reflected) return false;
        first = false;
    }
    return true;
}

fn choose(n: usize, k: usize) f64 {
    if (k == 0 or k == n) return 1;
    if (n == 4 and k == 2) return 6;
    return @floatFromInt(n);
}

fn basisWeight(comptime tri: bool, degree: usize, uv: UV) f64 {
    return choose(degree, uv[0]) * choose(
        if (tri) degree - uv[0] else degree,
        uv[1],
    );
}

fn elevatedDerivative(
    comptime tri: bool,
    comptime degree: usize,
    comptime lattice: anytype,
    points: *const [lattice.len]Vec3,
    comptime axis: usize,
) [lattice.len]Vec3 {
    @setFloatMode(.strict);
    var grid: [3][3]Vec3 = undefined;
    for (lattice, points) |uv, p| grid[uv[0]][uv[1]] = p;
    var result: [lattice.len]Vec3 = undefined;
    for (lattice, &result) |uv, *deriv| {
        deriv.* = @splat(0);
        const n = if (tri) degree - uv[0] - uv[1] else degree - uv[axis];
        if (n != 0) {
            var next = uv;
            next[axis] += 1;
            deriv.* += @as(Vec3, @splat(@floatFromInt(n))) *
                (grid[next[0]][next[1]] - grid[uv[0]][uv[1]]);
        }
        if (uv[axis] != 0) {
            var prev = uv;
            prev[axis] -= 1;
            deriv.* += @as(Vec3, @splat(@floatFromInt(uv[axis]))) *
                (grid[uv[0]][uv[1]] - grid[prev[0]][prev[1]]);
        }
        if (tri and uv[1 - axis] != 0) {
            var prev = uv;
            prev[1 - axis] -= 1;
            var next = prev;
            next[axis] += 1;
            deriv.* += @as(Vec3, @splat(@floatFromInt(uv[1 - axis]))) *
                (grid[next[0]][next[1]] - grid[prev[0]][prev[1]]);
        }
    }
    return result;
}

fn normalisedJacobian(
    comptime N: usize,
    comptime lattice: anytype,
    points: *const [lattice.len]Vec3,
    scale: Vec3,
    depth_error: f64,
) bool {
    @setFloatMode(.strict);
    const tri = N == 6;
    const degree = if (N == 4) 1 else 2;
    const du = elevatedDerivative(tri, degree, lattice, points, 0);
    const dv = elevatedDerivative(tri, degree, lattice, points, 1);
    var p: Vec3 = @splat(0);
    var pu: Vec3 = @splat(0);
    var pv: Vec3 = @splat(0);
    var min_z = std.math.inf(f64);
    for (lattice, points, du, dv) |uv, point, u, v| {
        const weight = basisWeight(tri, degree, uv) *
            (if (tri) @as(f64, 1.0 / 9.0) else if (degree == 1) 0.25 else 0.0625);
        const w: Vec3 = @splat(weight);
        p += w * point;
        pu += w * u;
        pv += w * v;
        min_z = @min(min_z, point[2]);
    }
    const dxu = p[2] * pu[0] - p[0] * pu[2];
    const dyu = p[2] * pu[1] - p[1] * pu[2];
    const dxv = p[2] * pv[0] - p[0] * pv[2];
    const dyv = p[2] * pv[1] - p[1] * pv[2];
    const det = dxu * dyv - dxv * dyu;
    if (det == 0) return false;
    const factor = p[2] * p[2] / det;
    const a = [2][2]f64{ .{ factor * dyv, -factor * dxv }, .{ -factor * dyu, factor * dxu } };

    const side = 2 * degree + 1;
    var h = std.mem.zeroes([side][side][2][2]f64);
    for (lattice, points) |i, pi| {
        for (lattice, points, du, dv) |j, pj, uj, vj| {
            const k = UV{ i[0] + j[0], i[1] + j[1] };
            const w = basisWeight(tri, degree, i) * basisWeight(tri, degree, j) /
                basisWeight(tri, 2 * degree, k);
            for (a, &h[k[0]][k[1]], 0..) |row, *coeff, rr| {
                for ([_]Vec3{ uj, vj }, coeff, 0..) |deriv, *value, cc| {
                    const dx = pi[2] * deriv[0] - pi[0] * deriv[2];
                    const dy = pi[2] * deriv[1] - pi[1] * deriv[2];
                    const diag = if (rr == cc) pi[2] * pj[2] else 0;
                    value.* += w * (diag - row[0] * dx - row[1] * dy);
                }
            }
        }
    }
    const zlo = min_z - 2 * depth_error;
    const z2 = zlo * zlo * (1 - 4 * eps);
    for (a, 0..) |row, rr| {
        var bounds: [2]f64 = .{ 0, 0 };
        for (&h) |*column| {
            for (column) |coeff| {
                for (&bounds, coeff[rr]) |*bound, value| {
                    if (!std.math.isFinite(value)) return false;
                    bound.* = @max(bound.*, @abs(value));
                }
            }
        }
        // Each output coefficient sums positive Bernstein product weights
        // totalling one. Allow for control perturbations and all arithmetic.
        const margin = (131072 * eps) * scale[2] *
            (scale[2] + @abs(row[0]) * scale[0] + @abs(row[1]) * scale[1]);
        if (!(bounds[0] + bounds[1] + 2 * margin < z2)) return false;
    }
    return true;
}

pub const DepthBounds = struct {
    near_inv: F = 0,
    // Lower affine bound on inverse depth in ideal raster coordinates,
    // with the camera offsets removed.
    plane: [3]F = @splat(0),
};

pub fn boundDepth(
    comptime N: usize,
    controls: elemfacing.Controls(bernstein.controlCount(N)),
    scale: Vec3,
) DepthBounds {
    @setFloatMode(.strict);
    const last = if (N == 6) 2 else 3;
    const err = (2048 * eps) * @max(scale[2], -@reduce(.Min, @as(@Vector(bernstein.controlCount(N), f64), controls.z)), @reduce(.Max, @as(@Vector(bernstein.controlCount(N), f64), controls.z)));
    var min_z = std.math.inf(f64);
    for (controls.z) |z| min_z = @min(min_z, z);
    min_z -= err;
    if (!(min_z > buildconfig.config.tol.culling.projective_z_min)) return .{};

    const x0 = controls.x[0] / controls.z[0];
    const y0 = controls.y[0] / controls.z[0];
    const dx1 = controls.x[1] / controls.z[1] - x0;
    const dy1 = controls.y[1] / controls.z[1] - y0;
    const dx2 = controls.x[last] / controls.z[last] - x0;
    const dy2 = controls.y[last] / controls.z[last] - y0;
    const det = dx1 * dy2 - dx2 * dy1;
    if (!(@abs(det) > 16 * eps * (@abs(dx1 * dy2) + @abs(dx2 * dy1))))
        return .{ .near_inv = (1 + 4 * eps) / min_z };
    const dw1 = 1 / controls.z[1] - 1 / controls.z[0];
    const dw2 = 1 / controls.z[last] - 1 / controls.z[0];
    const a = (dw1 * dy2 - dw2 * dy1) / det;
    const b = (dx1 * dw2 - dx2 * dw1) / det;

    // Keep the fitted slopes and move the intercept below every lifted
    // control (X/Z, Y/Z, 1/Z). The rational Bernstein weights preserve
    // the inequality for every point on the patch.
    var c = std.math.inf(f64);
    for (controls.x, controls.y, controls.z) |x, y, z| {
        const ax = a * x;
        const by = b * y;
        const margin = 16 * eps * (1 + @abs(ax) + @abs(by)) +
            2048 * eps * (@abs(a) * @max(scale[0], @abs(x)) +
                @abs(b) * @max(scale[1], @abs(y)));
        const numerator = 1 - ax - by - margin;
        const bound = numerator / (if (numerator >= 0) z + err else z - err);
        if (!std.math.isFinite(bound)) return .{ .near_inv = (1 + 4 * eps) / min_z };
        c = @min(c, bound - 4 * eps * @abs(bound));
    }
    return .{ .near_inv = (1 + 4 * eps) / min_z, .plane = .{ a, b, c } };
}

fn excludeFarther(depth: []const DepthBounds, child: u4, ray: [2]F) u16 {
    @setFloatMode(.strict);
    const plane = depth[child].plane;
    const ax = plane[0] * ray[0];
    const by = plane[1] * ray[1];
    const lower = ax + by + plane[2] -
        16 * std.math.floatEps(F) * (@abs(ax) + @abs(by) + @abs(plane[2]));
    var mask: u16 = 0;
    for (depth, 0..) |other, ii| {
        if (other.near_inv > 0 and
            lower - other.near_inv > buildconfig.config.tol.geometry.depth_buff_inv_z_cmp)
        {
            mask |= @as(u16, 1) << @as(u4, @intCast(ii));
        }
    }
    return mask;
}

pub const RefinementPlan = packed struct(u8) {
    keep: u4 = 0,
    refine: u4 = 0,

    pub fn leafCount(self: RefinementPlan) usize {
        return @as(usize, @popCount(self.keep)) + 4 * @as(usize, @popCount(self.refine));
    }

    fn firstLeaf(self: RefinementPlan, coarse: u3) u4 {
        const earlier = (@as(u4, 1) << @as(u2, @intCast(coarse))) - 1;
        return @as(u4, @popCount(self.keep & earlier)) +
            4 * @as(u4, @popCount(self.refine & earlier));
    }
};

pub fn resolve(
    comptime N: usize,
    remaining: u16,
    refined: bool,
    plan: ?RefinementPlan,
    unique: u16,
    depth: ?[]const DepthBounds,
    ray: [2]F,
    xi: F,
    eta: F,
    norm_resid: F,
) u16 {
    if (remaining & unique == 0 or !(norm_resid <= buildconfig.config.tol.newton.norm_resid * 0.01))
        return remaining;
    const coarse = locateChild(N, xi, eta) orelse return remaining;
    const bit = @as(u4, 1) << @as(u2, @intCast(coarse));
    const first: u4 = if (plan) |p| p.firstLeaf(coarse) else @as(u4, coarse) * 4;
    const split = if (plan) |p| p.refine & bit != 0 else refined;
    if (plan) |p| if ((p.keep | p.refine) & bit == 0) return remaining;
    const child: u4 = if (split) blk: {
        const local: [2]F = if (N == 6)
            switch (coarse) {
                0 => .{ 2 * xi, 2 * eta },
                1 => .{ 2 * xi - 1, 2 * eta },
                2 => .{ 2 * xi, 2 * eta - 1 },
                3 => .{ 2 * (xi + eta) - 1, 1 - 2 * xi },
                else => unreachable,
            }
        else
            .{ 2 * xi + (if (coarse & 1 == 0) @as(F, 1) else -1), 2 * eta + (if (coarse & 2 == 0) @as(F, 1) else -1) };
        const fine = locateChild(N, local[0], local[1]) orelse return remaining;
        break :blk first + fine;
    } else if (plan != null) first else coarse;
    const hit_bit = @as(u16, 1) << child;
    if (remaining & unique & hit_bit == 0) return remaining;
    const unresolved = remaining & ~hit_bit;
    if (unresolved == 0) return 0;
    const farther = if (depth) |bounds| excludeFarther(bounds, child, ray) else 0;
    return unresolved & ~farther;
}

fn locateChild(comptime N: usize, xi: F, eta: F) ?u3 {
    // Experimental ownership guard for approximate Newton roots. Keep seeds
    // eligible near any outer or shared boundary.
    const margin = 0.001;
    return if (N == 6) blk: {
        if (@min(xi, eta, 1 - xi - eta) <= margin or
            @min(@abs(xi - 0.5), @abs(eta - 0.5), @abs(xi + eta - 0.5)) <= margin)
            return null;
        break :blk if (xi > 0.5) 1 else if (eta > 0.5) 2 else if (xi + eta > 0.5) 3 else 0;
    } else blk: {
        if (@min(@abs(xi), @abs(eta), 1 - @abs(xi), 1 - @abs(eta)) <= margin)
            return null;
        break :blk @as(u3, @intFromBool(xi > 0)) + 2 * @as(u3, @intFromBool(eta > 0));
    };
}

test "certificate orientation counts and affine triangle" {
    try std.testing.expectEqual(17, orientedTriplets(triangle).len);
    try std.testing.expectEqual(76, orientedTriplets(quad).len);
    const controls: elemfacing.Controls(6) = .{
        .x = .{ 0, 2, 0, 1, 1, 0 },
        .y = .{ 0, 0, -2, 0, -1, -1 },
        .z = @splat(1),
    };
    try std.testing.expectEqual(.unknown, classify(6, .bernstein, controls, .{ 2, 2, 1 }));
    try std.testing.expectEqual(.injective, classify(6, .bernstein_solzhu, controls, .{ 2, 2, 1 }));
    try std.testing.expectEqual(.injective, classify(6, .bernstein_jac, controls, .{ 2, 2, 1 }));
    var clipped = controls;
    clipped.z[0] = -1;
    try std.testing.expectEqual(.unknown, classify(6, .bernstein_solzhu, clipped, .{ 2, 2, 1 }));
}

test "ownership follows the hit and preserves shared edges" {
    try std.testing.expectEqual(0b0011, resolve(6, 0b1011, false, null, 0b1001, null, .{ 0, 0 }, 0.3, 0.3, 0));
    try std.testing.expectEqual(0b1011, resolve(6, 0b1011, false, null, 0b1001, null, .{ 0, 0 }, 0.25, 0.25, 0));
    try std.testing.expectEqual(0b0000, resolve(9, 0b0100, false, null, 0b0100, null, .{ 0, 0 }, -0.3, 0.3, 0));
}

test "affine quad and tensor fold certificates" {
    var controls: elemfacing.Controls(9) = undefined;
    for (quad, 0..) |uv, ii| {
        controls.x[ii] = @floatFromInt(uv[0]);
        controls.y[ii] = -@as(f64, @floatFromInt(uv[1]));
        controls.z[ii] = 1;
    }
    for ([_]rasterconfig.MultirootPatchCertificate{ .bernstein_solzhu, .bernstein_jac }) |mode| {
        try std.testing.expectEqual(.injective, classify(9, mode, controls, .{ 2, 2, 1 }));
        var reflected = controls;
        for (&reflected.x) |*x| x.* = -x.*;
        try std.testing.expectEqual(.injective, classify(9, mode, reflected, .{ 2, 2, 1 }));
        var folded = controls;
        for (quad, &folded.x) |uv, *x| {
            x.* = if (uv[0] == 1) -1 else 1;
        }
        try std.testing.expectEqual(.unknown, classify(9, mode, folded, .{ 2, 2, 1 }));
    }
}

test "ray-specific depth exclusion preserves ties and unknown intervals" {
    const depth = [4]DepthBounds{
        .{ .near_inv = 5, .plane = .{ 1, 0, 3 } },
        .{ .near_inv = 3 },
        .{ .near_inv = 4 },
        .{},
    };
    try std.testing.expectEqual(0b1100, resolve(9, 0b1111, false, null, 0b0001, &depth, .{ 1, 0 }, -0.3, -0.3, 0));
    try std.testing.expectEqual(0b1110, resolve(9, 0b1111, false, null, 0b0001, &depth, .{ 0, 0 }, -0.3, -0.3, 0));
    try std.testing.expectEqual(0b1111, resolve(9, 0b1111, false, null, 0b0001, &depth, .{ 1, 0 }, 0, -0.3, 0));
}

test "lifted control plane bounds perspective depth on a planar quad" {
    if (F != f64) return error.SkipZigTest;
    const controls: elemfacing.Controls(4) = .{
        .x = .{ 0, 1, 1, 0 },
        .y = .{ 0, 0, 1, 1 },
        .z = .{ 1, 2, 2, 1 },
    };
    const bounds = boundDepth(4, controls, .{ 1, 1, 2 });
    // Z = 1 + X, so 1/Z = 1 - X/Z across the projected patch.
    for ([_]f64{ 0, 0.2, 0.5 }) |x| {
        const lower = bounds.plane[0] * x + bounds.plane[2];
        try std.testing.expect(lower <= 1 - x);
        try std.testing.expectApproxEqAbs(1 - x, lower, 1e-10);
    }
    try std.testing.expect(bounds.near_inv >= 1);
}

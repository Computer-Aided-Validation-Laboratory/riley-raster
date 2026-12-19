// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------
const std = @import("std");
const bernstein = @import("bernstein.zig");
const elemfacing = @import("elemfacing.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;

const UV = [2]usize;
const triangle = [6]UV{ .{ 0, 0 }, .{ 2, 0 }, .{ 0, 2 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const quad = [9]UV{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 }, .{ 1, 0 }, .{ 2, 1 }, .{ 1, 2 }, .{ 0, 1 }, .{ 1, 1 } };
const bilinear = [4]UV{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const Vec3 = @Vector(3, f64);
const eps = std.math.floatEps(f64);

pub fn isInjective(
    comptime N: usize,
    controls: elemfacing.Controls(bernstein.controlCount(N)),
    parent_scale: Vec3,
) bool {
    @setFloatMode(.strict);
    const lattice = comptime if (N == 6) triangle else if (N == 4) bilinear else quad;
    var points: [lattice.len]Vec3 = undefined;
    var scale = parent_scale;
    for (&points, 0..) |*point, ii| {
        point.* = .{ controls.x[ii], controls.y[ii], controls.z[ii] };
        scale = @max(scale, @abs(point.*));
    }
    if (@reduce(.Or, !(scale < @as(Vec3, @splat(0x1p100))))) return false;

    // Bound control error from child restriction and nodal-to-Bernstein conversion.
    const depth_margin = 2048 * eps * scale[2];
    const near = buildconfig.config.tol.culling.projective_z_min;
    for (points) |point| {
        if (!(point[2] > near + depth_margin)) return false;
    }

    return compatible(lattice, &points, scale);
}

pub fn injectiveChildMask(leaves: anytype) u8 {
    var mask: u8 = 0;
    for (leaves, 0..) |leaf, ii| {
        if (leaf.injective) mask |= @as(u8, 1) << @as(u3, @intCast(ii));
    }
    return mask;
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

pub fn resolve(
    comptime N: usize,
    remaining: u8,
    unique: u8,
    xi: F,
    eta: F,
    norm_resid: F,
) u8 {
    if (remaining & unique == 0 or !(norm_resid <= buildconfig.config.tol.newton.norm_resid * 0.01))
        return remaining;
    // Experimental ownership guard for approximate Newton roots. Keep seeds
    // eligible near any outer or shared boundary.
    const margin = 0.001;
    const child: u3 = if (N == 6) blk: {
        if (@min(xi, eta, 1 - xi - eta) <= margin or
            @min(@abs(xi - 0.5), @abs(eta - 0.5), @abs(xi + eta - 0.5)) <= margin)
            return remaining;
        break :blk if (xi > 0.5) 1 else if (eta > 0.5) 2 else if (xi + eta > 0.5) 3 else 0;
    } else blk: {
        if (@min(@abs(xi), @abs(eta), 1 - @abs(xi), 1 - @abs(eta)) <= margin)
            return remaining;
        break :blk @as(u3, @intFromBool(xi > 0)) + 2 * @as(u3, @intFromBool(eta > 0));
    };
    return remaining & ~(unique & (@as(u8, 1) << child));
}

test "Sottile–Zhu certifies affine controls with positive projective depth" {
    try std.testing.expectEqual(17, orientedTriplets(triangle).len);
    try std.testing.expectEqual(76, orientedTriplets(quad).len);
    var controls: elemfacing.Controls(6) = .{
        .x = .{ 0, 2, 0, 1, 1, 0 },
        .y = .{ 0, 0, -2, 0, -1, -1 },
        .z = @splat(1),
    };
    try std.testing.expect(isInjective(6, controls, .{ 2, 2, 1 }));
    controls.z[0] = -1;
    try std.testing.expect(!isInjective(6, controls, .{ 2, 2, 1 }));
}

test "resolved roots retire only their certified child away from boundaries" {
    try std.testing.expectEqual(@as(u8, 0b0110), resolve(6, 0b0111, 0b0001, 0.2, 0.2, 0));
    try std.testing.expectEqual(@as(u8, 0b0111), resolve(6, 0b0111, 0b0001, 0.2, 0.3, 0));
    try std.testing.expectEqual(@as(u8, 0b0111), resolve(6, 0b0111, 0b0001, 0.7, 0.1, 0));
    try std.testing.expectEqual(@as(u8, 0b0110), resolve(9, 0b0111, 0b0001, -0.5, -0.5, 0));
}

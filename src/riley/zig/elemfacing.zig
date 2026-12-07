// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------
const std = @import("std");
const bernstein = @import("bernstein.zig");
const F = @import("buildconfig.zig").F;

const Vec3 = @Vector(3, f64);
const eps = std.math.floatEps(f64);
const tensor_order = [3][3]usize{ .{ 0, 7, 3 }, .{ 4, 8, 6 }, .{ 1, 5, 2 } };

pub const Facing = enum {
    front,
    back,
    uncertain,
};

pub fn Controls(comptime K: usize) type {
    return struct { x: [K]f64, y: [K]f64, z: [K]f64 };
}

pub fn buildControls(comptime N: usize, x: [N]F, y: [N]F, z: [N]F) Controls(bernstein.controlCount(N)) {
    return .{
        .x = bernstein.controlAxis(f64, N, @as(@Vector(N, f64), @floatCast(@as(@Vector(N, F), x)))),
        .y = bernstein.controlAxis(f64, N, @as(@Vector(N, f64), @floatCast(@as(@Vector(N, F), y)))),
        .z = bernstein.controlAxis(f64, N, @as(@Vector(N, f64), @floatCast(@as(@Vector(N, F), z)))),
    };
}

pub fn classify(
    comptime N: usize,
    controls: Controls(bernstein.controlCount(N)),
    min_depth: f64,
) Facing {
    const K = comptime bernstein.controlCount(N);
    const corners = if (N == 6) 3 else 4;
    const points: [K]Vec3 = blk: {
        var values: [K]Vec3 = undefined;
        for (0..K) |ii| values[ii] = .{ controls.x[ii], controls.y[ii], controls.z[ii] };
        break :blk values;
    };
    var scale: Vec3 = @splat(0x1p-100);
    for (points) |point| {
        if (@reduce(.Or, @abs(point) > @as(Vec3, @splat(0x1p100))) or
            @reduce(.Or, point != point)) return .uncertain;
        scale = @max(scale, @abs(point));
    }

    // Nodal values are convex combinations of the exact controls. Each
    // conversion has at most eight rounded operations and an absolute
    // weight sum of at most nine. Absorb the conversion error using the
    // computed control scale, including the small difference from the
    // exact scale. Keep absolute floors for underflow.
    const control_error = scale * @as(Vec3, @splat(64 * eps));
    for (points) |point| {
        if (point[2] - min_depth <= control_error[2]) return .uncertain;
    }

    // Derivatives have magnitude <= 4*scale per axis. A normal component
    // is bounded by 32 times the product of its two axis scales, and a
    // triple product by 96 times all three. Bernstein product weights
    // sum to one for each coefficient. Allow for control error, the two
    // convolutions (at most 4 and 9 terms per coefficient), and the
    // rounded weights and arithmetic within each term.
    const margin = (65536 * eps) * scale[0] * scale[1] * scale[2];
    const sign = if (N == 4)
        classifyBilinear(&points, margin)
    else if (N == 6)
        classifyTriangle(&points, margin)
    else
        classifyBiquadratic(&points, margin);

    if (sign != .front) return sign;
    return if (isBoundarySeparated(N, corners, &points, control_error)) .front else .uncertain;
}

fn cross(a: Vec3, b: Vec3) Vec3 {
    const ayzx = @shuffle(f64, a, undefined, @Vector(3, i32){ 1, 2, 0 });
    const azxy = @shuffle(f64, a, undefined, @Vector(3, i32){ 2, 0, 1 });
    const byzx = @shuffle(f64, b, undefined, @Vector(3, i32){ 1, 2, 0 });
    const bzxy = @shuffle(f64, b, undefined, @Vector(3, i32){ 2, 0, 1 });
    return ayzx * bzxy - azxy * byzx;
}

fn dot(a: Vec3, b: Vec3) f64 {
    return @reduce(.Add, a * b);
}

fn classifyRange(lo: f64, hi: f64, margin: f64) Facing {
    // Clip-space y increases down the raster. Front faces have negative determinant.
    if (hi < -margin) return .front;
    if (lo > margin) return .back;
    return .uncertain;
}

fn classifyBilinear(p: *const [4]Vec3, margin: f64) Facing {
    // The perspective determinant numerator of a bilinear patch is bilinear.
    // Parameter directions at the corners differ by rotation, preserving sign.
    var lo = std.math.inf(f64);
    var hi = -lo;
    for (0..4) |ii| {
        const g = dot(p[ii], cross(p[(ii + 1) % 4] - p[ii], p[(ii + 3) % 4] - p[ii]));
        lo = @min(lo, g);
        hi = @max(hi, g);
    }
    return classifyRange(lo, hi, margin);
}

fn classifyTriangle(p: *const [6]Vec3, margin: f64) Facing {
    // Uniform positive factors (4 in the normal, then 3 in the cubic)
    // can be dropped. Keep the pair sums for the mixed normal coefficients.
    const a = [3]Vec3{ p[3] - p[0], p[1] - p[3], p[4] - p[5] };
    const b = [3]Vec3{ p[5] - p[0], p[4] - p[3], p[2] - p[5] };
    const h = [3]Vec3{ p[0], p[3], p[5] };
    const n = [3]Vec3{ cross(a[0], b[0]), cross(a[1], b[1]), cross(a[2], b[2]) };
    const corner = [3]f64{ dot(h[0], n[0]), dot(h[1], n[1]), dot(h[2], n[2]) };
    const sign = classifyRange(@reduce(.Min, @as(@Vector(3, f64), corner)), @reduce(.Max, @as(@Vector(3, f64), corner)), margin);
    if (sign == .uncertain) return sign;

    var lo = @reduce(.Min, @as(@Vector(3, f64), corner));
    var hi = @reduce(.Max, @as(@Vector(3, f64), corner));
    var centre: f64 = 0;
    for (0..3) |ii| {
        const jj = (ii + 1) % 3;
        const kk = (ii + 2) % 3;
        const mixed = cross(a[ii], b[jj]) + cross(a[jj], b[ii]);
        const left = (dot(h[jj], n[ii]) + dot(h[ii], mixed)) / 3;
        const right = (dot(h[ii], n[jj]) + dot(h[jj], mixed)) / 3;
        lo = @min(lo, left, right);
        hi = @max(hi, left, right);
        centre += dot(h[kk], mixed);
    }
    return classifyRange(@min(lo, centre / 6), @max(hi, centre / 6), margin);
}

fn productWeights(comptime M: usize, comptime L: usize) [M + 1][L + 1]f64 {
    const binom = .{
        .{1},               .{ 1, 1 },               .{ 1, 2, 1 }, .{ 1, 3, 3, 1 },
        .{ 1, 4, 6, 4, 1 }, .{ 1, 5, 10, 10, 5, 1 },
    };
    var weights: [M + 1][L + 1]f64 = undefined;
    for (0..M + 1) |ii| {
        for (0..L + 1) |jj| {
            weights[ii][jj] = @as(f64, binom[M][ii] * binom[L][jj]) / @as(f64, binom[M + L][ii + jj]);
        }
    }
    return weights;
}

fn classifyBiquadratic(p: *const [9]Vec3, margin: f64) Facing {
    var a: [2][3]Vec3 = undefined;
    var b: [3][2]Vec3 = undefined;
    for (0..3) |ii| {
        for (0..2) |jj| {
            // Omit the common positive factors of two in both tangents.
            a[jj][ii] = p[tensor_order[jj + 1][ii]] - p[tensor_order[jj][ii]];
            b[ii][jj] = p[tensor_order[ii][jj + 1]] - p[tensor_order[ii][jj]];
        }
    }
    const corners = [4]f64{
        dot(p[0], cross(a[0][0], b[0][0])),
        dot(p[1], cross(a[1][0], b[2][0])),
        dot(p[2], cross(a[1][2], b[2][1])),
        dot(p[3], cross(a[0][2], b[0][1])),
    };
    const sign = classifyRange(@reduce(.Min, @as(@Vector(4, f64), corners)), @reduce(.Max, @as(@Vector(4, f64), corners)), margin);
    if (sign == .uncertain) return sign;

    // The convex hull of each tangent net also gives component bounds.
    // Nearly affine patches often certify from these ranges directly.
    const a_bounds = componentBounds(6, a[0] ++ a[1]);
    const b_bounds = componentBounds(6, b[0] ++ b[1] ++ b[2]);
    const p_bounds = componentBounds(9, p.*);
    const box = determinantBounds(p_bounds, a_bounds, b_bounds);
    if (classifyRange(box.lo, box.hi, margin) == sign) return sign;

    const tangent_weights = comptime productWeights(1, 2);
    var normals: [4][4]Vec3 = @splat(@splat(@splat(0)));
    for (0..2) |ii| {
        for (0..3) |jj| {
            for (0..3) |kk| {
                for (0..2) |ll| {
                    const weight = tangent_weights[ii][kk] * tangent_weights[ll][jj];
                    normals[ii + kk][jj + ll] += @as(Vec3, @splat(weight)) * cross(a[ii][jj], b[kk][ll]);
                }
            }
        }
    }
    const normal_weights = comptime productWeights(2, 3);
    var coeffs: [6][6]f64 = @splat(@splat(0));
    for (0..3) |ii| {
        for (0..3) |jj| {
            for (0..4) |kk| {
                for (0..4) |ll| {
                    const weight = normal_weights[ii][kk] * normal_weights[jj][ll];
                    coeffs[ii + kk][jj + ll] += weight * dot(p[tensor_order[ii][jj]], normals[kk][ll]);
                }
            }
        }
    }
    for (coeffs) |row| {
        const values: @Vector(6, f64) = row;
        if (sign == .front and @reduce(.Max, values) >= -margin) return .uncertain;
        if (sign == .back and @reduce(.Min, values) <= margin) return .uncertain;
    }
    return sign;
}

const Bounds3 = struct {
    lo: Vec3,
    hi: Vec3,
};

fn componentBounds(comptime N: usize, points: [N]Vec3) Bounds3 {
    var lo = points[0];
    var hi = points[0];
    for (points[1..]) |point| {
        lo = @min(lo, point);
        hi = @max(hi, point);
    }
    return .{ .lo = lo, .hi = hi };
}

fn multiplyBounds(a: Bounds3, b: Bounds3) Bounds3 {
    const ll = a.lo * b.lo;
    const lh = a.lo * b.hi;
    const hl = a.hi * b.lo;
    const hh = a.hi * b.hi;
    return .{ .lo = @min(ll, lh, hl, hh), .hi = @max(ll, lh, hl, hh) };
}

fn determinantBounds(p: Bounds3, a: Bounds3, b: Bounds3) struct { lo: f64, hi: f64 } {
    const yzx: @Vector(3, i32) = .{ 1, 2, 0 };
    const zxy: @Vector(3, i32) = .{ 2, 0, 1 };
    const left = multiplyBounds(
        .{ .lo = @shuffle(f64, a.lo, undefined, yzx), .hi = @shuffle(f64, a.hi, undefined, yzx) },
        .{ .lo = @shuffle(f64, b.lo, undefined, zxy), .hi = @shuffle(f64, b.hi, undefined, zxy) },
    );
    const right = multiplyBounds(
        .{ .lo = @shuffle(f64, a.lo, undefined, zxy), .hi = @shuffle(f64, a.hi, undefined, zxy) },
        .{ .lo = @shuffle(f64, b.lo, undefined, yzx), .hi = @shuffle(f64, b.hi, undefined, yzx) },
    );
    const terms = multiplyBounds(p, .{ .lo = left.lo - right.hi, .hi = left.hi - right.lo });
    return .{ .lo = @reduce(.Add, terms.lo), .hi = @reduce(.Add, terms.hi) };
}

const Vec2 = @Vector(2, f64);

fn isBoundarySeparated(
    comptime N: usize,
    comptime corners: usize,
    points: *const [bernstein.controlCount(N)]Vec3,
    error_3d: Vec3,
) bool {
    // Only the boundary controls participate. A positive depth allows a
    // componentwise projection error bound using the smallest possible z.
    const boundary_count = if (N == 4) 4 else 2 * corners;
    var projected: [boundary_count]Vec2 = undefined;
    var error_2d: Vec2 = @splat(0);
    var scale: Vec2 = @splat(0x1p-100);
    const exy: Vec2 = .{ error_3d[0], error_3d[1] };
    for (points[0..boundary_count], 0..) |point, ii| {
        const z: Vec2 = @splat(point[2]);
        const xy: Vec2 = .{ point[0], point[1] };
        const q = xy / z;
        projected[ii] = q;
        scale = @max(scale, @abs(q));
        error_2d = @max(error_2d, (exy + @abs(q) * @as(Vec2, @splat(error_3d[2]))) /
            @as(Vec2, @splat(point[2] - error_3d[2])));
    }
    const point_error = @as(Vec2, @splat(2)) * error_2d + @as(Vec2, @splat(8 * eps)) * scale;

    // For straight Quad4 edges, strict facing already gives a nonzero
    // turn at every corner, so adjacent segments meet only at that corner.
    if (N != 4) {
        const sum_error = @as(Vec2, @splat(8)) * point_error;
        for (0..corners) |ii| {
            const prev = (ii + corners - 1) % corners;
            const next = (ii + 1) % corners;
            const origin = projected[ii];
            const a = projected[prev] - origin;
            const b = projected[corners + prev] - origin;
            const c = projected[next] - origin;
            const d = projected[corners + ii] - origin;
            const line = a + c;
            const side = crossSign(a, c, sum_error);
            if (side == 0 or crossSign(line, b, sum_error) != -side or
                crossSign(line, d, sum_error) != side) return false;
        }
    }

    if (corners == 4) {
        const gap = @as(Vec2, @splat(4)) * point_error;
        for (0..2) |ii| {
            const a = edgeBounds(N, &projected, ii);
            const b = edgeBounds(N, &projected, ii + 2);
            if (!@reduce(.Or, (b.lo - a.hi > gap) | (a.lo - b.hi > gap))) return false;
        }
    }
    return true;
}

fn crossSign(a: Vec2, b: Vec2, err: Vec2) i2 {
    const cross_2d = a[0] * b[1] - a[1] * b[0];
    const margin = (@abs(a[0]) + @abs(b[0]) + err[0]) * err[1] +
        (@abs(a[1]) + @abs(b[1]) + err[1]) * err[0];
    if (cross_2d > margin) return 1;
    if (cross_2d < -margin) return -1;
    return 0;
}

fn edgeBounds(comptime N: usize, projected: *const [if (N == 4) 4 else 8]Vec2, start: usize) struct { lo: Vec2, hi: Vec2 } {
    const end = (start + 1) % 4;
    var lo = @min(projected[start], projected[end]);
    var hi = @max(projected[start], projected[end]);
    if (N != 4) {
        lo = @min(lo, projected[start + 4]);
        hi = @max(hi, projected[start + 4]);
    }
    return .{ .lo = lo, .hi = hi };
}

test "strong perspective keeps an injective plane on the single-root path" {
    const gk = @import("geometrykernels.zig");
    inline for (.{ 4, 6, 8, 9 }) |N| {
        const nodes = comptime gk.parentNodeCoords(N);
        var x: [N]F = undefined;
        var y: [N]F = undefined;
        var z: [N]F = undefined;
        for (nodes, 0..) |uv, ii| {
            x[ii] = uv[0];
            y[ii] = -uv[1];
            // Interpolating the projected nodes as a polynomial flips
            // facing near the far end despite the injective homography.
            z[ii] = (if (N == 6) @as(F, 0.05) else 1.05) + uv[0];
        }
        try std.testing.expectEqual(Facing.front, classify(N, buildControls(N, x, y, z), 1e-12));
        for (&y) |*value| value.* = -value.*;
        try std.testing.expectEqual(Facing.back, classify(N, buildControls(N, x, y, z), 1e-12));
    }
}

test "Tri6 perspective fold and uncertified depth select the general path" {
    const nodes = comptime @import("geometrykernels.zig").parentNodeCoords(6);
    var x: [6]F = undefined;
    var y: [6]F = undefined;
    var z: [6]F = undefined;
    for (nodes, 0..) |uv, ii| {
        x[ii] = uv[0];
        y[ii] = uv[1] * (uv[1] - 0.5);
        z[ii] = 1 + uv[1];
    }
    try std.testing.expectEqual(Facing.uncertain, classify(6, buildControls(6, x, y, z), 1e-12));

    // All nodal depths are positive, but the first edge control is not.
    z[3] = 0.1;
    try std.testing.expectEqual(Facing.uncertain, classify(6, buildControls(6, x, y, z), 1e-12));
}

test "quad opposite boundary AABB overlap is inconclusive" {
    // A thin rectangle rotated 45 degrees. Its long edges are disjoint
    // but their projected AABBs overlap.
    const x = [4]F{ -3, 1, 3, -1 };
    const y = [4]F{ -1, 3, 1, -3 };
    const z: [4]F = @splat(1);
    try std.testing.expectEqual(Facing.uncertain, classify(4, buildControls(4, x, y, z), 1e-12));
}

test "biquadratic coefficients certify a sign when tangent bounds overlap zero" {
    const nodes = comptime @import("geometrykernels.zig").parentNodeCoords(9);
    var x: [9]F = undefined;
    var y: [9]F = undefined;
    const z: [9]F = @splat(1);
    for (nodes, 0..) |uv, ii| {
        x[ii] = uv[0];
        y[ii] = -uv[1] * (uv[0] * uv[0] + 0.5);
    }
    const controls = buildControls(9, x, y, z);
    // The middle column of the tangent net reverses sign although the
    // exact projected determinant is -(xi^2 + 0.5) everywhere.
    try std.testing.expect(controls.y[6] - controls.y[4] > 0);
    var points: [9]Vec3 = undefined;
    for (&points, 0..) |*point, ii| point.* = .{ controls.x[ii], controls.y[ii], controls.z[ii] };
    try std.testing.expectEqual(Facing.front, classifyBiquadratic(&points, 1e-12));
}

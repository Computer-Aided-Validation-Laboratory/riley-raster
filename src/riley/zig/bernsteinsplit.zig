// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------
const bernstein = @import("bernstein.zig");
const elemfacing = @import("elemfacing.zig");

const Point = @Vector(3, f64);
const tensor = [3][3]usize{ .{ 0, 4, 1 }, .{ 7, 8, 5 }, .{ 3, 6, 2 } };
const bilinear = [2][2]usize{ .{ 0, 1 }, .{ 3, 2 } };

fn midpoint(a: Point, b: Point) Point {
    return @as(Point, @splat(0.5)) * a + @as(Point, @splat(0.5)) * b;
}

fn splitCurve(comptime n: usize, points: [n]Point) [2][n]Point {
    const lo = midpoint(points[0], points[1]);
    if (n == 2) return .{ .{ points[0], lo }, .{ lo, points[1] } };
    const hi = midpoint(points[1], points[2]);
    const centre = midpoint(lo, hi);
    return .{ .{ points[0], lo, centre }, .{ centre, hi, points[2] } };
}

fn splitTriangle(p: [6]Point) [4][6]Point {
    const a01 = midpoint(p[0], p[3]);
    const b01 = midpoint(p[3], p[1]);
    const a12 = midpoint(p[1], p[4]);
    const b12 = midpoint(p[4], p[2]);
    const a02 = midpoint(p[0], p[5]);
    const b02 = midpoint(p[5], p[2]);
    const m01 = midpoint(a01, b01);
    const m12 = midpoint(a12, b12);
    const m02 = midpoint(a02, b02);
    const e0 = midpoint(a01, midpoint(p[5], p[4]));
    const e1 = midpoint(b01, midpoint(p[5], p[4]));
    const e2 = midpoint(midpoint(p[3], p[4]), b02);
    return .{
        .{ p[0], m01, m02, a01, e0, a02 },
        .{ m01, p[1], m12, b01, a12, e1 },
        .{ m02, m12, p[2], e2, b12, b02 },
        .{ m01, m12, m02, e1, e2, e0 },
    };
}

fn splitQuad(comptime n: usize, p: [n * n]Point) [4][n * n]Point {
    const order = comptime if (n == 2) bilinear else tensor;
    var horizontal: [2][n][n]Point = undefined;
    for (order, 0..) |row, yy| {
        var line: [n]Point = undefined;
        for (row, &line) |idx, *point| point.* = p[idx];
        const halves = splitCurve(n, line);
        horizontal[0][yy] = halves[0];
        horizontal[1][yy] = halves[1];
    }
    var result: [4][n * n]Point = undefined;
    for (horizontal, 0..) |grid, side| {
        for (0..n) |xx| {
            var column: [n]Point = undefined;
            for (&column, 0..) |*point, yy| point.* = grid[yy][xx];
            const halves = splitCurve(n, column);
            for (0..n) |yy| {
                const idx = order[yy][xx];
                result[side][idx] = halves[0][yy];
                result[side + 2][idx] = halves[1][yy];
            }
        }
    }
    return result;
}

pub fn split(comptime N: usize, controls: elemfacing.Controls(bernstein.controlCount(N))) [4]elemfacing.Controls(bernstein.controlCount(N)) {
    @setFloatMode(.strict);
    const K = comptime bernstein.controlCount(N);
    var points: [K]Point = undefined;
    for (&points, 0..) |*point, ii| point.* = .{ controls.x[ii], controls.y[ii], controls.z[ii] };
    const children = if (N == 6) splitTriangle(points) else splitQuad(if (N == 4) 2 else 3, points);
    var result: [4]elemfacing.Controls(K) = undefined;
    for (&result, children) |*child, nodes| {
        for (nodes, 0..) |point, ii| {
            child.x[ii] = point[0];
            child.y[ii] = point[1];
            child.z[ii] = point[2];
        }
    }
    return result;
}

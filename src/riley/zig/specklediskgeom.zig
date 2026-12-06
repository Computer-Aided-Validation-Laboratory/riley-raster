// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
// --------------------------------------------------------------------------------------
const std = @import("std");
const geometrykernels = @import("geometrykernels.zig");
const specklegeom = @import("specklegeom.zig");

/// One reference FE surface, using Riley local node order. Unused node slots are ignored.
/// The world-space `lo`/`hi` box encloses the surface, not just its interpolation nodes.
pub const Patch = struct {
    lo: [3]f64,
    hi: [3]f64,
    origin: Point,
    span: f64,
    roundoff: f64,
    surface: union(enum) {
        triangle: [3]Point,
        curved: Controls,
    },

    pub fn init(mesh_type: geometrykernels.MeshType, nodes: [9][3]f64) Patch {
        const origin: Point = nodes[0];
        var local: [9]Point = undefined;
        for (0..mesh_type.getNodesNum()) |nn| {
            const node: Point = nodes[nn];
            local[nn] = node - origin;
        }
        var patch: Patch = .{
            .lo = undefined,
            .hi = undefined,
            .origin = origin,
            .span = undefined,
            .roundoff = undefined,
            .surface = switch (mesh_type) {
                .tri3, .tri3opt => .{ .triangle = local[0..3].* },
                .tri6 => .{ .curved = specklegeom.quadraticControls(Point, local[0..6].*) },
                .quad4 => .{ .curved = bilinearControls(local[0..4].*) },
                .quad8 => .{ .curved = specklegeom.quadraticControls(Point, local[0..8].*) },
                .quad9 => .{ .curved = specklegeom.quadraticControls(Point, local) },
            },
        };
        const box = switch (patch.surface) {
            .triangle => |tri| Box.fromPoints(&tri),
            .curved => |*controls| Box.fromControls(controls),
        };
        patch.span = @reduce(.Max, box.hi - box.lo);
        patch.roundoff = 64 * std.math.floatEps(f64) *
            @max(@reduce(.Max, @abs(origin)), patch.span);
        const pad = splat(patch.roundoff);
        patch.lo = (origin + box.lo) - pad;
        patch.hi = (origin + box.hi) + pad;
        return patch;
    }

    /// Return a point on the FE surface within the supplied Euclidean radius (squared),
    /// or null. Assumes validated finite engineering-scale geometry and radius >= 0.
    /// TRI3 is analytic up to roundoff. For other elements, Bernstein subdivision seeks
    /// the global minimum distance to within 1e-10 of the control-box span plus f64
    /// roundoff, not a position guarantee (e.g. for nonunique minima). Membership is
    /// strict: the returned point's computed world-space distance squared must be <=
    /// `radius_sq`. Roundoff in the evaluated point can therefore miss exact tangency.
    /// Work is capped at 40 binary levels and 4096 visited boxes: if unresolved there,
    /// return the best in-radius point found, or null if none was found.
    pub fn closest(self: *const Patch, center: [3]f64, radius_sq: f64) ?[3]f64 {
        std.debug.assert(radius_sq >= 0);
        const world_center: Point = center;
        const world_box: Box = .{ .lo = self.lo, .hi = self.hi };
        if (world_box.distanceSq(world_center) > radius_sq) return null;

        const rel_center = world_center - self.origin;
        switch (self.surface) {
            .triangle => |tri| {
                const hit = closestTriangle(rel_center, tri[0], tri[1], tri[2]);
                const point = self.origin + hit.point;
                const delta = point - world_center;
                if (dot(delta, delta) > radius_sq) return null;
                return point;
            },
            .curved => |*controls| {
                const roundoff = self.roundoff +
                    64 * std.math.floatEps(f64) * @reduce(.Max, @abs(rel_center));
                var search: Search = .{
                    .center = rel_center,
                    .world_center = world_center,
                    .origin = self.origin,
                    .radius_sq = radius_sq,
                    .tol = roundoff + 1e-10 * self.span,
                    .roundoff = roundoff,
                    .cutoff = @sqrt(radius_sq) + roundoff,
                };
                search.visit(controls, Box.fromControls(controls).distanceSq(rel_center), 0);
                return if (search.best_point) |point| @as([3]f64, point) else null;
            },
        }
    }
};

const Point = @Vector(3, f64);
const Controls = [3][3]Point;

const Box = struct {
    lo: Point,
    hi: Point,

    fn fromPoints(points: []const Point) Box {
        var box: Box = .{ .lo = points[0], .hi = points[0] };
        for (points[1..]) |point| {
            box.lo = @min(box.lo, point);
            box.hi = @max(box.hi, point);
        }
        return box;
    }

    fn fromControls(controls: *const Controls) Box {
        var box = fromPoints(&controls[0]);
        for (controls[1..]) |row| {
            const other = fromPoints(&row);
            box.lo = @min(box.lo, other.lo);
            box.hi = @max(box.hi, other.hi);
        }
        return box;
    }

    fn distanceSq(self: Box, point: Point) f64 {
        const gap = @max(splat(0), @max(self.lo - point, point - self.hi));
        return dot(gap, gap);
    }
};

const Search = struct {
    center: Point,
    world_center: Point,
    origin: Point,
    radius_sq: f64,
    tol: f64,
    roundoff: f64,
    cutoff: f64,
    best_dist_sq: f64 = std.math.inf(f64),
    best_point: ?Point = null,
    remaining: usize = 4096,

    fn visit(self: *Search, controls: *const Controls, box_dist_sq: f64, depth: u8) void {
        if (self.remaining == 0 or box_dist_sq > self.cutoff * self.cutoff) return;
        self.remaining -= 1;

        // A closest point on the corner triangles gives both a feasible parameter
        // seed and a useful separating direction. The triangles themselves are NOT
        // a bound on the curved surface; the support of the controls is.
        const aa = controls[0][0];
        const bb = controls[2][0];
        const cc = controls[2][2];
        const dd = controls[0][2];
        const abc = closestTriangle(self.center, aa, bb, cc);
        const acd = closestTriangle(self.center, aa, cc, dd);
        const use_abc = abc.dist_sq <= acd.dist_sq;
        const hit = if (use_abc) abc else acd;
        var support: f64 = 0;
        if (hit.dist_sq > 0) {
            const axis = (hit.point - self.center) / splat(@sqrt(hit.dist_sq));
            support = std.math.inf(f64);
            for (controls) |row| {
                for (row) |point| support = @min(support, dot(point - self.center, axis));
            }
            if (support > self.cutoff) return;
        }

        const uv: [2]f64 = if (use_abc) .{ hit.u + hit.v, hit.v } else .{ hit.u, hit.u + hit.v };
        const sample = evaluate(controls, uv);
        const delta = sample.point - self.center;
        const dist_sq = dot(delta, delta);
        if (dist_sq < self.best_dist_sq) {
            self.consider(sample.point);
            const candidate = refine(controls, self.center, uv, sample, dist_sq);
            self.consider(candidate);
        }
        if (depth == 40 or self.best_dist_sq <= self.tol * self.tol or support > self.cutoff or
            box_dist_sq > self.cutoff * self.cutoff) return;

        var left: Controls = undefined;
        var right: Controls = undefined;
        split(controls, &left, &right);
        const left_dist_sq = Box.fromControls(&left).distanceSq(self.center);
        const right_dist_sq = Box.fromControls(&right).distanceSq(self.center);
        if (left_dist_sq <= right_dist_sq) {
            self.visit(&left, left_dist_sq, depth + 1);
            self.visit(&right, right_dist_sq, depth + 1);
        } else {
            self.visit(&right, right_dist_sq, depth + 1);
            self.visit(&left, left_dist_sq, depth + 1);
        }
    }

    fn consider(self: *Search, local_point: Point) void {
        // Translate before testing so membership applies to the point the caller receives.
        // An out-of-radius sample must never tighten the search tolerance cutoff.
        const point = self.origin + local_point;
        const delta = point - self.world_center;
        const dist_sq = dot(delta, delta);
        if (dist_sq > self.radius_sq or dist_sq >= self.best_dist_sq) return;
        self.best_point = point;
        self.best_dist_sq = dist_sq;
        self.cutoff = @min(self.cutoff, @max(0, @sqrt(dist_sq) - self.tol) + self.roundoff);
    }
};

fn bilinearControls(corners: [4]Point) Controls {
    const aa, const bb, const cc, const dd = corners;
    const half = splat(0.5);
    const left = half * (aa + dd);
    const right = half * (bb + cc);
    return .{
        .{ aa, left, dd },
        .{ half * (aa + bb), half * (left + right), half * (dd + cc) },
        .{ bb, right, cc },
    };
}

fn split(controls: *const Controls, left: *Controls, right: *Controls) void {
    const half = splat(0.5);
    // De Casteljau bisection with transpose so consecutive levels alternate axes.
    for (controls, 0..) |row, ii| {
        const aa = half * (row[0] + row[1]);
        const bb = half * (row[1] + row[2]);
        const mid = half * (aa + bb);
        left[0][ii] = row[0];
        left[1][ii] = aa;
        left[2][ii] = mid;
        right[0][ii] = mid;
        right[1][ii] = bb;
        right[2][ii] = row[2];
    }
}

const Sample = struct { point: Point, du: Point, dv: Point };

fn evaluate(controls: *const Controls, uv: [2]f64) Sample {
    const v = splat(uv[1]);
    const one_v = splat(1 - uv[1]);
    var values: [3]Point = undefined;
    var derivs: [3]Point = undefined;
    for (controls, 0..) |row, ii| {
        const aa = one_v * row[0] + v * row[1];
        const bb = one_v * row[1] + v * row[2];
        values[ii] = one_v * aa + v * bb;
        derivs[ii] = splat(2) * (bb - aa);
    }
    const u = splat(uv[0]);
    const one_u = splat(1 - uv[0]);
    const aa = one_u * values[0] + u * values[1];
    const bb = one_u * values[1] + u * values[2];
    return .{
        .point = one_u * aa + u * bb,
        .du = splat(2) * (bb - aa),
        .dv = one_u * one_u * derivs[0] + splat(2) * one_u * u * derivs[1] + u * u * derivs[2],
    };
}

fn refine(
    controls: *const Controls,
    center: Point,
    uv_init: [2]f64,
    sample_init: Sample,
    dist_sq_init: f64,
) Point {
    var uv = uv_init;
    var sample = sample_init;
    var dist_sq = dist_sq_init;
    // Box-constrained Gauss-Newton only improves the upper bound. The global
    // search does not assume this converges or that the closest point is interior.
    for (0..6) |_| {
        const delta = center - sample.point;
        const uu = dot(sample.du, sample.du);
        const vv = dot(sample.dv, sample.dv);
        const uv_cross = dot(sample.du, sample.dv);
        const rhs_u = dot(delta, sample.du);
        const rhs_v = dot(delta, sample.dv);
        const det = uu * vv - uv_cross * uv_cross;
        var step: [2]f64 = .{ 0, 0 };
        if (det > std.math.floatEps(f64) * uu * vv) {
            step = .{
                (vv * rhs_u - uv_cross * rhs_v) / det,
                (uu * rhs_v - uv_cross * rhs_u) / det,
            };
        }
        if (det <= std.math.floatEps(f64) * uu * vv or
            uv[0] + step[0] < 0 or uv[0] + step[0] > 1 or
            uv[1] + step[1] < 0 or uv[1] + step[1] > 1)
        {
            var best_linear = dist_sq;
            step = .{ 0, 0 };
            for ([_]f64{ 0, 1 }) |side| {
                const du = side - uv[0];
                const dv = side - uv[1];
                const edge_steps = [_][2]f64{
                    .{ du, if (vv > 0) std.math.clamp((rhs_v - uv_cross * du) / vv, -uv[1], 1 - uv[1]) else 0 },
                    .{ if (uu > 0) std.math.clamp((rhs_u - uv_cross * dv) / uu, -uv[0], 1 - uv[0]) else 0, dv },
                };
                for (edge_steps) |edge_step| {
                    const residual = delta - splat(edge_step[0]) * sample.du -
                        splat(edge_step[1]) * sample.dv;
                    const linear_sq = dot(residual, residual);
                    if (linear_sq < best_linear) {
                        best_linear = linear_sq;
                        step = edge_step;
                    }
                }
            }
        }
        if (@max(@abs(step[0]), @abs(step[1])) <= 1e-13) break;
        const next_uv = [2]f64{
            std.math.clamp(uv[0] + step[0], 0, 1),
            std.math.clamp(uv[1] + step[1], 0, 1),
        };
        const next = evaluate(controls, next_uv);
        const residual = center - next.point;
        const next_dist_sq = dot(residual, residual);
        if (next_dist_sq >= dist_sq) break;
        uv = next_uv;
        sample = next;
        dist_sq = next_dist_sq;
    }
    return sample.point;
}

const TriangleHit = struct { point: Point, dist_sq: f64, u: f64, v: f64 };

fn closestTriangle(center: Point, aa: Point, bb: Point, cc: Point) TriangleHit {
    const ab = bb - aa;
    const ac = cc - aa;
    const normal = cross(ab, ac);
    const area_sq = dot(normal, normal);
    if (area_sq > 0) {
        const rel = center - aa;
        const u = dot(cross(rel, ac), normal) / area_sq;
        const v = dot(cross(ab, rel), normal) / area_sq;
        if (u >= 0 and v >= 0 and u + v <= 1) {
            const point = aa + splat(u) * ab + splat(v) * ac;
            const gap = point - center;
            return .{ .point = point, .dist_sq = dot(gap, gap), .u = u, .v = v };
        }
    }

    // An exterior projection (or a collapsed triangle) minimises on an edge.
    const starts = [3]Point{ aa, bb, aa };
    const edges = [3]Point{ ab, cc - bb, ac };
    var hit: TriangleHit = .{ .point = aa, .dist_sq = std.math.inf(f64), .u = 0, .v = 0 };
    for (starts, edges, 0..) |start, edge, ii| {
        const len_sq = dot(edge, edge);
        const t = if (len_sq > 0) std.math.clamp(dot(center - start, edge) / len_sq, 0, 1) else 0;
        const point = start + splat(t) * edge;
        const gap = point - center;
        const dist_sq = dot(gap, gap);
        if (dist_sq < hit.dist_sq) hit = .{
            .point = point,
            .dist_sq = dist_sq,
            .u = if (ii == 0) t else if (ii == 1) 1 - t else 0,
            .v = if (ii == 0) 0 else t,
        };
    }
    return hit;
}

fn splat(value: f64) Point {
    return @splat(value);
}

fn dot(aa: Point, bb: Point) f64 {
    return @reduce(.Add, aa * bb);
}

fn cross(aa: Point, bb: Point) Point {
    return .{
        aa[1] * bb[2] - aa[2] * bb[1],
        aa[2] * bb[0] - aa[0] * bb[2],
        aa[0] * bb[1] - aa[1] * bb[0],
    };
}

fn expectPoint(expected: [3]f64, actual: ?[3]f64, tol: f64) !void {
    try std.testing.expect(actual != null);
    for (expected, actual.?) |want, got| try std.testing.expectApproxEqAbs(want, got, tol);
}

test "linear triangle includes interior, edge, vertex, tangent and collapsed projections" {
    var nodes: [9][3]f64 = undefined;
    nodes[0..3].* = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const patch = Patch.init(.tri3, nodes);
    try expectPoint(.{ 0.25, 0.25, 0 }, patch.closest(.{ 0.25, 0.25, 0.5 }, 0.25), 1e-14);
    try std.testing.expect(patch.closest(.{ 0.25, 0.25, 0.5 }, 0.249) == null);
    try expectPoint(.{ 0.5, 0.5, 0 }, patch.closest(.{ 0.75, 0.75, 0 }, 0.125), 1e-14);
    try std.testing.expect(patch.closest(.{ 0.75, 0.75, 0 }, 0.124) == null);
    try expectPoint(.{ 0, 0, 0 }, patch.closest(.{ -0.25, -0.25, 0 }, 0.125), 1e-14);

    nodes[2] = .{ 0.5, 0, 0 };
    const collapsed = Patch.init(.tri3opt, nodes);
    try expectPoint(.{ 0.75, 0, 0 }, collapsed.closest(.{ 0.75, 0.125, 0 }, 0.02), 1e-14);
}

test "tri6 and quad8 enclose an edge bulge beyond all geometry nodes" {
    const quad_xy = [_][2]f64{
        .{ 0, 0 },   .{ 1, 0 },   .{ 1, 1 },   .{ 0, 1 },
        .{ 0.5, 0 }, .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 0.5 },
    };
    const tri_xy = [_][2]f64{
        .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 0.5, 0 }, .{ 0.5, 0.5 }, .{ 0, 0.5 },
    };
    for ([_]geometrykernels.MeshType{ .tri6, .quad8 }) |mesh_type| {
        const coords: []const [2]f64 = if (mesh_type == .tri6) &tri_xy else &quad_xy;
        var nodes: [9][3]f64 = undefined;
        for (coords, 0..) |xy, nn| {
            const dx = xy[0] - 0.3125;
            nodes[nn] = .{ xy[0], xy[1], -dx * dx };
        }
        const patch = Patch.init(mesh_type, nodes);
        try std.testing.expect(patch.hi[2] >= 0);
        const expected = [3]f64{ 0.3125, 0, 0 };
        const center = [3]f64{ 0.3125, -0.0125, 0 };
        const radius = 0.0125 + 1e-12;
        try expectPoint(expected, patch.closest(center, radius * radius), 1e-8);
        try std.testing.expect(patch.closest(center, 0.0124 * 0.0124) == null);
        try expectPoint(expected, patch.closest(expected, 1e-18), 1e-9);
    }
}

test "warped quad4 and quad9 return off-node analytic normal feet" {
    const coords = [_][2]f64{
        .{ 0, 0 },   .{ 1, 0 },   .{ 1, 1 },   .{ 0, 1 },     .{ 0.5, 0 },
        .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 0.5 }, .{ 0.5, 0.5 },
    };
    const x = 0.3125;
    const y = 0.625;
    const normal_offset = 0.02;
    for ([_]geometrykernels.MeshType{ .quad4, .quad9 }) |mesh_type| {
        const bump: f64 = if (mesh_type == .quad9) 1 else 0;
        var nodes: [9][3]f64 = undefined;
        for (coords[0..mesh_type.getNodesNum()], 0..) |xy, nn| {
            const u, const v = xy;
            nodes[nn] = .{ u, v, u * v + bump * u * (1 - u) * v * (1 - v) };
        }
        const expected: Point = .{ x, y, x * y + bump * x * (1 - x) * y * (1 - y) };
        const normal: Point = .{
            -y - bump * (1 - 2 * x) * y * (1 - y),
            -x - bump * x * (1 - x) * (1 - 2 * y),
            1,
        };
        const center = expected + splat(normal_offset / @sqrt(dot(normal, normal))) * normal;
        const patch = Patch.init(mesh_type, nodes);
        const radius = normal_offset + 1e-12;
        const hit = patch.closest(center, radius * radius);
        try expectPoint(expected, hit, 1e-8);
        try std.testing.expectEqual(hit, patch.closest(center, radius * radius));
        try std.testing.expect(patch.closest(center, 0.0199 * 0.0199) == null);
    }
}

test "flat and curved patches use a strict sphere boundary near tangency" {
    var nodes: [9][3]f64 = undefined;
    nodes[0..3].* = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const flat = Patch.init(.tri3, nodes);

    const coords = [_][2]f64{
        .{ 0, 0 },   .{ 1, 0 },   .{ 1, 1 },   .{ 0, 1 },
        .{ 0.5, 0 }, .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 0.5 },
    };
    for (coords, 0..) |xy, nn| {
        const dx = xy[0] - 0.5;
        nodes[nn] = .{ xy[0], xy[1], -dx * dx };
    }
    const curved = Patch.init(.quad8, nodes);
    // The true maximum is zero but the unsplit control box extends above it.
    try std.testing.expect(curved.hi[2] > 0.125);
    const expected = [3]f64{ 0.5, 0.25, 0 };
    const radius = 0.125;
    const step = 0x1p-38;
    for ([_]*const Patch{ &flat, &curved }) |patch| {
        try std.testing.expect(patch.closest(.{ 0.5, 0.25, radius + step }, radius * radius) == null);
        try expectPoint(expected, patch.closest(.{ 0.5, 0.25, radius - step }, radius * radius), 1e-12);
        try expectPoint(expected, patch.closest(.{ 0.5, 0.25, radius }, radius * radius), 0);
    }
}

test "subdivision escapes the stationary midpoint of a curved patch" {
    const coords = [_][2]f64{
        .{ 0, 0 },   .{ 1, 0 },   .{ 1, 1 },   .{ 0, 1 },
        .{ 0.5, 0 }, .{ 1, 0.5 }, .{ 0.5, 1 }, .{ 0, 0.5 },
    };
    var nodes: [9][3]f64 = undefined;
    for (coords, 0..) |xy, nn| {
        const dx = xy[0] - 0.5;
        nodes[nn] = .{ xy[0], xy[1], dx * dx };
    }
    const patch = Patch.init(.quad8, nodes);
    // With dx = x-0.5 and y=0.3, minimise dx^2 + (dx^2 - 0.68)^2.
    // The corner projection starts at the stationary local maximum dx = 0.
    const center = [3]f64{ 0.5, 0.3, 0.68 };
    const hit = patch.closest(center, 0.430000001);
    try std.testing.expect(hit != null);
    try std.testing.expectApproxEqAbs(@sqrt(@as(f64, 0.18)), @abs(hit.?[0] - 0.5), 2e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), hit.?[1], 2e-5);
    try std.testing.expect(patch.closest(center, 0.4299) == null);
}

test "control support terminates quickly for a nearly planar tilted skew quad" {
    var nodes: [9][3]f64 = undefined;
    nodes[0..4].* = .{ .{ 0, 0, 0 }, .{ 2, 0, 2 }, .{ 1, 1, 1 + 1e-12 }, .{ 0, 1, 0 } };
    const patch = Patch.init(.quad4, nodes);
    const center: Point = .{ 0.25, 0.25, 0.75 };
    const expected: [3]f64 = .{ 0.5, 0.25, 0.5 };
    try expectPoint(expected, patch.closest(center, 0.125), 1e-9);
    var search: Search = .{
        .center = center,
        .world_center = center,
        .origin = patch.origin,
        .radius_sq = 0.16,
        .tol = 2e-10,
        .roundoff = 1e-14,
        .cutoff = 0.4,
    };
    search.visit(&patch.surface.curved, 0, 0);
    try std.testing.expect(search.remaining >= 4096 - 2);
}

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const cameratypes = @import("../riley/zig/cameratypes.zig");
const cameramodels = @import("../riley/zig/cameramodels.zig");
const cameraprojops = @import("../riley/zig/cameraprojops.zig");
const geometrykernels = @import("../riley/zig/geometrykernels.zig");
const ndarray = @import("../riley/zig/ndarray.zig");
const meshtypes = @import("../riley/zig/meshtypes.zig");
const shaderops = @import("../riley/zig/shaderops.zig");
const shadertypes = @import("../riley/zig/shadertypes.zig");
const verif = @import("../dev_support/verif.zig");
const fixture = @import("test_verif_render.zig");

const Point = @Vector(2, f64);
const focal_px: f64 = 0.05 / 5.3e-6;
const size = [2]u32{ 144, 120 };
const center: Point = .{ 72, 60 };
const probe_size = [2]u32{ 32, 32 };
const probe_pixel = 16;
const probe_center: Point = @splat(@as(f64, probe_pixel) + 0.5);

const View = struct {
    level: f64 = 0.25,
    span_px: f64,
    angle: f64 = 0,
    aspect: f64 = 1,
    offset: Point = .{ 0.049, -0.046 },

    fn rotate(self: View, xy: Point) Point {
        const c = @cos(self.angle);
        const s = @sin(self.angle);
        return .{ c * xy[0] - s * xy[1], s * xy[0] + c * xy[1] };
    }

    fn unproject(self: View, pixel: Point) Point {
        const xy = (View{ .span_px = self.span_px, .angle = -self.angle }).rotate(
            (pixel - center) * Point{ 1, -1 } / @as(Point, @splat(self.span_px)),
        );
        return xy / Point{ self.aspect, 1 };
    }
};

// Pixels per reference parent unit, so quadrilateral spans are twice these
// values before rotation, aspect scaling, deformation and lens projection.
const views = [_]View{
    .{ .span_px = 12.26415 },
    .{ .span_px = 6, .angle = 0.02, .offset = .{ 0, 0 } },
    .{ .span_px = 20, .level = -0.18, .angle = 0.27, .offset = .{ -0.048, 0.047 } },
    .{ .span_px = 24, .level = 0.36, .angle = 0.72, .aspect = 1.45 },
    .{ .span_px = 32, .level = -0.28, .angle = 1.43, .offset = .{ 0.048, 0 } },
    .{ .span_px = 33, .level = 0.30, .angle = 2.10, .offset = .{ -0.040, -0.047 } },
    .{ .span_px = 45, .level = 0.10, .angle = 0.34, .aspect = 0.50 },
    .{ .span_px = 52, .level = -0.19, .angle = 0.13, .offset = .{ 0, 0 } },
    .{ .span_px = 54, .level = 0.34, .angle = 1.51, .aspect = 0.76, .offset = .{ 0.041, 0.045 } },
    .{ .span_px = 63, .level = 0.18, .angle = 0.46, .aspect = 0.83, .offset = .{ 0, -0.050 } },
};

const Lens = enum { none, mild_barrel, pincushion, barrel, hook, mixed, extended, poly, combined, extended_combined };
const render_lenses = [_]Lens{ .barrel, .mixed, .extended, .poly, .combined, .extended_combined };
const poly_coeffs = [_]f64{ 0, 0, 0, 0, 0, 0, 0.42, 0.08, -0.20, 0.26, 0.12, -0.36 };

const Family = enum {
    t3_a,
    t3_b,
    q4_a,
    q4_b,
    t6_a,
    t6_b,
    t6_c,
    q8_a,
    q8_b,
    q8_c,
    q9_a,
    q9_b,
    q9_c,

    fn element(comptime self: Family) geometrykernels.MeshType {
        return switch (self) {
            .t3_a, .t3_b => .tri3,
            .q4_a, .q4_b => .quad4,
            .t6_a, .t6_b, .t6_c => .tri6,
            .q8_a, .q8_b, .q8_c => .quad8,
            .q9_a, .q9_b, .q9_c => .quad9,
        };
    }
};

fn brown(lens: Lens) cameramodels.BrownConParams {
    return switch (lens) {
        .mild_barrel => .{ .k1 = -0.75 },
        .pincushion => .{ .k1 = 0.75 },
        .barrel, .combined => .{ .k1 = -10 },
        .hook => .{ .k1 = -5, .k2 = -100, .k3 = -30000 },
        .mixed, .extended, .extended_combined => .{ .k1 = -10, .k2 = 80, .p1 = 0.003, .p2 = -0.004 },
        .none, .poly => .{},
    };
}

fn lensInput(lens: Lens) !cameramodels.DistortParams {
    return switch (lens) {
        .none => .none,
        .mild_barrel, .pincushion, .barrel, .hook, .mixed => .{ .brown_con = brown(lens) },
        .poly => .{ .poly = try cameramodels.PolyMap.init(2, .displacement, &poly_coeffs) },
        .combined => .{ .brown_con_poly = .{
            .brown_con = brown(lens),
            .poly = try cameramodels.PolyMap.init(2, .displacement, &poly_coeffs),
        } },
        .extended, .extended_combined => extended: {
            const base = brown(lens);
            const model: cameramodels.BrownConExtParams = .{
                .k1 = base.k1,
                .k2 = base.k2,
                .p1 = base.p1,
                .p2 = base.p2,
                .k4 = 0.35,
                .s1 = 0.02,
                .s3 = -0.015,
            };
            if (lens == .extended) break :extended .{ .brown_con_ext = model };
            break :extended .{ .brown_con_ext_poly = .{
                .brown_con_ext = model,
                .poly = try cameramodels.PolyMap.init(2, .displacement, &poly_coeffs),
            } };
        },
    };
}

fn distort(lens: Lens, q: Point) Point {
    const x = q[0];
    const y = q[1];
    const r = x * x + y * y;
    const b = brown(lens);
    const extended = lens == .extended or lens == .extended_combined;
    const radial = (1 + r * (b.k1 + r * (b.k2 + r * b.k3))) /
        (if (extended) 1 + 0.35 * r else 1);
    const u = x * radial + 2 * b.p1 * x * y + b.p2 * (r + 2 * x * x) + if (extended) 0.02 * r else 0;
    const v = y * radial + b.p1 * (r + 2 * y * y) + 2 * b.p2 * x * y - if (extended) 0.015 * r else 0;
    return switch (lens) {
        .poly, .combined, .extended_combined => .{
            u + 0.42 * u * u - 0.20 * u * v + 0.12 * v * v,
            v + 0.08 * u * u + 0.26 * u * v - 0.36 * v * v,
        },
        else => .{ u, v },
    };
}

// The symmetric part of the independent sampled Jacobian must be strictly
// positive over an expanded sensor box, including the displaced crops.
fn qualifyLens(lens: Lens) !void {
    const h = 1e-6;
    for (0..25) |i| {
        for (0..25) |j| {
            const q: Point = .{ 0.006 * @as(f64, @floatFromInt(i)) - 0.072, 0.006 * @as(f64, @floatFromInt(j)) - 0.072 };
            const dx = (distort(lens, q + Point{ h, 0 }) - distort(lens, q - Point{ h, 0 })) / @as(Point, @splat(2 * h));
            const dy = (distort(lens, q + Point{ 0, h }) - distort(lens, q - Point{ 0, h })) / @as(Point, @splat(2 * h));
            const offdiag = 0.5 * (dy[0] + dx[1]);
            try std.testing.expect(@min(dx[0], dy[1]) - @abs(offdiag) > 0.5);
        }
    }
}

pub fn runLens(allocator: std.mem.Allocator, _: std.Io) !void {
    for (std.enums.values(Lens)) |lens| {
        errdefer std.debug.print("A2 lens {s}\n", .{@tagName(lens)});
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        try qualifyLens(lens);
        var camera = fixture.camera(.{ 1024, 1024 }, focal_px, .{ 512, 512 });
        camera.distort = try lensInput(lens);
        const prepared = try cameraprojops.CameraPrepared.init(arena.allocator(), camera);
        for ([_]Point{ .{ 0, 0 }, .{ 0.053, 0 }, .{ 0.053, 0.053 }, .{ -0.052, 0.051 }, .{ 0.032, -0.047 } }) |point| {
            const expected = @as(Point, @splat(512)) + @as(Point, @splat(focal_px)) * point;
            const observed = @as(Point, @splat(512)) + @as(Point, @splat(focal_px)) * distort(lens, point);
            const actual = try verif.observedToIdealRaster(&prepared, observed);
            try std.testing.expectApproxEqAbs(expected[0], actual[0], 1e-5);
            try std.testing.expectApproxEqAbs(expected[1], actual[1], 1e-5);
        }
        if (lens == .poly or lens == .combined or lens == .extended_combined) {
            const corner: Point = .{ 0.053, 0.053 };
            const base: Lens = switch (lens) {
                .combined => .barrel,
                .extended_combined => .extended,
                else => .none,
            };
            const displacement = distort(lens, corner) - distort(base, corner);
            try std.testing.expect(@reduce(.Max, @abs(displacement)) * focal_px > 4);
        }
    }
}

fn surface(family: Family, p: Point, d: f64) [3]f64 {
    const u = p[0];
    const v = p[1];
    const uu = u * u;
    const vv = v * v;
    return switch (family) {
        .t3_a => .{ (1 + d / 2) * u + d * v / 2, v, 1 },
        .t3_b => .{ u, v, 1 + d * u / 2 + d * v / 4 },
        .q4_a => .{ u, v * (1 + d * u / 2), 1 },
        .q4_b => .{ u, v, 1 + d * u * v / 4 },
        .t6_a => .{ u + d * uu / 2, v, 1 },
        .t6_b => .{ u + d * u * (1 - u - v), v, 1 },
        .t6_c => .{ u, v, 1 + d * uu },
        .q8_a => .{ u, v * (1 + d * uu / 4), 1 },
        .q8_b => .{ u + d / 6 * (1 - uu) * (1 + v / 2), v, 1 },
        .q8_c => .{ u, v * (1 + d * uu / 4), 1 + d * uu / 8 },
        .q9_a => .{ u, v + d * uu * vv / 4, 1 },
        .q9_b => .{ u + d * (1 - uu) * (1 - vv) / 4, v, 1 },
        .q9_c => .{ u, v + d * uu * vv / 4, 1 + d * uu / 4 },
    };
}

fn inverseQuadratic(value: f64, linear: f64, quadratic: f64) f64 {
    return 2 * value / (linear + @sqrt(linear * linear + 4 * quadratic * value));
}

fn inverseParabolic(value: f64, quadratic: f64) f64 {
    return 2 * value / (1 + @sqrt(1 - 4 * quadratic * value * value));
}

fn inverseSurface(family: Family, projected: Point, d: f64) Point {
    const x = projected[0];
    const y = projected[1];
    return switch (family) {
        .t3_a => .{ (x - d * y / 2) / (1 + d / 2), y },
        .t3_b => projected / @as(Point, @splat(1 - d * x / 2 - d * y / 4)),
        .q4_a => .{ x, y / (1 + d * x / 2) },
        .q4_b => projected * @as(Point, @splat(2 / (1 + @sqrt(1 - d * x * y)))),
        .t6_a => .{ inverseQuadratic(x, 1, d / 2), y },
        .t6_b => .{ inverseQuadratic(x, 1 + d * (1 - y), -d), y },
        .t6_c => .{ inverseParabolic(x, d), y * (1 + d * std.math.pow(f64, inverseParabolic(x, d), 2)) },
        .q8_a => .{ x, y / (1 + d * x * x / 4) },
        .q8_b => .{ inverseQuadratic(x - d / 6 * (1 + y / 2), 1, -d / 6 * (1 + y / 2)), y },
        .q8_c, .q9_c => curved: {
            const u = inverseParabolic(x, d / (if (family == .q8_c) @as(f64, 8) else 4));
            const q = d * u * u / 4;
            break :curved .{ u, if (family == .q8_c) y * (1 + q / 2) / (1 + q) else inverseQuadratic(y * (1 + q), 1, q) };
        },
        .q9_a => .{ x, inverseQuadratic(y, 1, d * x * x / 4) },
        .q9_b => .{ inverseQuadratic(x - d * (1 - y * y) / 4, 1, -d * (1 - y * y) / 4), y },
    };
}

fn world(family: Family, p: Point, view: View) [3]f64 {
    const xyz = surface(family, p, view.level);
    const xy = view.rotate(.{ xyz[0] * view.aspect, xyz[1] });
    const scale = view.span_px / focal_px;
    return .{
        xy[0] * scale + view.offset[0] * xyz[2],
        xy[1] * scale - view.offset[1] * xyz[2],
        -xyz[2],
    };
}

fn project(xyz: [3]f64) Point {
    return .{ -xyz[0] / xyz[2], xyz[1] / xyz[2] };
}

fn bracket(comptime element: geometrykernels.MeshType, p: Point) f64 {
    if (!std.math.isFinite(p[0]) or !std.math.isFinite(p[1])) return -std.math.inf(f64);
    return if (element == .tri3 or element == .tri6)
        @min(p[0], p[1], 1 - p[0] - p[1])
    else
        1 - @max(@abs(p[0]), @abs(p[1]));
}

fn checkMaterial(actual: [2]f64, expected: Point) !void {
    try std.testing.expectApproxEqAbs(expected[0], actual[0], 5e-7);
    try std.testing.expectApproxEqAbs(expected[1], actual[1], 5e-7);
}

fn prepareMesh(comptime element: geometrykernels.MeshType, coords: []f64, connect: []usize, stages: *[1]shadertypes.ShaderPipeStageInput) meshtypes.MeshInput {
    for (connect, 0..) |*node, i| node.* = i;
    return .{
        .mesh_type = element,
        .coords = meshtypes.Coords.init(coords, connect.len),
        .connect = meshtypes.Connect.init(connect, 1, connect.len),
        .disp = null,
        .shaders = .{ .multifield_pipe = shaderops.identityMulti(3, .{
            .func_multi = .{ .channels = &fixture.material_channels },
        }, stages) },
    };
}

fn makeCamera(lens: Lens, dimensions: [2]u32, principal: Point) !cameratypes.CameraInput {
    var result = fixture.camera(dimensions, focal_px, principal);
    result.render_format = .{ .multifield = 3 };
    result.distort = try lensInput(lens);
    return result;
}

pub fn runMaterial(allocator: std.mem.Allocator, io: std.Io) !void {
    inline for (std.enums.values(Family)) |family| {
        for (views) |view| try checkMaterialFamily(family, allocator, io, view);
    }
}

fn checkMaterialFamily(comptime family: Family, allocator: std.mem.Allocator, io: std.Io, view: View) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const element = comptime family.element();
    const node_count = element.getNodesNum();
    var coords: [node_count][3]f64 = undefined;
    var xyz: [3][node_count]f64 = undefined;
    for (fixture.parentNodes(element), &coords, 0..) |p, *node, i| {
        node.* = world(family, p, view);
        for (0..3) |axis| xyz[axis][i] = node[axis];
    }
    var connect: [node_count]usize = undefined;
    var stages: [1]shadertypes.ShaderPipeStageInput = undefined;
    const mesh = prepareMesh(element, @as(*[node_count * 3]f64, @ptrCast(&coords)), &connect, &stages);
    const focal: Point = @splat(focal_px);
    const principal = center - focal * view.offset;
    const camera = try makeCamera(.none, size, principal);
    const prepared = try cameraprojops.CameraPrepared.init(alloc, camera);
    const solver_nodes = verif.worldNodesToSolverCoords(element, &prepared, &xyz[0], &xyz[1], &xyz[2]);
    const triangle = element == .tri3 or element == .tri6;
    const points: [8]Point = if (triangle)
        .{ .{ 0.2, 0.3 }, .{ 0.02, 0.6 }, .{ 0.78, 0.18 }, .{ 0.1, 0.85 }, .{ 0.7, 0.016 }, .{ 0.04, 0.04 }, .{ 0.45, 0.24 }, .{ 0.33, 0.33 } }
    else
        .{ .{ 0.18, -0.28 }, .{ -0.94, 0.67 }, .{ 0.86, 0.91 }, .{ 0.91, -0.88 }, .{ -0.84, -0.87 }, .{ 0.61, 0.61 }, .{ 0, 0 }, .{ 0, 0.91 } };

    errdefer std.debug.print("A1/C family {s}, view {any}\n", .{ @tagName(family), view });
    for (points) |point| {
        errdefer std.debug.print("A1 probe {any}\n", .{point});
        const target = principal + focal * project(world(family, point, view));
        const result = verif.solveParentFromIdealRaster(element, &prepared, &solver_nodes, target[0], target[1]);
        try std.testing.expect(result.converged);
        try checkMaterial(.{ result.xi_rec, result.eta_rec }, point);
    }

    const image = try fixture.render(alloc, io, &.{camera}, &.{mesh}, .singleroot);
    var hits: usize = 0;
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const pixel: Point = .{ @as(f64, @floatFromInt(x)) + 0.5, @as(f64, @floatFromInt(y)) + 0.5 };
            const expected = inverseSurface(family, view.unproject(pixel), view.level);
            const margin = bracket(element, expected);
            if (@abs(margin) < 1e-5) continue;
            const covered = image.get(&.{ 0, 0, 2, y, x }) == 1;
            errdefer std.debug.print("C1 ({d},{d}) expected {any}, margin={d}\n", .{ x, y, expected, margin });
            try std.testing.expectEqual(margin > 0, covered);
            if (!covered) continue;
            hits += 1;
            try checkMaterial(.{ image.get(&.{ 0, 0, 0, y, x }), image.get(&.{ 0, 0, 1, y, x }) }, expected);
        }
    }
    try std.testing.expect(hits > 6);

    for (render_lenses) |lens| {
        var cameras: [points.len]cameratypes.CameraInput = undefined;
        for (&cameras, points) |*output_camera, point| {
            const observed = focal * distort(lens, project(world(family, point, view)));
            output_camera.* = try makeCamera(lens, probe_size, probe_center - observed);
        }
        const distorted_image = try fixture.render(alloc, io, &cameras, &.{mesh}, .singleroot);
        for (points, 0..) |point, i| {
            errdefer std.debug.print("C2 lens {s} probe {d}\n", .{ @tagName(lens), i });
            try std.testing.expectEqual(@as(f64, 1), distorted_image.get(&.{ i, 0, 2, probe_pixel, probe_pixel }));
            try checkMaterial(.{ distorted_image.get(&.{ i, 0, 0, probe_pixel, probe_pixel }), distorted_image.get(&.{ i, 0, 1, probe_pixel, probe_pixel }) }, point);
        }
    }
}

// A polygon sampled directly from the manufactured boundary is independent of
// Riley's element inverse, coverage calculation and hulls.
const BoundarySegment = struct { start: Point, end: Point };
const boundary_margin = 0.001;

fn maskAt(segments: []const BoundarySegment, pixel: Point) ?bool {
    var inside = false;
    for (segments) |segment| {
        const edge = segment.end - segment.start;
        const offset = pixel - segment.start;
        const along = @reduce(.Add, offset * edge);
        const cross = edge[0] * offset[1] - edge[1] * offset[0];
        const length_squared = @reduce(.Add, edge * edge);
        if (along >= 0 and along <= length_squared and
            cross * cross < boundary_margin * boundary_margin * length_squared) return null;
        if ((segment.start[1] > pixel[1]) != (segment.end[1] > pixel[1])) {
            const crossing = segment.start[0] + offset[1] * edge[0] / edge[1];
            if (pixel[0] < crossing) inside = !inside;
        }
    }
    return inside;
}

pub fn runBoundary(allocator: std.mem.Allocator, io: std.Io) !void {
    inline for (.{
        Family.t3_a, .q4_a, .q4_b, .t6_b, .t6_c, .q8_b, .q8_c, .q9_b, .q9_c,
    }) |family| {
        for (views) |view| try checkBoundaryFamily(family, allocator, io, view);
    }
}

fn checkBoundaryFamily(comptime family: Family, allocator: std.mem.Allocator, io: std.Io, view: View) !void {
    const element = comptime family.element();
    const count = element.getNodesNum();
    const triangle = element == .tri3 or element == .tri6;
    const corners = if (triangle) 3 else 4;
    const nodes = fixture.parentNodes(element);
    const focal: Point = @splat(focal_px);
    const lenses = [_]Lens{.none} ++ render_lenses;
    var coords: [count][3]f64 = undefined;
    var connect: [count]usize = undefined;
    var stages: [1]shadertypes.ShaderPipeStageInput = undefined;
    for (nodes, &coords) |point, *coord| coord.* = world(family, point, view);
    const mesh = prepareMesh(element, @as(*[count * 3]f64, @ptrCast(&coords)), &connect, &stages);
    for (lenses) |lens| {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        errdefer std.debug.print("B fixture {s}, lens {s}, view {any}\n", .{ @tagName(family), @tagName(lens), view });
        const principal = center - focal * distort(lens, view.offset);
        const camera = try makeCamera(lens, size, principal);
        const mask = try fixture.render(alloc, io, &.{camera}, &.{mesh}, .singleroot);
        const segment_count = 128;
        var polygon: [corners * segment_count]Point = undefined;
        for (0..corners) |i| {
            const start: Point = nodes[i];
            const end: Point = nodes[(i + 1) % corners];
            for (0..segment_count) |j| {
                const t: f64 = @as(f64, @floatFromInt(j)) / segment_count;
                const point = start + (end - start) * @as(Point, @splat(t));
                polygon[i * segment_count + j] = principal + focal * distort(lens, project(world(family, point, view)));
            }
        }

        // Quad9's interior bubble vanishes on every edge. Compare its mask with
        // a Quad8 built from exactly the same boundary nodes.
        const matching_mask: ?ndarray.NDArray(f64) = if (element == .quad9) matching: {
            var boundary_coords: [8][3]f64 = coords[0..8].*;
            var boundary_connect: [8]usize = undefined;
            var boundary_stages: [1]shadertypes.ShaderPipeStageInput = undefined;
            const boundary_mesh = prepareMesh(.quad8, @as(*[24]f64, @ptrCast(&boundary_coords)), &boundary_connect, &boundary_stages);
            break :matching try fixture.render(alloc, io, &.{camera}, &.{boundary_mesh}, .singleroot);
        } else null;
        var hits: usize = 0;
        var segments: [polygon.len]BoundarySegment = undefined;
        for (0..size[1]) |y| {
            const py = @as(f64, @floatFromInt(y)) + 0.5;
            var count_on_row: usize = 0;
            var previous = polygon[polygon.len - 1];
            for (polygon) |current| {
                if (@min(previous[1], current[1]) <= py + boundary_margin and
                    @max(previous[1], current[1]) >= py - boundary_margin)
                {
                    segments[count_on_row] = .{ .start = previous, .end = current };
                    count_on_row += 1;
                }
                previous = current;
            }
            for (0..size[0]) |x| {
                const pixel: Point = .{ @as(f64, @floatFromInt(x)) + 0.5, py };
                const actual = mask.get(&.{ 0, 0, 2, y, x }) == 1;
                if (matching_mask) |other|
                    try std.testing.expectEqual(actual, other.get(&.{ 0, 0, 2, y, x }) == 1);
                const expected = maskAt(segments[0..count_on_row], pixel) orelse continue;
                errdefer std.debug.print("B1 pixel ({d},{d})\n", .{ x, y });
                try std.testing.expectEqual(expected, actual);
                hits += @intFromBool(expected);
            }
        }
        try std.testing.expect(hits > 6);

        const edge_fractions = [_]f64{ 0.025, 0.19, 0.50, 0.81, 0.975 };
        const interior: Point = if (triangle) .{ 1.0 / 3.0, 1.0 / 3.0 } else .{ 0, 0 };
        var cameras: [corners * edge_fractions.len * 2]cameratypes.CameraInput = undefined;
        for (0..corners) |edge| {
            const start: Point = nodes[edge];
            const end: Point = nodes[(edge + 1) % corners];
            for (edge_fractions, 0..) |t, sample| {
                const boundary_point = start + (end - start) * @as(Point, @splat(t));
                for ([_]f64{ -0.001, 0.001 }, 0..) |delta, side| {
                    const point = boundary_point + (interior - boundary_point) * @as(Point, @splat(delta));
                    const observed = focal * distort(lens, project(world(family, point, view)));
                    const index = 2 * (edge * edge_fractions.len + sample) + side;
                    cameras[index] = try makeCamera(lens, probe_size, probe_center - observed);
                }
            }
        }
        const edge_hits = try fixture.render(alloc, io, &cameras, &.{mesh}, .singleroot);
        for (0..cameras.len) |i| {
            errdefer std.debug.print("B2 edge probe {d}\n", .{i});
            try std.testing.expectEqual(i % 2 == 1, edge_hits.get(&.{ i, 0, 2, probe_pixel, probe_pixel }) == 1);
        }
    }
}

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const bernsteinsplit = @import("bernsteinsplit.zig");
const bernstein = @import("bernstein.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const cameraprojops = @import("cameraprojops.zig");
const distortbounds = @import("distortbounds.zig");
const geometrykernels = @import("geometrykernels.zig");
const rasterfrontend = @import("rasterfrontend.zig");
const elemfacing = @import("elemfacing.zig");
const patchcertificate = @import("patchcertificate.zig");
const seedorder = @import("multirootseedorder.zig");
const rasterconfig = @import("rasterconfig.zig");
const MultirootPatchCertificate = @import("rasterconfig.zig").MultirootPatchCertificate;
const hulledge = @import("hulledge.zig");
const shapefun = @import("shapefun.zig");
const tol = buildconfig.config.tol;
const vecstack = @import("vecstack.zig");

pub const Points = struct {
    x: [9]F = undefined,
    y: [9]F = undefined,
    count: u8 = 0,

    pub fn contains(self: *const Points, px: F, py: F) bool {
        if (self.count < 3) return false;
        var poly = HullPolyOnTheFly{ .count = self.count };
        @memcpy(poly.x[0..self.count], self.x[0..self.count]);
        @memcpy(poly.y[0..self.count], self.y[0..self.count]);
        calcEdgeTol(
            self.x[0..self.count],
            self.y[0..self.count],
            poly.tol_edge[0..self.count],
        );
        return containsOnTheFlyScalar(&poly, px, py);
    }
};

pub fn buildPointsFromClip(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
) Points {
    return buildPointsFromControls(bernstein.controlCount(N), camera, .{
        .x = bernstein.controlAxis(F, N, coords.x),
        .y = bernstein.controlAxis(F, N, coords.y),
        .z = bernstein.controlAxis(F, N, coords.z),
    });
}

pub fn buildPointsFromControls(
    comptime K: usize,
    camera: *const cameraprojops.CameraPrepared,
    controls: rasterfrontend.ElemCoords(K),
) Points {
    const offsets = camera.calcRasterOffsets();

    var points: [K]vecstack.Vec2F = undefined;
    var all_positive = true;

    for (0..K) |nn| {
        const z = controls.z[nn];
        if (z <= tol.culling.projective_z_min) {
            all_positive = false;
            continue;
        }
        points[nn] = vecstack.initVec2(
            F,
            controls.x[nn] / z + offsets.x_off,
            controls.y[nn] / z + offsets.y_off,
        );
    }

    if (all_positive) return fromPoints(&points);

    // A projective linear-fractional coordinate reaches its extrema on the
    // vertices of the positive-depth control polytope clipped at the near
    // plane. All control pairs include every actual polytope edge.
    const near_z = tol.culling.projective_z_min;
    var bounds = distortbounds.DistortBounds.initEmpty();
    var has_point = false;
    for (0..K) |ii| {
        if (controls.z[ii] > near_z) {
            bounds.include(points[ii].x(), points[ii].y());
            has_point = true;
        }
        for (ii + 1..K) |jj| {
            const zi = controls.z[ii];
            const zj = controls.z[jj];
            if ((zi > near_z) == (zj > near_z)) continue;
            const t = (near_z - zi) / (zj - zi);
            const x = controls.x[ii] + t * (controls.x[jj] - controls.x[ii]);
            const y = controls.y[ii] + t * (controls.y[jj] - controls.y[ii]);
            bounds.include(x / near_z + offsets.x_off, y / near_z + offsets.y_off);
            has_point = true;
        }
    }

    const halo: F = @floatFromInt(camera.prep_psf.halo_px);
    const sensor: distortbounds.DistortBounds = camera.ideal_sensor_bounds orelse .{
        .x_min = -halo,
        .x_max = @as(F, @floatFromInt(camera.pixels_num[0])) + halo,
        .y_min = -halo,
        .y_max = @as(F, @floatFromInt(camera.pixels_num[1])) + halo,
    };

    if (!has_point) return .{};

    return if (bounds.intersect(sensor)) |clipped| rectHull(clipped) else .{};
}

pub fn calcEdgeTol(x: []const F, y: []const F, tol_edge: []F) void {
    for (0..x.len) |ii| {
        const jj = (ii + 1) % x.len;
        const dx = x[jj] - x[ii];
        const dy = y[jj] - y[ii];
        tol_edge[ii] = tol.hull.scal_inclusion * @sqrt(dx * dx + dy * dy);
    }
}

pub const PrepareEdgesFn = *const fn (
    x: []const F,
    y: []const F,
    edges: []hulledge.HullEdge,
) void;

pub fn prepareEdgesScalar(x: []const F, y: []const F, edges: []hulledge.HullEdge) void {
    std.debug.assert(x.len == y.len and x.len == edges.len);
    for (0..x.len) |ii| {
        const jj = (ii + 1) % x.len;
        const dx = x[jj] - x[ii];
        const dy = y[jj] - y[ii];
        edges[ii] = hulledge.HullEdge.init(
            x[ii],
            y[ii],
            x[jj],
            y[jj],
            tol.hull.scal_inclusion * @sqrt(dx * dx + dy * dy),
        );
    }
}

pub const HullPolyPreCalc = struct {
    edges: [9]hulledge.HullEdge = undefined,
    count: u8 = 0,
    certificate: patchcertificate.Certificate = .unknown,
};

pub const HullPolyOnTheFly = struct {
    x: [9]F = undefined,
    y: [9]F = undefined,
    tol_edge: [9]F = undefined,
    count: u8 = 0,
    certificate: patchcertificate.Certificate = .unknown,
};

pub fn containsPreCalcScalar(poly: *const HullPolyPreCalc, px: F, py: F) bool {
    if (poly.count < 3) return false;
    for (poly.edges[0..poly.count]) |edge| {
        if (edge.eval(px, py) < 0) return false;
    }
    return true;
}

pub fn containsOnTheFlyScalar(poly: *const HullPolyOnTheFly, px: F, py: F) bool {
    if (poly.count < 3) return false;
    for (0..poly.count) |ii| {
        const jj = (ii + 1) % poly.count;
        const edge = hulledge.edgeFun3(
            poly.x[ii],
            poly.y[ii],
            poly.x[jj],
            poly.y[jj],
            px,
            py,
        );
        if (edge < -poly.tol_edge[ii]) return false;
    }
    return true;
}

pub fn childMaskPreCalcScalar(
    leaves: []const BezierLeafPreCalc,
    px: F,
    py: F,
) u16 {
    var mask: u16 = 0;
    for (leaves, 0..) |*leaf, ii| {
        if (leaf.poly.count < 3) continue;
        if (px < leaf.bbox[0] or px > leaf.bbox[1] or
            py < leaf.bbox[2] or py > leaf.bbox[3]) continue;

        if (containsPreCalcScalar(&leaf.poly, px, py)) {
            mask |= @as(u16, 1) << @as(u4, @intCast(ii));
        }
    }
    return mask;
}

pub fn childMaskOnTheFlyScalar(
    leaves: []const BezierLeafOnTheFly,
    px: F,
    py: F,
) u16 {
    var mask: u16 = 0;
    for (leaves, 0..) |*leaf, ii| {
        if (leaf.poly.count < 3) continue;
        if (px < leaf.bbox[0] or px > leaf.bbox[1] or
            py < leaf.bbox[2] or py > leaf.bbox[3]) continue;

        if (containsOnTheFlyScalar(&leaf.poly, px, py)) {
            mask |= @as(u16, 1) << @as(u4, @intCast(ii));
        }
    }
    return mask;
}

fn fromPoints(points_in: []const vecstack.Vec2F) Points {
    var points: [9]vecstack.Vec2F = undefined;
    @memcpy(points[0..points_in.len], points_in);
    vecstack.insertSortVec2(F, points[0..points_in.len]);

    var chain: [18]vecstack.Vec2F = undefined;
    var count: usize = 0;
    for (points[0..points_in.len]) |point| {
        while (count >= 2 and
            vecstack.Vec2Ops.cross3(F, chain[count - 2], chain[count - 1], point) <= 0)
        {
            count -= 1;
        }
        chain[count] = point;
        count += 1;
    }
    const lower_count = count;

    var ii = points_in.len;
    while (ii > 0) {
        ii -= 1;
        const point = points[ii];
        while (count > lower_count and
            vecstack.Vec2Ops.cross3(F, chain[count - 2], chain[count - 1], point) <= 0)
        {
            count -= 1;
        }
        chain[count] = point;
        count += 1;
    }
    if (count > 1) count -= 1;

    var result = Points{};
    if (count < 3) {
        // A collapsed projected footprint still covers its nearest pixel
        // centre, including when it falls between sample positions.
        const pad: F = @max(0.5, tol.hull.scal_inclusion);
        const min_x = points[0].x() - pad;
        const max_x = points[points_in.len - 1].x() + pad;
        var min_y = points[0].y();
        var max_y = min_y;
        for (points_in) |point| {
            min_y = @min(min_y, point.y());
            max_y = @max(max_y, point.y());
        }
        result.x[0..4].* = .{ min_x, min_x, max_x, max_x };
        result.y[0..4].* = .{ min_y - pad, max_y + pad, max_y + pad, min_y - pad };
        result.count = 4;
        return result;
    }
    // edgeFun3 has the opposite sign to the standard cross product.
    for (0..count) |nn| {
        const point = chain[count - 1 - nn];
        result.x[nn] = point.x();
        result.y[nn] = point.y();
    }
    result.count = @intCast(count);

    return result;
}

fn rectHull(bounds: distortbounds.DistortBounds) Points {
    return .{
        .x = [_]F{ bounds.x_min, bounds.x_min, bounds.x_max, bounds.x_max } ++
            @as([5]F, @splat(0)),
        .y = [_]F{ bounds.y_min, bounds.y_max, bounds.y_max, bounds.y_min } ++
            @as([5]F, @splat(0)),
        .count = 4,
    };
}

pub const BezierLeafPreCalc = struct {
    poly: HullPolyPreCalc = .{},
    bbox: [4]F = undefined,
};

pub const BezierLeafOnTheFly = struct {
    poly: HullPolyOnTheFly = .{},
    bbox: [4]F = undefined,
};

pub fn uniqueChildMask(leaves: anytype) u16 {
    var mask: u16 = 0;
    for (leaves, 0..) |*leaf, ii| {
        if (leaf.poly.certificate == .injective) mask |= @as(u16, 1) << @as(u4, @intCast(ii));
    }
    return mask;
}

const ChildProjection = struct { points: Points, certificate: patchcertificate.Certificate };

const BezierPatchRegion = struct {
    origin: [2]F,
    axis_u: [2]F,
    axis_v: [2]F,
};

fn mapPointToParentRegion(region: BezierPatchRegion, uv: [2]F) [2]F {
    return .{
        region.origin[0] + region.axis_u[0] * uv[0] +
            region.axis_v[0] * uv[1],
        region.origin[1] + region.axis_u[1] * uv[0] +
            region.axis_v[1] * uv[1],
    };
}

fn fixedChildRegion(
    comptime N: usize,
    child_idx: usize,
) BezierPatchRegion {
    if (comptime N == 6) {
        const local = [4]BezierPatchRegion{
            .{
                .origin = .{ 0, 0 },
                .axis_u = .{ 0.5, 0 },
                .axis_v = .{ 0, 0.5 },
            },
            .{
                .origin = .{ 0.5, 0 },
                .axis_u = .{ 0.5, 0 },
                .axis_v = .{ 0, 0.5 },
            },
            .{
                .origin = .{ 0, 0.5 },
                .axis_u = .{ 0.5, 0 },
                .axis_v = .{ 0, 0.5 },
            },
            .{
                .origin = .{ 0.5, 0 },
                .axis_u = .{ 0, 0.5 },
                .axis_v = .{ -0.5, 0.5 },
            },
        };
        return local[child_idx];
    }

    const u: F = if (child_idx % 2 == 0) -0.5 else 0.5;
    const v: F = if (child_idx < 2) -0.5 else 0.5;

    return .{
        .origin = .{ u, v },
        .axis_u = .{ 0.5, 0 },
        .axis_v = .{ 0, 0.5 },
    };
}

fn refinedChildRegion(comptime N: usize, child_idx: usize) BezierPatchRegion {
    const parent = fixedChildRegion(N, child_idx / 4);
    const local = fixedChildRegion(N, child_idx % 4);
    const u = @as(@Vector(2, F), parent.axis_u);
    const v = @as(@Vector(2, F), parent.axis_v);
    return .{
        .origin = mapPointToParentRegion(parent, local.origin),
        .axis_u = u * @as(@Vector(2, F), @splat(local.axis_u[0])) +
            v * @as(@Vector(2, F), @splat(local.axis_u[1])),
        .axis_v = u * @as(@Vector(2, F), @splat(local.axis_v[0])) +
            v * @as(@Vector(2, F), @splat(local.axis_v[1])),
    };
}

pub fn refinedSeeds(comptime N: usize) [if (N == 6) 15 else 16][2]F {
    const centroid: [2]F = if (N == 6) .{ 1.0 / 3.0, 1.0 / 3.0 } else .{ 0, 0 };
    // Tri6's centre child of the centre child shares the element centroid.
    var seeds: [if (N == 6) 15 else 16][2]F = undefined;
    for (&seeds, 0..) |*seed, ii| {
        seed.* = mapPointToParentRegion(refinedChildRegion(N, ii), centroid);
    }
    return seeds;
}

pub fn initialSeeds(comptime N: usize) [if (N == 6) 4 else 5][2]F {
    const centroid: [2]F = if (N == 6) .{ 1.0 / 3.0, 1.0 / 3.0 } else .{ 0, 0 };
    var seeds: [if (N == 6) 4 else 5][2]F = undefined;
    seeds[0] = centroid;
    // The central child of the midpoint triangle split shares the centroid.
    for (seeds[1..], 0..) |*seed, ii| {
        seed.* = mapPointToParentRegion(fixedChildRegion(N, ii), centroid);
    }
    return seeds;
}

pub fn childSeeds(comptime N: usize) [4][2]F {
    const initial = initialSeeds(N);
    return if (N == 6) .{ initial[1], initial[2], initial[3], initial[0] } else initial[1..5].*;
}

fn projectChildPoints(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
    mode: MultirootPatchCertificate,
    depth_bounds: ?*patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_child: ?*seedorder.Child,
) ChildProjection {
    @setFloatMode(.strict);
    const parents = comptime geometrykernels.parentNodeCoords(N);

    var child: rasterfrontend.ElemCoords(N) = undefined;

    for (parents, 0..) |node_uv, ii| {
        const uv = mapPointToParentRegion(region, node_uv);
        var weights: [N]F = undefined;
        var du: [N]F = undefined;
        var dv: [N]F = undefined;

        shapefun.shapeFunc(N, uv[0], uv[1], &weights, &du, &dv);
        child.x[ii] = 0;
        child.y[ii] = 0;
        child.z[ii] = 0;

        for (0..N) |nn| {
            child.x[ii] += weights[nn] * coords.x[nn];
            child.y[ii] += weights[nn] * coords.y[nn];
            child.z[ii] += weights[nn] * coords.z[nn];
        }
    }

    if (comptime F != f64) return .{
        .points = buildPointsFromClip(N, camera, child),
        .certificate = .unknown,
    };

    var scale: @Vector(3, f64) = @splat(0x1p-100);
    for (0..N) |ii| {
        scale = @max(scale, @abs(@as(@Vector(3, f64), .{ coords.x[ii], coords.y[ii], coords.z[ii] })));
    }
    const controls = elemfacing.buildControls(N, child.x, child.y, child.z);
    const certificate = patchcertificate.classify(N, mode, controls, scale);
    if (seed_child) |seed| {
        switch (seed_mode) {
            .s0, .s1 => unreachable,
            .s2, .s3 => {
                var min_z = std.math.inf(F);
                var max_abs_z = scale[2];
                for (controls.z) |z| {
                    min_z = @min(min_z, z);
                    max_abs_z = @max(max_abs_z, @abs(z));
                }
                const lower = min_z - 2048 * std.math.floatEps(F) * max_abs_z;
                if (lower > tol.culling.projective_z_min) seed.min_depth = lower;
            },
            .s4, .s5 => {
                const centre: F = if (N == 6) 1.0 / 3.0 else 0;
                var weights: [N]F = undefined;
                var du: [N]F = undefined;
                var dv: [N]F = undefined;
                shapefun.shapeFunc(N, centre, centre, &weights, &du, &dv);
                var xyz: @Vector(3, F) = @splat(0);
                for (weights, 0..) |w, ii| {
                    xyz += @as(@Vector(3, F), @splat(w)) *
                        @as(@Vector(3, F), .{ child.x[ii], child.y[ii], child.z[ii] });
                }
                if (xyz[2] > tol.culling.projective_z_min) {
                    const offsets = camera.calcRasterOffsets();
                    const px = xyz[0] / xyz[2] + offsets.x_off;
                    const py = xyz[1] / xyz[2] + offsets.y_off;
                    if (std.math.isFinite(px) and std.math.isFinite(py)) seed.projected = .{ px, py };
                }
            },
        }
    }
    if (depth_bounds) |bounds| {
        bounds.* = patchcertificate.boundDepth(N, controls, scale);
    }
    return .{
        .points = buildPointsFromControls(
            bernstein.controlCount(N),
            camera,
            .{ .x = controls.x, .y = controls.y, .z = controls.z },
        ),
        .certificate = certificate,
    };
}

fn calcChildBBox(
    points: *const Points,
    tol_edge: []const F,
) [4]F {
    var bbox: [4]F = .{
        std.math.inf(F),
        -std.math.inf(F),
        std.math.inf(F),
        -std.math.inf(F),
    };
    var max_tol_edge: F = 0;
    for (0..points.count) |ii| {
        bbox[0] = @min(bbox[0], points.x[ii]);
        bbox[1] = @max(bbox[1], points.x[ii]);
        bbox[2] = @min(bbox[2], points.y[ii]);
        bbox[3] = @max(bbox[3], points.y[ii]);
        max_tol_edge = @max(max_tol_edge, tol_edge[ii]);
    }
    bbox[0] -= max_tol_edge;
    bbox[1] += max_tol_edge;
    bbox[2] -= max_tol_edge;
    bbox[3] += max_tol_edge;
    return bbox;
}

fn prepareBezierLeafPreCalc(
    comptime N: usize,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
    mode: MultirootPatchCertificate,
    depth_bounds: ?*patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_child: ?*seedorder.Child,
) BezierLeafPreCalc {
    const child = projectChildPoints(N, camera, coords, region, mode, depth_bounds, seed_mode, seed_child);
    return materialisePreCalc(prepare_edges, child);
}

fn materialisePreCalc(
    comptime prepare_edges: PrepareEdgesFn,
    child: ChildProjection,
) BezierLeafPreCalc {
    const projected = child.points;
    var tol_edge: [9]F = undefined;
    calcEdgeTol(
        projected.x[0..projected.count],
        projected.y[0..projected.count],
        tol_edge[0..projected.count],
    );

    var leaf = BezierLeafPreCalc{
        .poly = .{ .count = projected.count, .certificate = child.certificate },
        .bbox = calcChildBBox(&projected, tol_edge[0..projected.count]),
    };

    prepare_edges(
        projected.x[0..projected.count],
        projected.y[0..projected.count],
        leaf.poly.edges[0..projected.count],
    );

    return leaf;
}

fn prepareBezierLeafOnTheFly(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
    mode: MultirootPatchCertificate,
    depth_bounds: ?*patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_child: ?*seedorder.Child,
) BezierLeafOnTheFly {
    const child = projectChildPoints(N, camera, coords, region, mode, depth_bounds, seed_mode, seed_child);
    return materialiseOnTheFly(child);
}

fn materialiseOnTheFly(
    child: ChildProjection,
) BezierLeafOnTheFly {
    const projected = child.points;
    var leaf = BezierLeafOnTheFly{
        .poly = .{ .count = projected.count, .certificate = child.certificate },
    };

    @memcpy(leaf.poly.x[0..projected.count], projected.x[0..projected.count]);
    @memcpy(leaf.poly.y[0..projected.count], projected.y[0..projected.count]);
    calcEdgeTol(
        projected.x[0..projected.count],
        projected.y[0..projected.count],
        leaf.poly.tol_edge[0..projected.count],
    );
    leaf.bbox = calcChildBBox(&projected, leaf.poly.tol_edge[0..projected.count]);

    return leaf;
}

fn parentScale(comptime N: usize, coords: rasterfrontend.ElemCoords(N)) @Vector(3, f64) {
    var scale: @Vector(3, f64) = @splat(0x1p-100);
    for (0..N) |ii| {
        scale = @max(scale, @abs(@as(@Vector(3, f64), .{ coords.x[ii], coords.y[ii], coords.z[ii] })));
    }
    return scale;
}

pub fn planRefinement(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
) patchcertificate.RefinementPlan {
    const parent = elemfacing.buildControls(N, coords.x, coords.y, coords.z);
    const coarse = bernsteinsplit.split(N, parent);
    const scale = parentScale(N, coords);
    var plan: patchcertificate.RefinementPlan = .{};
    for (coarse, 0..) |control, ii| {
        const bit = @as(u4, 1) << @as(u2, @intCast(ii));
        switch (patchcertificate.classify(N, mode, control, scale)) {
            .injective => plan.keep |= bit,
            .unknown => plan.refine |= bit,
        }
    }
    return plan;
}

fn materialiseControls(
    comptime N: usize,
    comptime Leaf: type,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    controls: elemfacing.Controls(bernstein.controlCount(N)),
    scale: @Vector(3, f64),
    certificate: patchcertificate.Certificate,
    depth_bounds: ?*patchcertificate.DepthBounds,
) Leaf {
    if (depth_bounds) |bounds| {
        bounds.* = patchcertificate.boundDepth(N, controls, scale);
    }
    const child: ChildProjection = .{
        .points = buildPointsFromControls(
            bernstein.controlCount(N),
            camera,
            .{ .x = controls.x, .y = controls.y, .z = controls.z },
        ),
        .certificate = certificate,
    };
    return if (Leaf == BezierLeafPreCalc) materialisePreCalc(prepare_edges, child) else materialiseOnTheFly(child);
}

pub fn prepareRefinedLeaves(
    comptime N: usize,
    comptime Leaf: type,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    plan: ?patchcertificate.RefinementPlan,
    depth_bounds: ?[]patchcertificate.DepthBounds,
    output: []Leaf,
) void {
    const parent = elemfacing.buildControls(N, coords.x, coords.y, coords.z);
    const coarse = bernsteinsplit.split(N, parent);
    const scale = parentScale(N, coords);
    const selection = plan orelse patchcertificate.RefinementPlan{ .refine = 15 };
    var index: usize = 0;
    for (coarse, 0..) |control, ii| {
        const bit = @as(u4, 1) << @as(u2, @intCast(ii));
        if (selection.keep & bit != 0) {
            output[index] = materialiseControls(
                N,
                Leaf,
                prepare_edges,
                camera,
                control,
                scale,
                .injective,
                if (depth_bounds) |bounds| &bounds[index] else null,
            );
            index += 1;
        }
        if (selection.refine & bit == 0) continue;
        for (bernsteinsplit.split(N, control)) |fine| {
            const certificate = patchcertificate.classify(N, mode, fine, scale);
            output[index] = materialiseControls(
                N,
                Leaf,
                prepare_edges,
                camera,
                fine,
                scale,
                certificate,
                if (depth_bounds) |bounds| &bounds[index] else null,
            );
            index += 1;
        }
    }
    std.debug.assert(index == output.len);
}

pub fn prepareBezierLeavesPreCalc(
    comptime N: usize,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?[]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: []BezierLeafPreCalc,
) void {
    const refined = output.len == 16;
    for (0..output.len) |ii| {
        const region = if (refined) refinedChildRegion(N, ii) else fixedChildRegion(N, ii);
        output[ii] = prepareBezierLeafPreCalc(
            N,
            prepare_edges,
            camera,
            coords,
            region,
            mode,
            if (depth_bounds) |bounds| &bounds[ii] else null,
            seed_mode,
            if (seed_children) |children| &children[ii] else null,
        );
    }
}

pub fn prepareBezierLeavesOnTheFly(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?[]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: []BezierLeafOnTheFly,
) void {
    const refined = output.len == 16;
    for (0..output.len) |ii| {
        const region = if (refined) refinedChildRegion(N, ii) else fixedChildRegion(N, ii);
        output[ii] = prepareBezierLeafOnTheFly(
            N,
            camera,
            coords,
            region,
            mode,
            if (depth_bounds) |bounds| &bounds[ii] else null,
            seed_mode,
            if (seed_children) |children| &children[ii] else null,
        );
    }
}

pub fn prepareFourBezierLeavesPreCalc(
    comptime N: usize,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?*[4]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: *[4]BezierLeafPreCalc,
) void {
    prepareBezierLeavesPreCalc(
        N,
        prepare_edges,
        camera,
        coords,
        mode,
        if (depth_bounds) |bounds| bounds else null,
        seed_mode,
        seed_children,
        output,
    );
}

pub fn prepareFourBezierLeavesOnTheFly(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?*[4]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: *[4]BezierLeafOnTheFly,
) void {
    prepareBezierLeavesOnTheFly(
        N,
        camera,
        coords,
        mode,
        if (depth_bounds) |bounds| bounds else null,
        seed_mode,
        seed_children,
        output,
    );
}

pub fn prepareFourBezierLeavesPreCalcScalar(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?*[4]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: *[4]BezierLeafPreCalc,
) void {
    prepareFourBezierLeavesPreCalc(
        N,
        prepareEdgesScalar,
        camera,
        coords,
        mode,
        depth_bounds,
        seed_mode,
        seed_children,
        output,
    );
}

pub fn prepareFourBezierLeavesOnTheFlyScalar(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    mode: MultirootPatchCertificate,
    depth_bounds: ?*[4]patchcertificate.DepthBounds,
    seed_mode: rasterconfig.MultirootSeedOrder,
    seed_children: ?*[4]seedorder.Child,
    output: *[4]BezierLeafOnTheFly,
) void {
    prepareFourBezierLeavesOnTheFly(
        N,
        camera,
        coords,
        mode,
        depth_bounds,
        seed_mode,
        seed_children,
        output,
    );
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "quad control net matches the tensor transform" {
    const grid = [3][3]usize{ .{ 0, 4, 1 }, .{ 7, 8, 5 }, .{ 3, 6, 2 } };
    const transform = [3][3]F{
        .{ 1, 0, 0 }, .{ -0.5, 2, -0.5 }, .{ 0, 0, 1 },
    };
    inline for (.{ 8, 9 }) |N| {
        var coords: rasterfrontend.ElemCoords(N) = undefined;
        for (0..N) |ii| {
            const v: F = @floatFromInt(ii);
            coords.x[ii] = v * v - 3 * v + 7;
            coords.y[ii] = 0.25 * v * v + v;
            coords.z[ii] = 1 + 0.125 * v;
        }
        const actual = rasterfrontend.ElemCoords(9){
            .x = bernstein.controlAxis(F, N, coords.x),
            .y = bernstein.controlAxis(F, N, coords.y),
            .z = bernstein.controlAxis(F, N, coords.z),
        };
        var nodes: rasterfrontend.ElemCoords(9) = undefined;
        for (0..N) |ii| {
            nodes.x[ii] = coords.x[ii];
            nodes.y[ii] = coords.y[ii];
            nodes.z[ii] = coords.z[ii];
        }
        if (N == 8) {
            inline for (.{ "x", "y", "z" }) |field| {
                const src = &@field(nodes, field);
                src[8] = 0.5 * (src[4] + src[5] + src[6] + src[7]) -
                    0.25 * (src[0] + src[1] + src[2] + src[3]);
            }
        }
        inline for (.{ "x", "y", "z" }) |field| {
            const src = @field(nodes, field);
            const got = @field(actual, field);
            for (0..3) |vv| for (0..3) |uu| {
                var expected: F = 0;
                for (0..3) |jj| for (0..3) |ii| {
                    expected += transform[vv][jj] * transform[uu][ii] *
                        src[grid[jj][ii]];
                };
                try std.testing.expectApproxEqAbs(expected, got[grid[vv][uu]], 1e-5);
            };
        }
    }
}

test "refined seed centres resolve the corresponding child bits" {
    inline for (.{ 4, 6, 8, 9 }) |N| {
        for (comptime refinedSeeds(N), 0..) |seed, idx| {
            const bit = @as(u16, 1) << @as(u4, @intCast(idx));
            try std.testing.expectEqual(0, patchcertificate.resolve(
                N,
                bit,
                true,
                null,
                bit,
                null,
                .{ 0, 0 },
                seed[0],
                seed[1],
                0,
            ));
        }
    }
    try std.testing.expectEqual(0x8000, patchcertificate.resolve(
        9,
        0x8000,
        true,
        null,
        0x8000,
        null,
        .{ 0, 0 },
        0.5,
        0.75,
        0,
    ));
}

test "shared Bernstein subdivision matches direct child restriction" {
    if (comptime F != f64) return error.SkipZigTest;
    inline for (.{ 4, 6, 8, 9 }) |N| {
        var coords: rasterfrontend.ElemCoords(N) = undefined;
        for (0..N) |ii| {
            const t: F = @floatFromInt(ii + 1);
            coords.x[ii] = t * t - 23;
            coords.y[ii] = 29 - 0.25 * t * t * t;
            coords.z[ii] = 2 + 0.125 * t;
        }
        const parent = elemfacing.buildControls(N, coords.x, coords.y, coords.z);
        const coarse = bernsteinsplit.split(N, parent);
        for (0..16) |ii| {
            const control = bernsteinsplit.split(N, coarse[ii / 4])[ii % 4];
            const region = refinedChildRegion(N, ii);
            var direct: rasterfrontend.ElemCoords(N) = undefined;
            for (geometrykernels.parentNodeCoords(N), 0..) |node, jj| {
                const uv = mapPointToParentRegion(region, node);
                var weights: [N]F = undefined;
                var du: [N]F = undefined;
                var dv: [N]F = undefined;
                shapefun.shapeFunc(N, uv[0], uv[1], &weights, &du, &dv);
                direct.x[jj] = 0;
                direct.y[jj] = 0;
                direct.z[jj] = 0;
                for (weights, 0..) |w, kk| {
                    direct.x[jj] += w * coords.x[kk];
                    direct.y[jj] += w * coords.y[kk];
                    direct.z[jj] += w * coords.z[kk];
                }
            }
            const expected = elemfacing.buildControls(N, direct.x, direct.y, direct.z);
            try std.testing.expectEqualDeep(expected, control);
        }
    }
}

test "adaptive child ownership addresses packed coarse and refined bits" {
    const plan: patchcertificate.RefinementPlan = .{ .keep = 1, .refine = 8 };
    try std.testing.expectEqual(5, plan.leafCount());
    try std.testing.expectEqual(0, patchcertificate.resolve(6, 1, true, plan, 1, null, .{ 0, 0 }, 0.2, 0.2, 0));
    const fine_centre = refinedSeeds(6)[14];
    try std.testing.expectEqual(0, patchcertificate.resolve(
        6,
        8,
        true,
        plan,
        8,
        null,
        .{ 0, 0 },
        fine_centre[0],
        fine_centre[1],
        0,
    ));
}

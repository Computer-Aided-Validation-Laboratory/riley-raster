// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const luca = @import("luca");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const F = buildconfig.F;
const gk = @import("../riley/zig/geometrykernels.zig");
const HullMultiRoot = @import("../riley/zig/hullmultiroot.zig").HullMultiRoot;
const newton = @import("../riley/zig/newton.zig");
const frontend = @import("../riley/zig/rasterfrontend.zig");

fn isInQuad(u: F, v: F) bool {
    const eps: F = 1e-9;
    return @abs(u) <= 1 + eps and @abs(v) <= 1 + eps;
}

fn validateNewtonHit(
    nodes: frontend.Vec3Slices(F),
    px: F,
    py: F,
    result: gk.GeometryResult(4),
) ?F {
    const weights = result.weights orelse return null;
    if (!std.math.isFinite(result.xi_out) or
        !std.math.isFinite(result.eta_out) or
        !isInQuad(result.xi_out, result.eta_out))
    {
        return null;
    }
    const state = newton.evaluateSolveState(
        4,
        px - 50,
        py - 50,
        nodes.x,
        nodes.y,
        nodes.z,
        result.xi_out,
        result.eta_out,
    );
    if (!std.math.isFinite(state.norm_resid_mag) or
        state.norm_resid_mag > buildconfig.config.tol.newton.norm_resid)
    {
        return null;
    }
    const GK = gk.Quad4Kernel();
    const inv_z = GK.calcInvZ(nodes, weights);
    if (!std.math.isFinite(inv_z) or inv_z <= 0) return null;
    return inv_z;
}

fn solveMultirootPoint(
    camera: *const luca.cameraprojops.CameraPrepared,
    coords: frontend.ElemCoords(4),
    px: F,
    py: F,
) ?F {
    const candidate = HullMultiRoot.buildPointsFromClip(4, camera, coords);
    if (!candidate.contains(px, py)) return null;

    var leaves: [4]HullMultiRoot.BezierLeafOnTheFly = undefined;
    HullMultiRoot.prepareFourBezierLeavesOnTheFly(4, camera, coords, .bernstein, &leaves);

    var mutable_coords = coords;
    const nodes = frontend.Vec3Slices(F){
        .x = &mutable_coords.x,
        .y = &mutable_coords.y,
        .z = &mutable_coords.z,
    };
    const GK = gk.Quad4Kernel();

    var best_inv_z: F = -std.math.inf(F);
    if (HullMultiRoot.childMaskOnTheFlyScalar(&leaves, px, py) == 0) return null;

    const seeds = comptime HullMultiRoot.initialSeeds(4);
    for (seeds) |seed| {
        const result = GK.solveWeightsNewton(
            buildconfig.config.multiroot_newton_iter_max,
            nodes,
            px,
            py,
            50,
            50,
            seed[0],
            seed[1],
        );
        if (validateNewtonHit(nodes, px, py, result)) |inv_z| {
            best_inv_z = @max(best_inv_z, inv_z);
        }
    }

    return if (best_inv_z > 0) best_inv_z else null;
}

fn quadraticRealRoots(a: F, b: F, c: F, roots: *[2]F) usize {
    const scale = @max(@as(F, 1), @max(@abs(a), @max(@abs(b), @abs(c))));
    if (@abs(a) <= 1e-14 * scale) {
        if (@abs(b) <= 1e-14 * scale) return 0;
        roots[0] = -c / b;
        return 1;
    }
    const discriminant = b * b - 4 * a * c;
    if (discriminant < -1e-12 * scale * scale) return 0;
    const sqrt_disc = @sqrt(@max(@as(F, 0), discriminant));
    roots[0] = (-b - sqrt_disc) / (2 * a);
    roots[1] = (-b + sqrt_disc) / (2 * a);
    return if (sqrt_disc <= 1e-13 * scale) 1 else 2;
}

pub fn run(allocator: std.mem.Allocator, io: std.Io) !void {
    _ = io;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const local_alloc = arena.allocator();
    const camera = try luca.cameraprojops.CameraPrepared.init(local_alloc, .{
        .pixels_num = .{ 100, 100 },
        .pixels_size = .{ 5.3e-6, 5.3e-6 },
        .pos_world = .{ .vec = .{ 0, 0, -1 } },
        .rot_world = luca.Rotation.init(0, 0, 0),
        .roi_cent_world = .{ .vec = .{ 0, 0, 0 } },
        .focal_length = 5.0e-2,
        .sub_sample = 1,
    });

    inline for (.{ 4, 6, 8, 9 }) |N| {
        const parents = comptime luca.shapefun.parentNodeCoords(N);
        const center = [2]F{
            if (N == 6) 1.0 / 3.0 else 0,
            if (N == 6) 1.0 / 3.0 else 0,
        };
        const expected_count: usize = if (N == 9) 17 else 2 * N + 1;
        try std.testing.expectEqual(expected_count, gk.multiRootSeedCount(N));
        for (0..N) |nn| {
            const node = gk.multiRootSeedCoords(N, @intCast(nn));
            try std.testing.expectEqualDeep(parents[nn], node);
            if (N == 9 and nn == 8) continue;
            const midpoint = gk.multiRootSeedCoords(N, @intCast(N + nn));
            try std.testing.expectApproxEqAbs(
                0.5 * (center[0] + node[0]),
                midpoint[0],
                1e-14,
            );
            try std.testing.expectApproxEqAbs(
                0.5 * (center[1] + node[1]),
                midpoint[1],
                1e-14,
            );
        }
        if (N != 9) {
            try std.testing.expectEqualDeep(
                center,
                gk.multiRootSeedCoords(N, @intCast(2 * N)),
            );
        }
    }

    const xi_nodes = [_]F{ -1, 1, 1, -1, 0, 1, 0, -1, 0 };
    const eta_nodes = [_]F{ -1, -1, 1, 1, -1, 0, 1, 0, 0 };
    var coords: frontend.ElemCoords(9) = undefined;
    for (0..9) |nn| {
        const xi = xi_nodes[nn];
        coords.x[nn] = 100 * (xi - 0.8 * xi * xi);
        coords.y[nn] = -100 * eta_nodes[nn];
        coords.z[nn] = 1 + 0.2 * xi;
    }
    try std.testing.expectEqual(
        frontend.ElemRootClass.multi_root,
        frontend.classifyHighOrdFacing(9, coords).?,
    );

    const target_x: F = 0.2;
    const discriminant = @sqrt(0.96 * 0.96 - 4 * 0.8 * 0.2);
    const near_xi = (0.96 - discriminant) / 1.6;
    const far_xi = (0.96 + discriminant) / 1.6;
    const nodes = frontend.Vec3Slices(F){
        .x = &coords.x,
        .y = &coords.y,
        .z = &coords.z,
    };
    const GK = gk.Quad89Kernel(9);
    const near = GK.solveWeightsNewton(
        buildconfig.config.raster_newton_iter_max,
        nodes,
        50 + 100 * target_x,
        50,
        50,
        50,
        near_xi * 0.9,
        0,
    );
    const far = GK.solveWeightsNewton(
        buildconfig.config.raster_newton_iter_max,
        nodes,
        50 + 100 * target_x,
        50,
        50,
        50,
        far_xi * 0.9,
        0,
    );
    try std.testing.expect(near.weights != null);
    try std.testing.expect(far.weights != null);
    try std.testing.expectApproxEqAbs(near_xi, near.xi_out, 1e-8);
    try std.testing.expectApproxEqAbs(far_xi, far.xi_out, 1e-8);
    try std.testing.expect(frontend.projectedJacDetPhysical(
        9,
        nodes,
        near.xi_out,
        0,
    ) < 0);
    try std.testing.expect(frontend.projectedJacDetPhysical(
        9,
        nodes,
        far.xi_out,
        0,
    ) > 0);
    try std.testing.expect(GK.calcInvZ(nodes, near.weights.?) >
        GK.calcInvZ(nodes, far.weights.?));

    const candidate = HullMultiRoot.buildPointsFromClip(9, &camera, coords);
    try std.testing.expect(candidate.contains(50 + 100 * target_x, 50));

    try checkControlNearPlane(&camera);
    try checkPreparedHullEdges(&camera);
    try checkParentOnlyHierarchyMisses(&camera);

    try checkFoldedQuad4(&camera);
}

fn checkFoldedQuad4(camera: *const luca.cameraprojops.CameraPrepared) !void {
    const parents = luca.shapefun.parentNodeCoords(4);
    for ([_]F{ -1, 1 }) |polarity| {
        var coords: frontend.ElemCoords(4) = undefined;
        for (parents, 0..) |parent, i| {
            const u = parent[0];
            const v = parent[1];
            coords.x[i] = 20 * u * (v + 0.5);
            coords.y[i] = -20 * polarity * v;
            coords.z[i] = 1 + 0.1 * u;
        }
        try std.testing.expectEqual(frontend.ElemRootClass.multi_root, frontend.classifyHighOrdFacing(4, coords).?);

        var hits: usize = 0;
        for (0..10) |y| {
            const py = 10 * @as(F, @floatFromInt(y)) + 5;
            const w = (py - 50) / (-20 * polarity);
            for (0..10) |x| {
                const px = 10 * @as(F, @floatFromInt(x)) + 5;
                const u_scale = (px - 50) / 20;
                var roots: [2]F = undefined;
                const count = quadraticRealRoots(0.1 * w, w + 0.5 - 0.1 * u_scale, -u_scale, &roots);
                var nearest: F = 0;
                for (roots[0..count]) |u| {
                    const depth = 1 + 0.1 * u;
                    if (isInQuad(u, w * depth)) nearest = @max(nearest, 1 / depth);
                }
                if (nearest == 0) continue;
                const actual = solveMultirootPoint(camera, coords, px, py) orelse return error.MissedQuad4Fold;
                try std.testing.expectApproxEqAbs(nearest, actual, 1e-6 * @max(1, nearest));
                hits += 1;
            }
        }
        try std.testing.expectEqual(@as(usize, 10), hits);
    }
}

fn checkControlNearPlane(camera: *const luca.cameraprojops.CameraPrepared) !void {
    const parents = comptime luca.shapefun.parentNodeCoords(8);
    var coords: frontend.ElemCoords(8) = undefined;
    for (parents, 0..) |parent, nn| {
        const u = parent[0];
        const v = parent[1];
        coords.x[nn] = 20 * u * u;
        coords.y[nn] = -20 * v;
        coords.z[nn] = 0.1 + 0.9 * u * u;
    }
    const candidate = HullMultiRoot.buildPointsFromClip(8, camera, coords);
    for (0..candidate.count) |ii| {
        try std.testing.expect(candidate.x[ii] >= 0 and candidate.x[ii] <= 100);
        try std.testing.expect(candidate.y[ii] >= 0 and candidate.y[ii] <= 100);
    }
    for (0..21) |ui| {
        for (0..21) |vi| {
            const u = @as(F, @floatFromInt(ui)) / 10 - 1;
            const v = @as(F, @floatFromInt(vi)) / 10 - 1;
            const z = 0.1 + 0.9 * u * u;
            const px = 20 * u * u / z + 50;
            const py = -20 * v / z + 50;
            if (px >= 0 and px <= 100 and py >= 0 and py <= 100)
                try std.testing.expect(candidate.contains(px, py));
        }
    }
}

fn checkPreparedHullEdges(camera: *const luca.cameraprojops.CameraPrepared) !void {
    const x = [_]F{ 4, 4, 80, 80 };
    const y = [_]F{ 4, 80, 80, 4 };
    var poly_fly = HullMultiRoot.HullPolyOnTheFly{ .count = @intCast(x.len) };
    @memcpy(poly_fly.x[0..x.len], x[0..x.len]);
    @memcpy(poly_fly.y[0..x.len], y[0..x.len]);
    HullMultiRoot.calcEdgeTol(&x, &y, poly_fly.tol_edge[0..x.len]);

    var poly_pre = HullMultiRoot.HullPolyPreCalc{ .count = @intCast(x.len) };
    HullMultiRoot.prepareEdges(&x, &y, poly_pre.edges[0..x.len]);
    for (0..100) |yy| {
        for (0..100) |xx| {
            const px: F = @as(F, @floatFromInt(xx)) + 0.5;
            const py: F = @as(F, @floatFromInt(yy)) + 0.5;
            try std.testing.expectEqual(
                HullMultiRoot.containsOnTheFlyScalar(&poly_fly, px, py),
                HullMultiRoot.containsPreCalcScalar(&poly_pre, px, py),
            );
        }
    }
    for ([_]F{ -1.0e-7, 0, 1.0e-7, 0.5, 75.999999 }) |offset| {
        const px = 4 + offset;
        const py: F = 40;
        try std.testing.expectEqual(
            HullMultiRoot.containsOnTheFlyScalar(&poly_fly, px, py),
            HullMultiRoot.containsPreCalcScalar(&poly_pre, px, py),
        );
    }

    const large_x = [_]F{ 1e6, 1e6, 1e6 + 1e-3, 1e6 + 1e-3 };
    const large_y = [_]F{ 1e6, 1e6 + 10, 1e6 + 10, 1e6 };
    var large_poly_fly = HullMultiRoot.HullPolyOnTheFly{ .count = 4 };
    @memcpy(large_poly_fly.x[0..4], large_x[0..4]);
    @memcpy(large_poly_fly.y[0..4], large_y[0..4]);
    HullMultiRoot.calcEdgeTol(&large_x, &large_y, large_poly_fly.tol_edge[0..4]);

    var large_poly_pre = HullMultiRoot.HullPolyPreCalc{ .count = 4 };
    HullMultiRoot.prepareEdges(&large_x, &large_y, large_poly_pre.edges[0..4]);
    for ([_]F{ 0, 0.25, 0.5, 0.75, 1 }) |fraction| {
        const px = 1e6 + fraction * 1e-3;
        const py: F = 1e6 + 5;
        const old = HullMultiRoot.containsOnTheFlyScalar(&large_poly_fly, px, py);
        if (old) {
            try std.testing.expect(
                HullMultiRoot.containsPreCalcScalar(&large_poly_pre, px, py),
            );
        }
    }

    var behind: frontend.ElemCoords(4) = .{
        .x = .{ 0, 1, 1, 0 },
        .y = .{ 0, 0, 1, 1 },
        .z = .{ 0, 0, 0, 0 },
    };
    try std.testing.expectEqual(
        @as(u8, 0),
        HullMultiRoot.buildPointsFromClip(4, camera, behind).count,
    );
    behind.z = .{ 1, 1, 1, 1 };
    behind.x = .{ 0, 0, 0, 0 };
    behind.y = .{ 0, 0, 0, 0 };
    const degenerate = HullMultiRoot.buildPointsFromClip(4, camera, behind);
    try std.testing.expectEqual(@as(u8, 4), degenerate.count);
    try std.testing.expect(degenerate.contains(50, 50));
}

fn checkParentOnlyHierarchyMisses(camera: *const luca.cameraprojops.CameraPrepared) !void {
    const parents = comptime luca.shapefun.parentNodeCoords(9);
    var coords: frontend.ElemCoords(9) = undefined;
    for (parents, 0..) |parent, nn| {
        const u = parent[0];
        const v = parent[1];
        coords.x[nn] = 100 * (u - 0.8 * u * u);
        coords.y[nn] = -100 * v;
        coords.z[nn] = 1 + 0.2 * u;
    }
    const parent_hull = HullMultiRoot.buildPointsFromClip(9, camera, coords);
    var leaves: [4]HullMultiRoot.BezierLeafOnTheFly = undefined;
    HullMultiRoot.prepareFourBezierLeavesOnTheFly(9, camera, coords, .bernstein, &leaves);
    var certified: [4]HullMultiRoot.BezierLeafPreCalc = undefined;
    HullMultiRoot.prepareFourBezierLeavesPreCalc(9, camera, coords, .bernstein_solzhu, &certified);
    for (leaves, certified, 0..) |plain, tested, index| {
        try std.testing.expect(!plain.injective);
        try std.testing.expectEqual(F == f64 and index % 2 == 0, tested.injective);
    }

    var rejected_misses: usize = 0;
    for (0..100) |yy| {
        const py: F = @as(F, @floatFromInt(yy)) + 0.5;
        for (0..100) |xx| {
            const px: F = @as(F, @floatFromInt(xx)) + 0.5;
            if (!parent_hull.contains(px, py)) continue;
            if (HullMultiRoot.childMaskOnTheFlyScalar(&leaves, px, py) == 0)
                rejected_misses += 1;
        }
    }
    try std.testing.expect(rejected_misses > 0);

    const common = @import("../riley/zig/hullmultiroot_common.zig");
    inline for (.{ .fixed, .adaptive }) |mode| {
        var fine: [16]common.BezierLeafPreCalc = undefined;
        var coarse: [4]common.BezierLeafPreCalc = undefined;
        const partition = common.prepareRefinedPartition(
            9,
            common.BezierLeafPreCalc,
            common.prepareEdgesScalar,
            camera,
            coords,
            mode,
            &fine,
            &coarse,
        );
        for (0..100) |yy| {
            const y: F = @as(F, @floatFromInt(yy)) + 0.5;
            for (0..100) |xx| {
                const x: F = @as(F, @floatFromInt(xx)) + 0.5;
                const flat = common.refinedMaskScalar(common.BezierLeafPreCalc, &fine, &.{}, partition, x, y);
                const hierarchy = common.refinedMaskScalar(common.BezierLeafPreCalc, &fine, &coarse, partition, x, y);
                try std.testing.expectEqual(flat, hierarchy);
            }
        }
    }
}

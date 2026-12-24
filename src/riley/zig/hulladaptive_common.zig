// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const cameraprojops = @import("luca").cameraprojops;
const geometrykernels = @import("geometrykernels.zig");
const rasterconfig = @import("rasterconfig.zig");
const rasterfrontend = @import("rasterfrontend.zig");
const hulledge = @import("hulledge.zig");
const hullmultiroot = @import("hullmultiroot_common.zig");
const tol = buildconfig.config.tol;

pub fn Points(comptime N: usize) type {
    const NH = blk: {
        for (std.enums.values(geometrykernels.MeshType)) |mt| {
            if (mt.getNodesNum() == N) {
                if (mt == .tri3) break :blk 0;
                break :blk geometrykernels.getNumHullPoints(mt);
            }
        }
        break :blk 0;
    };

    return struct {
        x: [NH]F,
        y: [NH]F,
    };
}

fn convexifyHullInPlace(
    comptime NH: usize,
    hull_x: *[NH]F,
    hull_y: *[NH]F,
) void {
    var ii: usize = 0;
    while (ii < 10) : (ii += 1) {
        var changed = false;

        for (0..NH) |nn| {
            const pp = (nn + NH - 1) % NH;
            const mm = (nn + 1) % NH;

            // Vis elems are CW. For CW: convex is val < 0, concave is val > 0.
            const val = hulledge.edgeFun3(
                hull_x[pp],
                hull_y[pp],
                hull_x[mm],
                hull_y[mm],
                hull_x[nn],
                hull_y[nn],
            );

            if (val > 0) {
                hull_x[nn] = 0.5 * (hull_x[pp] + hull_x[mm]);
                hull_y[nn] = 0.5 * (hull_y[pp] + hull_y[mm]);
                changed = true;
            }
        }

        if (!changed) break;
    }
}

pub fn buildPointsFromClip(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords_elem: rasterfrontend.ElemCoords(N),
    fallback: rasterconfig.AdaptiveHullFallback,
) Points(N) {
    const offsets = camera.calcRasterOffsets();

    var lx: [N]F = undefined;
    var ly: [N]F = undefined;
    for (0..N) |nn| {
        lx[nn] = coords_elem.x[nn] / coords_elem.z[nn] + offsets.x_off;
        ly[nn] = coords_elem.y[nn] / coords_elem.z[nn] + offsets.y_off;
    }

    if (N == 4) {
        var hull: Points(4) = undefined;
        inline for (0..4) |nn| {
            hull.x[nn] = lx[nn];
            hull.y[nn] = ly[nn];
        }
        return hull;
    }

    const cos_lower = @cos(std.math.degreesToRadians(
        tol.hull.corner_midside_ang_lower_deg,
    ));
    const cos_upper = @cos(std.math.degreesToRadians(
        tol.hull.corner_midside_ang_upper_deg,
    ));

    if (N == 6) {
        var hull = buildCurved(6, coords_elem, &lx, &ly, offsets.x_off, offsets.y_off) orelse
            return nearPlaneHull(6, camera, coords_elem);

        if (fallback == .convex) {
            const corner_midsides = [3][2]usize{
                .{ 5, 3 },
                .{ 3, 4 },
                .{ 4, 5 },
            };
            var trigger = false;

            for (corner_midsides, 0..) |mids, nn| {
                const cos_theta = calcCornerMidsideCosTheta(
                    lx[nn],
                    ly[nn],
                    lx[mids[0]],
                    ly[mids[0]],
                    lx[mids[1]],
                    ly[mids[1]],
                ) orelse -2.0;
                if (cos_theta >= cos_lower or cos_theta <= cos_upper) {
                    trigger = true;
                    break;
                }
            }

            if (trigger) convexifyHullInPlace(6, &hull.x, &hull.y);
        }
        return hull;
    }

    if (N == 8 or N == 9) {
        var hull = buildCurved(N, coords_elem, &lx, &ly, offsets.x_off, offsets.y_off) orelse
            return nearPlaneHull(N, camera, coords_elem);

        if (fallback == .convex) {
            const corner_midsides = [4][2]usize{
                .{ 7, 4 },
                .{ 4, 5 },
                .{ 5, 6 },
                .{ 6, 7 },
            };
            var trigger = false;
            for (corner_midsides, 0..) |mids, nn| {
                const cos_theta = calcCornerMidsideCosTheta(
                    lx[nn],
                    ly[nn],
                    lx[mids[0]],
                    ly[mids[0]],
                    lx[mids[1]],
                    ly[mids[1]],
                ) orelse -2.0;
                if (cos_theta >= cos_lower or cos_theta <= cos_upper) {
                    trigger = true;
                    break;
                }
            }

            if (trigger) convexifyHullInPlace(8, &hull.x, &hull.y);
        }
        return hull;
    }

    unreachable;
}

fn buildCurved(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    lx: *const [N]F,
    ly: *const [N]F,
    x_off: F,
    y_off: F,
) ?Points(N) {
    const corners = if (N == 6) 3 else 4;
    var hull: Points(N) = undefined;
    inline for (0..corners) |start| {
        const end = (start + 1) % corners;
        const mid = corners + start;
        const control_z = bezierControl(coords.z[start], coords.z[mid], coords.z[end]);
        if (control_z <= tol.culling.projective_z_min) return null;

        hull.x[2 * start] = lx[start];
        hull.y[2 * start] = ly[start];
        const outward = hulledge.edgeFun3(
            lx[start],
            ly[start],
            lx[end],
            ly[end],
            lx[mid],
            ly[mid],
        ) < 0;
        if (outward) {
            // Perspective turns the edge into a rational quadratic. Its
            // projected control polygon encloses it at positive control depths.
            hull.x[2 * start + 1] = bezierControl(coords.x[start], coords.x[mid], coords.x[end]) / control_z + x_off;
            hull.y[2 * start + 1] = bezierControl(coords.y[start], coords.y[mid], coords.y[end]) / control_z + y_off;
        } else {
            hull.x[2 * start + 1] = lx[mid];
            hull.y[2 * start + 1] = ly[mid];
        }
    }
    return hull;
}

fn nearPlaneHull(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
) Points(N) {
    // Reuse the clipped control-net bounds when an edge control cannot be
    // projected safely. The adaptive tessellation needs a fixed vertex count.
    const clipped = hullmultiroot.buildPointsFromClip(N, camera, coords);
    std.debug.assert(clipped.count == 0 or clipped.count == 4);
    var hull: Points(N) = .{ .x = @splat(0), .y = @splat(0) };
    if (clipped.count == 0) return hull;
    const n = hull.x.len;
    var vertex: usize = 0;
    for (0..4) |edge| {
        const next = (edge + 1) % 4;
        hull.x[vertex] = clipped.x[edge];
        hull.y[vertex] = clipped.y[edge];
        vertex += 1;
        if (n == 8 or edge % 2 == 0) {
            hull.x[vertex] = 0.5 * (clipped.x[edge] + clipped.x[next]);
            hull.y[vertex] = 0.5 * (clipped.y[edge] + clipped.y[next]);
            vertex += 1;
        }
    }
    return hull;
}

fn calcCornerMidsideCosTheta(
    cx: F,
    cy: F,
    px: F,
    py: F,
    nx: F,
    ny: F,
) ?F {
    const ax = px - cx;
    const ay = py - cy;
    const bx = nx - cx;
    const by = ny - cy;

    const a_mag_sq = ax * ax + ay * ay;
    const b_mag_sq = bx * bx + by * by;
    if (a_mag_sq <= 0.0 or b_mag_sq <= 0.0) {
        return null;
    }

    const inv_a_mag = 1.0 / @sqrt(a_mag_sq);
    const inv_b_mag = 1.0 / @sqrt(b_mag_sq);
    return (ax * inv_a_mag) * (bx * inv_b_mag) + (ay * inv_a_mag) * (by * inv_b_mag);
}

fn bezierControl(start: F, mid: F, end: F) F {
    return 2.0 * mid - 0.5 * (start + end);
}

test "outward adaptive support projects its pre-divide Bezier control" {
    const nodes = rasterfrontend.ElemCoords(6){
        .x = .{ 0, 0, 6, -2, 3, 3 },
        .y = .{ 0, 4, 0, 2, 2, 0 },
        .z = .{ 2, 4, 3, 2, 3.5, 2.5 },
    };
    var x: [6]F = undefined;
    var y: [6]F = undefined;
    for (0..6) |i| {
        x[i] = nodes.x[i] / nodes.z[i] + 10;
        y[i] = nodes.y[i] / nodes.z[i] + 20;
    }
    const hull = buildCurved(6, nodes, &x, &y, 10, 20).?;
    try std.testing.expectEqual(@as(F, 6), hull.x[1]);
    try std.testing.expectEqual(@as(F, 22), hull.y[1]);

    var unsafe = nodes;
    unsafe.z[3] = 1;
    try std.testing.expect(buildCurved(6, unsafe, &x, &y, 10, 20) == null);
}

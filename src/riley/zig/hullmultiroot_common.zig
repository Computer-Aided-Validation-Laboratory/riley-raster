// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const elemfacing = @import("elemfacing.zig");
const bernstein = @import("bernstein.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const cameraprojops = @import("cameraprojops.zig");
const distortbounds = @import("distortbounds.zig");
const geometrykernels = @import("geometrykernels.zig");
const rasterfrontend = @import("rasterfrontend.zig");
const hulledge = @import("hulledge.zig");
const patchcertificate = @import("patchcertificate.zig");
const rasterconfig = @import("rasterconfig.zig");
const MultirootPatchCertificate = rasterconfig.MultirootPatchCertificate;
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
};

pub const HullPolyOnTheFly = struct {
    x: [9]F = undefined,
    y: [9]F = undefined,
    tol_edge: [9]F = undefined,
    count: u8 = 0,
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
) u8 {
    var mask: u8 = 0;
    for (leaves, 0..) |*leaf, ii| {
        if (px < leaf.bbox[0] or px > leaf.bbox[1] or
            py < leaf.bbox[2] or py > leaf.bbox[3]) continue;

        if (containsPreCalcScalar(&leaf.poly, px, py)) {
            mask |= @as(u8, 1) << @as(u3, @intCast(ii));
        }
    }
    return mask;
}

pub fn childMaskOnTheFlyScalar(
    leaves: []const BezierLeafOnTheFly,
    px: F,
    py: F,
) u8 {
    var mask: u8 = 0;
    for (leaves, 0..) |*leaf, ii| {
        if (px < leaf.bbox[0] or px > leaf.bbox[1] or
            py < leaf.bbox[2] or py > leaf.bbox[3]) continue;

        if (containsOnTheFlyScalar(&leaf.poly, px, py)) {
            mask |= @as(u8, 1) << @as(u3, @intCast(ii));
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
    injective: bool = false,
    poly: HullPolyPreCalc = .{},
    bbox: [4]F = undefined,
};

pub const BezierLeafOnTheFly = struct {
    injective: bool = false,
    poly: HullPolyOnTheFly = .{},
    bbox: [4]F = undefined,
};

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

pub const SeedBank = struct {
    points: [9][2]F = @splat(.{ 0, 0 }),
    count: usize = 0,
};

pub fn selectSeeds(comptime N: usize, solver: rasterconfig.SolverMode, tuning: rasterconfig.SolverTuningMultiroot) SeedBank {
    const default_contraction = buildconfig.config.multiroot_seed_contraction;
    if (N == 4) return comptime buildSeedBank(N, .s0, default_contraction);

    const bank = tuning.seed_bank orelse switch (solver) {
        .singleroot => unreachable,
        .multiroot_fast => rasterconfig.MultirootSeedBank.s2,
        .multiroot_robust => rasterconfig.MultirootSeedBank.dual_corners,
    };
    const default_banks = comptime blk: {
        const banks = std.enums.values(rasterconfig.MultirootSeedBank);
        var result: [banks.len]SeedBank = undefined;
        for (banks, 0..) |placement, ii| result[ii] = buildSeedBank(N, placement, default_contraction);
        break :blk result;
    };
    if (bank == .dual_corners or bank == .dual_corners_reversed or
        tuning.seed_contraction == default_contraction)
    {
        return default_banks[@backingInt(bank)];
    }
    return buildSeedBank(N, bank, tuning.seed_contraction);
}

fn buildSeedBank(comptime N: usize, bank: rasterconfig.MultirootSeedBank, alpha: F) SeedBank {
    const baseline = initialSeeds(N);
    const centroid = baseline[0];
    const corners = if (N == 6) 3 else 4;
    const parents = geometrykernels.parentNodeCoords(N);
    var result: SeedBank = .{};
    if (bank == .dual_corners or bank == .dual_corners_reversed) {
        const inner, const outer = buildconfig.config.multiroot_dual_corner_contractions;
        const contractions = if (bank == .dual_corners) [2]F{ inner, outer } else [2]F{ outer, inner };
        for (contractions) |contraction| {
            for (parents[0..corners]) |node| {
                result.points[result.count] = .{
                    centroid[0] + contraction * (node[0] - centroid[0]),
                    centroid[1] + contraction * (node[1] - centroid[1]),
                };
                result.count += 1;
            }
        }
        return result;
    }

    if (bank == .s0 or bank == .s4 or bank == .s5 or bank == .s6 or
        (N == 6 and (bank == .s1 or bank == .s7 or bank == .s8)))
    {
        result.points[0] = centroid;
        result.count = 1;
    }
    if (bank == .s0 or bank == .s1 or bank == .s7 or bank == .s8) {
        for (baseline[1..]) |point| {
            result.points[result.count] = point;
            result.count += 1;
        }
    }
    const first_node: usize = if (bank == .s8) corners else 0;
    const end_node: usize = switch (bank) {
        .s2, .s4, .s7 => corners,
        .s3, .s5, .s8 => 2 * corners,
        else => 0,
    };
    for (parents[first_node..end_node]) |node| {
        result.points[result.count] = .{
            centroid[0] + alpha * (node[0] - centroid[0]),
            centroid[1] + alpha * (node[1] - centroid[1]),
        };
        result.count += 1;
    }
    return result;
}

pub const SeedOrderTable = [16][9]u8;

pub fn prepareSeedOrder(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    solver: rasterconfig.SolverMode,
    tuning: rasterconfig.SolverTuningMultiroot,
) SeedOrderTable {
    const bank = selectSeeds(N, solver, tuning);
    var associations: [9]u8 = @splat(0);
    var depths: [4]F = undefined;
    for (0..4) |child| {
        const region = fixedChildRegion(N, child);
        depths[child] = if (tuning.seed_order != .candidate_first)
            minRegionDepth(N, coords, region)
        else
            0;
        for (bank.points[0..bank.count], associations[0..bank.count]) |seed, *mask| {
            if (regionContains(N, region, seed))
                mask.* |= @as(u8, 1) << @as(u3, @intCast(child));
        }
    }

    // Quad4 has a different seed bank and keeps its existing order.
    const valid_bounds = N != 4 and for (depths) |depth| {
        if (!std.math.isFinite(depth) or depth < 0) break false;
    } else true;
    var table: SeedOrderTable = @splat(@splat(0));
    const uses_mask = tuning.seed_order.usesCandidateMask();
    const dual = tuning.seed_bank == .dual_corners or tuning.seed_bank == .dual_corners_reversed or
        (tuning.seed_bank == null and solver == .multiroot_robust);
    const phase_size = if (N != 4 and dual) bank.count / 2 else bank.count;
    for (table[0..if (uses_mask) 16 else 1], 0..) |*row, mask| {
        var priorities: [9]F = undefined;
        var tiers: [9]bool = undefined;
        for (0..bank.count) |seed| {
            row[seed] = @intCast(seed);
            const relevant = associations[seed] & @as(u8, @intCast(mask));
            tiers[seed] = uses_mask and relevant != 0;
            const selected = if (tuning.seed_order == .candidate_depth_first and relevant != 0)
                relevant
            else
                associations[seed];
            var min_depth: F = std.math.inf(F);
            for (depths, 0..) |depth, child| {
                if (selected & (@as(u8, 1) << @as(u3, @intCast(child))) != 0)
                    min_depth = @min(min_depth, depth);
            }
            priorities[seed] = min_depth;
        }
        if (!valid_bounds) continue;
        for (1..bank.count) |ii| {
            const seed = row[ii];
            const phase_start = if (ii < phase_size) 0 else phase_size;
            var jj = ii;
            while (jj > phase_start) : (jj -= 1) {
                const prev = row[jj - 1];
                const first = if (tiers[seed] != tiers[prev])
                    tiers[seed]
                else
                    priorities[seed] < priorities[prev];
                if (!first) break;
                row[jj] = prev;
            }
            row[jj] = seed;
        }
    }
    return table;
}

fn minRegionDepth(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
) F {
    const parents = comptime geometrykernels.parentNodeCoords(N);
    var z: [N]F = undefined;
    for (parents, &z) |parent, *out| {
        const uv = mapPointToParentRegion(region, parent);
        var weights: [N]F = undefined;
        var du: [N]F = undefined;
        var dv: [N]F = undefined;
        shapefun.shapeFunc(N, uv[0], uv[1], &weights, &du, &dv);
        out.* = 0;
        for (weights, coords.z) |weight, depth| out.* += weight * depth;
    }
    const controls = bernstein.controlAxis(F, N, z);
    return @reduce(.Min, @as(@Vector(bernstein.controlCount(N), F), controls));
}

fn regionContains(comptime N: usize, region: BezierPatchRegion, seed: [2]F) bool {
    const u = region.axis_u;
    const v = region.axis_v;
    const det = u[0] * v[1] - u[1] * v[0];
    const margin = 16 * std.math.floatEps(F);
    const x = seed[0] - region.origin[0];
    const y = seed[1] - region.origin[1];
    const xi = (x * v[1] - y * v[0]) / det;
    const eta = (u[0] * y - u[1] * x) / det;
    return if (N == 6) @min(xi, eta, 1 - xi - eta) >= -margin else @max(@abs(xi), @abs(eta)) <= 1 + margin;
}

pub const PackedSeedOrder = u64;

pub fn seedAt(order: PackedSeedOrder, position: usize) usize {
    return @as(u4, @truncate(order >> @as(u6, @intCast(4 * position))));
}

pub const RefinedSeedOrder = struct {
    masks: [9]u16 = @splat(0),
    ranks: [16]u8 = @splat(16),
    count: u8,
    phase_size: u8,
    mode: rasterconfig.MultirootSeedOrder,

    pub fn order(self: *const RefinedSeedOrder, candidates: u16) PackedSeedOrder {
        const candidate_first = self.mode.usesCandidateMask();
        var packed_order: PackedSeedOrder = 0;
        var output: usize = 0;
        var phase_start: usize = 0;
        while (phase_start < self.count) : (phase_start += self.phase_size) {
            const end = @min(phase_start + self.phase_size, self.count);
            var priorities: [9]u8 = undefined;
            var untried: u16 = 0;
            for (phase_start..end) |seed| {
                const mask = self.masks[seed];
                const candidate_mask = mask & candidates;
                const relevant = if (self.mode == .candidate_depth_first and candidate_mask != 0)
                    candidate_mask
                else
                    mask;
                const rank = if (self.mode == .candidate_first) 0 else self.minimumRank(relevant);
                priorities[seed] = rank + @as(u8, if (candidate_first and candidate_mask == 0) 32 else 0);
                untried |= @as(u16, 1) << @as(u4, @intCast(seed));
            }
            while (untried != 0) {
                var pending = untried;
                var best: u4 = @intCast(@ctz(pending));
                pending &= pending - 1;
                while (pending != 0) : (pending &= pending - 1) {
                    const candidate: u4 = @intCast(@ctz(pending));
                    if (priorities[candidate] < priorities[best]) best = candidate;
                }
                untried &= ~(@as(u16, 1) << best);
                packed_order |= @as(u64, best) << @as(u6, @intCast(4 * output));
                output += 1;
            }
        }
        return packed_order;
    }

    fn minimumRank(self: *const RefinedSeedOrder, leaf_mask: u16) u8 {
        var mask = leaf_mask;
        var rank: u8 = 16;
        while (mask != 0) : (mask &= mask - 1) rank = @min(rank, self.ranks[@ctz(mask)]);
        return rank;
    }
};

pub fn prepareRefinedSeedOrder(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    solver: rasterconfig.SolverMode,
    tuning: rasterconfig.SolverTuningMultiroot,
    partition: RefinedPartition,
) RefinedSeedOrder {
    const bank = selectSeeds(N, solver, tuning);
    const dual = tuning.seed_bank == .dual_corners or tuning.seed_bank == .dual_corners_reversed or
        (tuning.seed_bank == null and solver == .multiroot_robust);
    var result: RefinedSeedOrder = .{
        .count = @intCast(bank.count),
        .phase_size = @intCast(if (N != 4 and dual) bank.count / 2 else bank.count),
        .mode = tuning.seed_order,
    };
    var depths: [16]F = @splat(std.math.inf(F));
    var valid_depths = true;
    for (0..4) |group| {
        const coarse = fixedChildRegion(N, group);
        const split = partition.split & (@as(u8, 1) << @as(u3, @intCast(group))) != 0;
        for (0..if (split) @as(usize, 4) else 1) |child| {
            const id = group * 4 + child;
            const region = if (split) refineRegion(coarse, fixedChildRegion(N, child)) else coarse;
            if (tuning.seed_order != .candidate_first) {
                depths[id] = minRegionDepth(N, coords, region);
                valid_depths = valid_depths and std.math.isFinite(depths[id]) and depths[id] >= 0;
            }
            for (bank.points[0..bank.count], result.masks[0..bank.count]) |seed, *mask| {
                if (regionContains(N, region, seed))
                    mask.* |= @as(u16, 1) << @as(u4, @intCast(id));
            }
        }
    }
    if (!valid_depths) {
        result.mode = .fixed;
        return result;
    }
    for (depths, 0..) |depth, id| {
        if (!std.math.isFinite(depth)) continue;
        var rank: u8 = 0;
        for (depths) |other| rank += @intFromBool(other < depth);
        result.ranks[id] = rank;
    }
    return result;
}

fn prepareChild(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
    parent_scale: ?@Vector(3, f64),
) struct { points: Points, injective: bool } {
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

    if (F == f64) {
        if (parent_scale) |scale| {
            const K = comptime bernstein.controlCount(N);
            const controls = elemfacing.buildControls(N, child.x, child.y, child.z);
            return .{
                .points = buildPointsFromControls(K, camera, .{
                    .x = controls.x,
                    .y = controls.y,
                    .z = controls.z,
                }),
                .injective = patchcertificate.isInjective(N, controls, scale),
            };
        }
    }
    return .{ .points = buildPointsFromClip(N, camera, child), .injective = false };
}

fn certificateParentScale(
    comptime N: usize,
    coords: rasterfrontend.ElemCoords(N),
    certificate: MultirootPatchCertificate,
) ?@Vector(3, f64) {
    @setFloatMode(.strict);
    if (F != f64 or certificate != .bernstein_solzhu) return null;
    var scale: @Vector(3, f64) = @splat(0x1p-100);
    for (0..N) |ii| {
        scale = @max(scale, @abs(@as(@Vector(3, f64), .{ coords.x[ii], coords.y[ii], coords.z[ii] })));
    }
    return scale;
}

pub fn prepareParentPreCalc(projected: Points, comptime prepare_edges: PrepareEdgesFn) HullPolyPreCalc {
    var poly = HullPolyPreCalc{ .count = projected.count };
    prepare_edges(projected.x[0..projected.count], projected.y[0..projected.count], poly.edges[0..projected.count]);
    return poly;
}

pub fn prepareParentOnTheFly(projected: Points) HullPolyOnTheFly {
    var poly = HullPolyOnTheFly{ .count = projected.count };
    @memcpy(poly.x[0..projected.count], projected.x[0..projected.count]);
    @memcpy(poly.y[0..projected.count], projected.y[0..projected.count]);
    calcEdgeTol(poly.x[0..projected.count], poly.y[0..projected.count], poly.tol_edge[0..projected.count]);
    return poly;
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
    parent_scale: ?@Vector(3, f64),
) BezierLeafPreCalc {
    const child = prepareChild(N, camera, coords, region, parent_scale);
    const projected = child.points;
    var tol_edge: [9]F = undefined;
    calcEdgeTol(
        projected.x[0..projected.count],
        projected.y[0..projected.count],
        tol_edge[0..projected.count],
    );

    var leaf = BezierLeafPreCalc{
        .injective = child.injective,
        .poly = .{ .count = projected.count },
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
    parent_scale: ?@Vector(3, f64),
) BezierLeafOnTheFly {
    const child = prepareChild(N, camera, coords, region, parent_scale);
    const projected = child.points;
    var leaf = BezierLeafOnTheFly{
        .injective = child.injective,
        .poly = .{ .count = projected.count },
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

pub const RefinedPartition = struct {
    split: u8 = 0,
    injective: u16 = 0,
};

fn refineRegion(coarse: BezierPatchRegion, fine: BezierPatchRegion) BezierPatchRegion {
    const origin = mapPointToParentRegion(coarse, fine.origin);
    const u = mapPointToParentRegion(coarse, .{ fine.origin[0] + fine.axis_u[0], fine.origin[1] + fine.axis_u[1] });
    const v = mapPointToParentRegion(coarse, .{ fine.origin[0] + fine.axis_v[0], fine.origin[1] + fine.axis_v[1] });
    return .{
        .origin = origin,
        .axis_u = .{ u[0] - origin[0], u[1] - origin[1] },
        .axis_v = .{ v[0] - origin[0], v[1] - origin[1] },
    };
}

fn prepareLeaf(
    comptime N: usize,
    comptime Leaf: type,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    region: BezierPatchRegion,
    parent_scale: ?@Vector(3, f64),
) Leaf {
    if (Leaf == BezierLeafPreCalc) return prepareBezierLeafPreCalc(N, prepare_edges, camera, coords, region, parent_scale);
    return prepareBezierLeafOnTheFly(N, camera, coords, region, parent_scale);
}

pub fn prepareRefinedPartition(
    comptime N: usize,
    comptime Leaf: type,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    tuning: rasterconfig.SolverTuningMultiroot,
    leaves: []Leaf,
    ancestors: []Leaf,
) RefinedPartition {
    const parent_scale = certificateParentScale(N, coords, tuning.patch_certificate);
    var result: RefinedPartition = .{};
    for (0..4) |coarse_id| {
        const coarse = fixedChildRegion(N, coarse_id);
        const first = coarse_id * 4;
        if (tuning.hull_mode.adaptive() or tuning.hull_mode.hierarchical()) {
            const coarse_scale = if (tuning.hull_mode.adaptive()) parent_scale else null;
            const ancestor = prepareLeaf(N, Leaf, prepare_edges, camera, coords, coarse, coarse_scale);
            if (tuning.hull_mode.adaptive() and ancestor.injective) {
                leaves[first] = ancestor;
                result.injective |= @as(u16, 1) << @as(u4, @intCast(first));
                continue;
            }
            if (tuning.hull_mode.hierarchical()) ancestors[coarse_id] = ancestor;
        }
        result.split |= @as(u8, 1) << @as(u3, @intCast(coarse_id));
        for (0..4) |fine_id| {
            const region = refineRegion(coarse, fixedChildRegion(N, fine_id));
            const leaf = prepareLeaf(N, Leaf, prepare_edges, camera, coords, region, parent_scale);
            const slot = first + fine_id;
            leaves[slot] = leaf;
            if (leaf.injective) result.injective |= @as(u16, 1) << @as(u4, @intCast(slot));
        }
    }
    return result;
}

pub fn resolveRefined(
    comptime N: usize,
    remaining: u16,
    partition: RefinedPartition,
    xi: F,
    eta: F,
    residual: F,
) u16 {
    if (remaining & partition.injective == 0) return remaining;
    // Reuse the original ownership and residual guards at each level.
    const group = @ctz(@as(u8, 15) ^ patchcertificate.resolve(N, 15, 15, xi, eta, residual));
    if (group >= 4) return remaining;
    const start: u4 = @intCast(group * 4);
    const local: u8 = @truncate((remaining >> start) & 15);
    const injective: u8 = @truncate((partition.injective >> start) & 15);
    if (local & injective == 0) return remaining;
    if (partition.split & (@as(u8, 1) << @as(u3, @intCast(group))) == 0)
        return remaining & ~(@as(u16, 1) << start);

    const region = fixedChildRegion(N, group);
    const x = xi - region.origin[0];
    const y = eta - region.origin[1];
    const u = region.axis_u;
    const v = region.axis_v;
    const det = u[0] * v[1] - u[1] * v[0];
    const leaf_xi = (x * v[1] - y * v[0]) / det;
    const leaf_eta = (u[0] * y - u[1] * x) / det;
    const kept = patchcertificate.resolve(N, local, injective, leaf_xi, leaf_eta, residual);
    return remaining & ~(@as(u16, local ^ kept) << start);
}

pub fn refinedMaskScalar(
    comptime Leaf: type,
    leaves: []const Leaf,
    ancestors: []const Leaf,
    partition: RefinedPartition,
    x: F,
    y: F,
) u16 {
    const maskFn = if (Leaf == BezierLeafPreCalc) childMaskPreCalcScalar else childMaskOnTheFlyScalar;
    var result: u16 = 0;
    for (0..4) |group| {
        const split = partition.split & (@as(u8, 1) << @as(u3, @intCast(group))) != 0;
        if (split and ancestors.len != 0 and maskFn(ancestors[group..][0..1], x, y) == 0) continue;
        const start = group * 4;
        const mask = maskFn(leaves[start..][0..if (split) 4 else 1], x, y);
        result |= @as(u16, mask) << @as(u4, @intCast(start));
    }
    return result;
}

pub fn prepareFourBezierLeavesPreCalc(
    comptime N: usize,
    comptime prepare_edges: PrepareEdgesFn,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    certificate: MultirootPatchCertificate,
    output: *[4]BezierLeafPreCalc,
) void {
    const parent_scale = certificateParentScale(N, coords, certificate);
    inline for (0..4) |ii| {
        const region = fixedChildRegion(N, ii);
        output[ii] = prepareBezierLeafPreCalc(
            N,
            prepare_edges,
            camera,
            coords,
            region,
            parent_scale,
        );
    }
}

pub fn prepareFourBezierLeavesOnTheFly(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    certificate: MultirootPatchCertificate,
    output: *[4]BezierLeafOnTheFly,
) void {
    const parent_scale = certificateParentScale(N, coords, certificate);
    inline for (0..4) |ii| {
        const region = fixedChildRegion(N, ii);
        output[ii] = prepareBezierLeafOnTheFly(
            N,
            camera,
            coords,
            region,
            parent_scale,
        );
    }
}

pub fn prepareFourBezierLeavesPreCalcScalar(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    certificate: MultirootPatchCertificate,
    output: *[4]BezierLeafPreCalc,
) void {
    prepareFourBezierLeavesPreCalc(
        N,
        prepareEdgesScalar,
        camera,
        coords,
        certificate,
        output,
    );
}

pub fn prepareFourBezierLeavesOnTheFlyScalar(
    comptime N: usize,
    camera: *const cameraprojops.CameraPrepared,
    coords: rasterfrontend.ElemCoords(N),
    certificate: MultirootPatchCertificate,
    output: *[4]BezierLeafOnTheFly,
) void {
    prepareFourBezierLeavesOnTheFly(
        N,
        camera,
        coords,
        certificate,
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

test "experimental seed bank sizes and Tri6 centroid deduplication" {
    const banks = std.enums.values(rasterconfig.MultirootSeedBank);
    const triangle_counts = [_]usize{ 4, 4, 3, 6, 4, 7, 1, 7, 7, 6, 6 };
    const quad_counts = [_]usize{ 5, 4, 4, 8, 5, 9, 1, 8, 8, 8, 8 };
    for (banks, triangle_counts, quad_counts) |bank, triangle_count, quad_count| {
        try std.testing.expectEqual(triangle_count, selectSeeds(6, .multiroot_fast, .{ .seed_bank = bank }).count);
        try std.testing.expectEqual(quad_count, selectSeeds(8, .multiroot_fast, .{ .seed_bank = bank }).count);
        try std.testing.expectEqual(quad_count, selectSeeds(9, .multiroot_fast, .{ .seed_bank = bank }).count);
    }
    try std.testing.expectEqualDeep(selectSeeds(6, .multiroot_fast, .{ .seed_bank = .s0 }), selectSeeds(6, .multiroot_fast, .{ .seed_bank = .s1 }));
    try std.testing.expectEqualDeep(selectSeeds(8, .multiroot_fast, .{ .seed_bank = .s2 }), selectSeeds(8, .multiroot_fast, .{}));
    try std.testing.expectEqualDeep(selectSeeds(8, .multiroot_fast, .{ .seed_bank = .dual_corners }), selectSeeds(8, .multiroot_robust, .{}));
    const alpha = buildconfig.config.multiroot_seed_contraction;
    try std.testing.expectEqual([2]F{ -alpha, -alpha }, selectSeeds(8, .multiroot_fast, .{}).points[0]);
    try std.testing.expectEqual([2]F{ -0.99, -0.99 }, selectSeeds(8, .multiroot_fast, .{ .seed_contraction = 0.99 }).points[0]);
    inline for (.{ 6, 8, 9 }) |N| {
        const inner_alpha, const outer_alpha = buildconfig.config.multiroot_dual_corner_contractions;
        const inner = selectSeeds(N, .multiroot_fast, .{ .seed_bank = .s2, .seed_contraction = inner_alpha });
        const outer = selectSeeds(N, .multiroot_fast, .{ .seed_bank = .s2, .seed_contraction = outer_alpha });
        const dual = selectSeeds(N, .multiroot_fast, .{ .seed_bank = .dual_corners });
        const reversed = selectSeeds(N, .multiroot_fast, .{ .seed_bank = .dual_corners_reversed });
        try std.testing.expectEqualSlices([2]F, outer.points[0..outer.count], reversed.points[0..outer.count]);
        try std.testing.expectEqualSlices([2]F, inner.points[0..inner.count], reversed.points[outer.count..reversed.count]);
        try std.testing.expectEqualSlices([2]F, inner.points[0..inner.count], dual.points[0..inner.count]);
        try std.testing.expectEqualSlices([2]F, outer.points[0..outer.count], dual.points[inner.count..dual.count]);
    }
}

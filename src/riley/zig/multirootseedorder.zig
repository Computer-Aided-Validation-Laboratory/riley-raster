// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------
const std = @import("std");
const rasterconfig = @import("rasterconfig.zig");
const F = @import("buildconfig.zig").F;

pub const canonical: u8 = 0b11_10_01_00;

pub const Child = struct {
    min_depth: F = std.math.inf(F),
    projected: [2]F = @splat(std.math.inf(F)),
};

pub const Prepared = struct {
    depth_orders: [16]u8 = @splat(canonical),
    projected: [4][2]F = undefined,
};

pub fn prepare(mode: rasterconfig.MultirootSeedOrder, children: *const [4]Child) Prepared {
    var result: Prepared = .{};
    switch (mode) {
        .s0, .s1 => {},
        .s2, .s3 => {
            var depths: [4]F = undefined;
            for (&depths, children) |*depth, child| depth.* = child.min_depth;
            const count: usize = if (mode == .s3) 16 else 1;
            for (result.depth_orders[0..count], 0..) |*order, mask| {
                order.* = rank(depths, @intCast(mask));
            }
        },
        .s4, .s5 => {
            for (&result.projected, children) |*centre, child| centre.* = child.projected;
        },
    }
    return result;
}

pub fn forRay(
    mode: rasterconfig.MultirootSeedOrder,
    data: ?*const Prepared,
    hull: u8,
    x: F,
    y: F,
) u8 {
    switch (mode) {
        .s0, .s1 => return canonical,
        .s2 => return data.?.depth_orders[0],
        .s3 => return data.?.depth_orders[hull],
        .s4, .s5 => {
            var distances: [4]F = undefined;
            for (&distances, data.?.projected) |*distance, centre| {
                const dx = x - centre[0];
                const dy = y - centre[1];
                distance.* = dx * dx + dy * dy;
            }
            return rank(distances, if (mode == .s4) hull else 0);
        },
    }
}

pub fn childAt(order: u8, attempt: usize) u2 {
    return @truncate(order >> @as(u3, @intCast(attempt * 2)));
}

fn rank(scores: [4]F, hull: u8) u8 {
    var indices: [4]u2 = .{ 0, 1, 2, 3 };
    // Stable insertion sort keeps canonical ties, including invalid scores.
    for (1..4) |ii| {
        const item = indices[ii];
        const member = hull & (@as(u8, 1) << item) != 0;
        var jj = ii;
        while (jj > 0) : (jj -= 1) {
            const prev = indices[jj - 1];
            const prev_member = hull & (@as(u8, 1) << prev) != 0;
            const before = if (member != prev_member) member else scores[item] < scores[prev];
            if (!before) break;
            indices[jj] = prev;
        }
        indices[jj] = item;
    }
    return @as(u8, indices[0]) | (@as(u8, indices[1]) << 2) |
        (@as(u8, indices[2]) << 4) | (@as(u8, indices[3]) << 6);
}

test "seed ranks are stable and retain nonmember seeds" {
    const scores = [4]F{ 4, 2, 2, std.math.inf(F) };
    const depth = rank(scores, 0);
    const hull = rank(scores, 0b1001);
    try std.testing.expectEqual([4]u2{ 1, 2, 0, 3 }, .{
        childAt(depth, 0), childAt(depth, 1), childAt(depth, 2), childAt(depth, 3),
    });
    try std.testing.expectEqual([4]u2{ 0, 3, 1, 2 }, .{
        childAt(hull, 0), childAt(hull, 1), childAt(hull, 2), childAt(hull, 3),
    });
}

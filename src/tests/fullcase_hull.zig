// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const cameramodels = @import("../riley/zig/cameramodels.zig");
const std = @import("std");
const camera = @import("../riley/zig/cameraprojops.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const rastcfg = @import("../riley/zig/rasterconfig.zig");

pub const HullStatusCase = struct {
    tag: []const u8,
    mode: rastcfg.SingleRootHullMode,
};

pub const HullPsfCase = struct {
    tag: []const u8,
    psf: cameramodels.PointSpreadFunc,
};

pub const NewtonSeedCase = struct {
    tag: []const u8,
    seed_mode: rastcfg.NewtonSeedMode,
    seed_reuse: rastcfg.NewtonSeedReuse,
};

pub const hull_status_cases = [_]HullStatusCase{
    .{ .tag = "hull_onnofallback", .mode = .on_binning_and_pre_newton },
};

pub const hull_psf_cases = [_]HullPsfCase{
    .{ .tag = "psf_none", .psf = .{ .pixel_box = .{} } },
    .{
        .tag = "psf_gauss",
        .psf = .{
            .gaussian = .{
                .sigma_px = 1.5,
                .supp_rad_px = 4.5,
                .separable = .yes,
            },
        },
    },
};

pub const newton_seed_cases = [_]NewtonSeedCase{
    .{ .tag = "seed_centroid", .seed_mode = .centroid, .seed_reuse = .off },
};

pub const pixel_num_hull = [_]u32{ 128, 128 };

pub fn formatCaseDirName(
    allocator: std.mem.Allocator,
    case_name: []const u8,
    mesh_type: gk.MeshType,
    hull_case: HullStatusCase,
    psf_case: HullPsfCase,
    seed_case: NewtonSeedCase,
) ![]const u8 {
    return std.fmt.allocPrint(
        allocator,
        "{s}_{s}_{s}_{s}_{s}",
        .{
            case_name,
            @tagName(mesh_type),
            hull_case.tag,
            psf_case.tag,
            seed_case.tag,
        },
    );
}

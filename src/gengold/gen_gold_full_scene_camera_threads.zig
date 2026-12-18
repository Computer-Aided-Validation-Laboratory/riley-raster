// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const meshtypes = @import("../riley/zig/meshtypes.zig");
const cameratypes = @import("../riley/zig/cameratypes.zig");
const std = @import("std");
const camera = @import("../riley/zig/cameraprojops.zig");
const fullfixtures = @import("../dev_support/fullfixtures.zig");
const iio = @import("../riley/zig/imageio.zig");
const mo = @import("../riley/zig/meshpipeline.zig");
const orch = @import("../dev_support/orchestration.zig");
const policy = @import("../dev_support/testpolicy.zig");
const rastcfg = @import("../riley/zig/rasterconfig.zig");
const riley = @import("../riley/zig/riley.zig");
const tcfg = @import("../dev_support/testconfig.zig");

const CameraInput = cameratypes.CameraInput;
const MeshInput = meshtypes.MeshInput;

pub fn generate(allocator: std.mem.Allocator, io: std.Io) !void {
    var config = tcfg.getRasterConfig(.gold_gen);
    config.save_strategy = .disk;
    config.render_mode = .in_order;

    const gold_dir_root = policy.goldRoot(.full_scene_camera_threads);

    var textures = try fullfixtures.FullTextures.init(allocator, io);
    defer textures.deinit(allocator);

    var prep = try fullfixtures.prepareScene3(allocator, io);
    defer prep.deinit(allocator);

    const meshes = fullfixtures.buildScene3Meshes(&prep, &textures);
    var cameras = fullfixtures.createScene3Cameras();
    for (&cameras) |*cam| {
        cam.background_value = 32767.5;
        cam.output_files = tcfg.GOLD_OUTPUT_FILES;
    }

    for (cameras, 0..) |cam_inp, cc| {
        const cam_dir_name = try std.fmt.allocPrint(
            allocator,
            "{s}/cam{d}",
            .{ gold_dir_root, cc },
        );
        defer allocator.free(cam_dir_name);

        var out_dir = try orch.openDirEnsured(io, cam_dir_name);
        out_dir.close(io);

        _ = try riley.raster(
            allocator,
            io,
            &[_]CameraInput{cam_inp},
            &meshes,
            config,
            cam_dir_name,
        );
    }
}

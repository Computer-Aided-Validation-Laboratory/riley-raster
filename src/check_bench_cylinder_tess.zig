// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const demo_common = @import("demo_common.zig");

const riley = @import("riley/zig/api.zig");
const maths = riley.maths;
const datio = riley.dataio;
const ops = riley.ops;

pub fn main(init: std.process.Init) !void {
    const outer_alloc = init.gpa;

    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const local_alloc = arena.allocator();

    const io = init.io;

    // -------------------------------------------------------------------------
    // 1. Setup paths, config, and parameters
    // -------------------------------------------------------------------------
    const data_dir = "data/FE/cylinder/cylinder_comp_out";
    const texture_path = "texture/speckle_mono.bmp";
    const out_dir_root = "./out/check_bench_cylinder";

    const config = riley.RasterConfig{
        .render_mode = .offline,
        .parallel = .{ .threads = 4 },
        .save_strategy = .disk,
        .report_perf = .bench,
        .report_console = true,
    };

    // -------------------------------------------------------------------------
    // 2. Load simulation data, first/last frames, UVs, and speckle shader
    // -------------------------------------------------------------------------
    std.debug.print("Loading cylinder simulation data from {s}...\n", .{data_dir});
    const coord_path = try std.fs.path.join(local_alloc, &.{ data_dir, "coords.csv" });
    const conn_path = try std.fs.path.join(local_alloc, &.{ data_dir, "connect.csv" });
    const field_files = &[_][]const u8{
        try std.fs.path.join(local_alloc, &.{ data_dir, "field_disp_x.csv" }),
        try std.fs.path.join(local_alloc, &.{ data_dir, "field_disp_y.csv" }),
        try std.fs.path.join(local_alloc, &.{ data_dir, "field_disp_z.csv" }),
    };

    const sim_data = try datio.loadSimData(
        local_alloc,
        io,
        coord_path,
        conn_path,
        null,
        field_files,
    );
    const disp_source = sim_data.disp orelse return error.MissingDisplacement;

    const frame_indices = try ops.selectFirstLastFrameIndices(
        local_alloc,
        disp_source.getTimeN(),
    );
    const selected_disp = try ops.selectFieldFrames(
        local_alloc,
        &disp_source,
        frame_indices,
    );

    const uv_path = try std.fs.path.join(local_alloc, &.{ data_dir, "uvs.csv" });
    const uvs = try datio.loadUVMap(local_alloc, io, uv_path);

    const texture = try datio.loadImage(
        u8,
        1,
        local_alloc,
        io,
        texture_path,
        .bmp,
    );

    const speckle_shader: riley.ShaderMonoInput = .{ .tex_u8 = .{
        .uvs = .{ .nodal = uvs.array },
        .tex = texture,
        .samp_cfg = .{
            .sample = .cubic_catmull_rom,
            .mode = .lut_lerp,
        },
        .scaling = .none,
    } };

    const mesh_input = riley.MeshInput{
        .mesh_type = .tri6,
        .coords = sim_data.coords,
        .connect = sim_data.connect,
        .disp = selected_disp,
        .shaders = .{ .mono_direct = speckle_shader },
    };

    // -------------------------------------------------------------------------
    // 3. Configure single 5 MPx camera (side-on + slight downward tilt)
    // -------------------------------------------------------------------------
    const pixels_num = [2]u32{ 2464, 2056 };
    const pixels_size = [2]maths.F{ 3.45e-6, 3.45e-6 };
    const focal_length: maths.F = 50.0e-3;
    const fov_scale_factor: maths.F = 1.05;
    const sub_sample: u32 = 2;

    const roi_pos = ops.boundsCenter(&sim_data.coords);
    const cam_rot = maths.Rotation.init(
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(-15.0),
    );
    const cam_pos = ops.posFillFrameFromRot(
        &sim_data.coords,
        pixels_num,
        pixels_size,
        focal_length,
        cam_rot,
        fov_scale_factor,
    );

    const cam_in = riley.CameraInput{
        .pixels_num = pixels_num,
        .pixels_size = pixels_size,
        .pos_world = cam_pos,
        .rot_world = cam_rot,
        .roi_cent_world = roi_pos,
        .focal_length = focal_length,
        .sub_sample = sub_sample,
        .background_value = 128.0,
        .render_format = .mono,
        .distort = .none,
    };

    // -------------------------------------------------------------------------
    // 4. Render undeformed and deformed frames to ./out/check_bench_cylinder/
    // -------------------------------------------------------------------------
    std.debug.print("Rendering cylinder frames to {s}/...\n", .{out_dir_root});
    var out_dir = try demo_common.resetOutputDir(io, out_dir_root);
    defer out_dir.close(io);

    const images = try riley.raster(
        outer_alloc,
        io,
        &.{cam_in},
        &.{mesh_input},
        config,
        out_dir_root,
    );

    if (images) |img| {
        outer_alloc.free(img.slice);
        img.deinit(outer_alloc);
    }

    std.debug.print("Done. Cylinder images saved to {s}/\n", .{out_dir_root});
}

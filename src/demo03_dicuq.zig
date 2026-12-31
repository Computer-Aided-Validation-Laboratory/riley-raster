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
const print = std.debug.print;

const riley = @import("riley/zig/api.zig");
const maths = riley.maths;
const datio = riley.dataio;
const ops = riley.ops;

const DistortCase = enum {
    none,
    paper_mild_barrel,
    brown_con,
    brown_con_ext,
};

fn buildDistort(distort_case: DistortCase) riley.DistortParams {
    return switch (distort_case) {
        .none => .none,
        .paper_mild_barrel => .{ .brown_con = riley.BrownConParams{
            .k1 = -0.03,
            .k2 = 0.0,
            .k3 = 0.0,
            .p1 = 0.0,
            .p2 = 0.0,
        } },
        .brown_con => .{ .brown_con = riley.BrownConParams{
            .k1 = -0.2,
            .k2 = 0.1,
            .k3 = 0.0,
            .p1 = 0.0001,
            .p2 = -0.0001,
        } },
        .brown_con_ext => .{ .brown_con_ext = riley.BrownConExtParams{
            .k1 = -0.2,
            .k2 = 0.1,
            .k3 = -0.01,
            .k4 = -0.04,
            .k5 = 0.18,
            .k6 = -0.02,
            .p1 = 0.0001,
            .p2 = -0.0001,
        } },
    };
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const paper = args.len > 1 and std.mem.eql(u8, args[1], "--paper");
    const smoke = paper and args.len > 2 and std.mem.eql(u8, args[2], "--smoke");
    const outer_alloc = init.gpa;

    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const local_alloc = arena.allocator();

    const io = init.io;

    // -------------------------------------------------------------------------
    // 1. Setup paths, config and parameters
    // -------------------------------------------------------------------------
    const bundled_data_dir = "data/FE/platewithhole/platehole3d_2mr_7f";
    const data_dir = if (paper)
        init.environ_map.get("RILEY_PAPER_FE_DIR") orelse bundled_data_dir
    else
        bundled_data_dir;
    const texture_path = "texture/speckle_mono.bmp";
    const out_dir_root = "./out/demo03_dicuq";

    const config = riley.RasterConfig{
        .render_mode = .offline,
        .parallel = .{ .threads = 4 },
        .save_strategy = .disk,
        .report_perf = .bench,
        .report_console = true,
    };

    // -------------------------------------------------------------------------
    // 2. Load simulation data, frames, and texture shader
    // -------------------------------------------------------------------------
    std.debug.print("Loading simulation data from {s}...\n", .{data_dir});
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

    const frame_indices = if (paper and !smoke)
        try ops.selectEvenlySpacedFrameIndices(local_alloc, disp_source.getTimeN(), disp_source.getTimeN())
    else
        try ops.selectFirstLastFrameIndices(local_alloc, disp_source.getTimeN());

    const selected_disp = try ops.selectFieldFrames(
        local_alloc,
        &disp_source,
        frame_indices,
    );

    std.debug.print("Loading UV map...\n", .{});
    const uv_path = try std.fs.path.join(local_alloc, &.{ data_dir, "uvs.csv" });
    const uvs = try datio.loadUVMap(local_alloc, io, uv_path);

    std.debug.print("Loading speckle texture...\n", .{});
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
            .mode = .direct,
        },

        .scaling = .none,
    } };

    std.debug.print("Preparing mesh input...\n", .{});
    const mesh_input = riley.MeshInput{
        .mesh_type = .quad8,
        .coords = sim_data.coords,
        .connect = sim_data.connect,
        .disp = selected_disp,
        .shaders = .{ .mono_direct = speckle_shader },
    };

    // -------------------------------------------------------------------------
    // 3. Create stereo cameras
    // -------------------------------------------------------------------------
    const pixels_num: [2]u32 = if (smoke) .{ 616, 514 } else .{ 2464, 2056 };
    const pixels_size = [2]maths.F{ 3.45e-6, 3.45e-6 };
    const focal_length: maths.F = 50.0e-3;
    const fov_scale_factor: maths.F = 0.65;
    const sub_sample: u32 = if (smoke) 1 else if (paper) 2 else 4;
    const stereo_angle_deg: maths.F = 20.0;

    std.debug.print("Setting up camera...\n", .{});
    const roi_pos = ops.boundsCenter(&sim_data.coords);
    const distort_case: DistortCase = if (paper) .paper_mild_barrel else .brown_con;
    const distort = buildDistort(distort_case);

    // Camera 0: face on
    const cam0_rot = maths.Rotation.init(
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(0.0),
    );

    const cam0_pos = ops.posFillFrameFromRot(
        &sim_data.coords,
        pixels_num,
        pixels_size,
        focal_length,
        cam0_rot,
        fov_scale_factor,
    );

    const cam0_in = riley.CameraInput{
        .pixels_num = pixels_num,
        .pixels_size = pixels_size,
        .pos_world = cam0_pos,
        .rot_world = cam0_rot,
        .roi_cent_world = roi_pos,
        .focal_length = focal_length,
        .sub_sample = sub_sample,
        .background_value = 128.0,
        .render_format = .mono,
        .distort = distort,
    };

    // Camera 1: stereo angle
    const cam1_rot = maths.Rotation.init(
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(stereo_angle_deg),
        std.math.degreesToRadians(0.0),
    );

    const cam1_pos = ops.posFillFrameFromRot(
        &sim_data.coords,
        pixels_num,
        pixels_size,
        focal_length,
        cam1_rot,
        fov_scale_factor,
    );

    var cam1_in = cam0_in;
    cam1_in.rot_world = cam1_rot;
    cam1_in.pos_world = cam1_pos;

    // -------------------------------------------------------------------------
    // 4. Configure raster engine and render
    // -------------------------------------------------------------------------
    std.debug.print("Rendering simulation to {s}/...\n", .{out_dir_root});

    var out_dir = try demo_common.resetOutputDir(io, out_dir_root);
    defer out_dir.close(io);

    const images = try riley.raster(
        outer_alloc,
        io,
        &.{ cam0_in, cam1_in },
        &.{mesh_input},
        config,
        out_dir_root,
    );

    if (images) |img| {
        outer_alloc.free(img.slice);
        img.deinit(outer_alloc);
    }

    // -------------------------------------------------------------------------
    // 5. Export stereo calibration and camera position data
    // -------------------------------------------------------------------------
    var cam0_opengl = cam0_in;
    cam0_opengl.coord_sys = .opengl;
    var cam1_opengl = cam1_in;
    cam1_opengl.coord_sys = .opengl;

    try datio.saveStereoPair(
        io,
        out_dir,
        "stereo_data_opengl.csv",
        .{ .cameras = .{ cam0_opengl, cam1_opengl } },
    );

    var cam0_opencv = cam0_in;
    cam0_opencv.coord_sys = .opencv;
    var cam1_opencv = cam1_in;
    cam1_opencv.coord_sys = .opencv;

    try datio.saveStereoPair(
        io,
        out_dir,
        "stereo_data_opencv.csv",
        .{ .cameras = .{ cam0_opencv, cam1_opencv } },
    );

    std.debug.print("Demo complete. Images saved to {s}/\n", .{out_dir_root});
}

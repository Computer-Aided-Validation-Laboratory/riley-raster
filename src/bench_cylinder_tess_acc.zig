// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");

const riley = @import("riley/zig/api.zig");
const maths = riley.maths;
const datio = riley.dataio;
const ops = riley.ops;

const DEFAULT_DATA_DIR = "data/FE/cylinder/cylinder_comp_out";
const DEFAULT_REF_DIR = "data/FE/cylinder/cylinder_comp_out";
const DEFAULT_OUT_DIR = "out/bench5_cylinder_tess/acc/tri6_ss2";
const PIXELS_NUM = [2]u32{ 2464, 2056 };
const PIXELS_SIZE = [2]maths.F{ 3.45e-6, 3.45e-6 };
const FOCAL_LENGTH: maths.F = 50.0e-3;
const FOV_SCALE_FACTOR: maths.F = 1.05;
const CAM_PITCH_DEG: maths.F = -18.0;
const NUM_NODAL_FIELDS: u8 = 7; // x_def, y_def, z_def, disp_x, disp_y, disp_z, coverage

const FieldMode = enum {
    coords_disp,
    strain,
};

const CliArgs = struct {
    data_dir: []const u8 = DEFAULT_DATA_DIR,
    ref_dir: []const u8 = DEFAULT_REF_DIR,
    out_dir: []const u8 = DEFAULT_OUT_DIR,
    mesh_type: riley.MeshType = .tri6,
    subtess_divs: ?u8 = null,
    sub_sample: u32 = 2,
    threads: u16 = 1,
    fov_scale: maths.F = FOV_SCALE_FACTOR,
    cam_pitch_deg: maths.F = CAM_PITCH_DEG,
    field_mode: FieldMode = .coords_disp,
};

fn parseMeshType(value: []const u8) !riley.MeshType {
    if (std.mem.eql(u8, value, "tri6")) return .tri6;
    if (std.mem.eql(u8, value, "tri3")) return .tri3;
    if (std.mem.eql(u8, value, "quad4")) return .quad4;
    if (std.mem.eql(u8, value, "quad8")) return .quad8;
    if (std.mem.eql(u8, value, "quad9")) return .quad9;
    return error.InvalidMeshType;
}

fn parseArgs(args: []const []const u8) !CliArgs {
    var parsed = CliArgs{};
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const arg = args[idx];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print(
                "Usage: bench_cylinder_tess_acc [--data-dir PATH] [--ref-dir PATH] " ++
                    "[--out-dir PATH] [--mesh-type tri6|tri3] [--sub-sample N] [--threads N]\n",
                .{},
            );
            std.process.exit(0);
        } else if (std.mem.eql(u8, arg, "--data-dir")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.data_dir = args[idx];
        } else if (std.mem.eql(u8, arg, "--ref-dir")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.ref_dir = args[idx];
        } else if (std.mem.eql(u8, arg, "--out-dir")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.out_dir = args[idx];
        } else if (std.mem.eql(u8, arg, "--mesh-type")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.mesh_type = try parseMeshType(args[idx]);
        } else if (std.mem.eql(u8, arg, "--subtess-divs")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.subtess_divs = try std.fmt.parseInt(u8, args[idx], 10);
        } else if (std.mem.eql(u8, arg, "--sub-sample")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.sub_sample = try std.fmt.parseInt(u32, args[idx], 10);
        } else if (std.mem.eql(u8, arg, "--threads")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.threads = try std.fmt.parseInt(u16, args[idx], 10);
        } else if (std.mem.eql(u8, arg, "--fov-scale")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.fov_scale = try std.fmt.parseFloat(maths.F, args[idx]);
        } else if (std.mem.eql(u8, arg, "--cam-pitch-deg")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.cam_pitch_deg = try std.fmt.parseFloat(maths.F, args[idx]);
        } else if (std.mem.eql(u8, arg, "--field-mode")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            if (std.mem.eql(u8, args[idx], "coords_disp")) {
                parsed.field_mode = .coords_disp;
            } else if (std.mem.eql(u8, args[idx], "strain")) {
                parsed.field_mode = .strain;
            } else {
                return error.InvalidFieldMode;
            }
        } else {
            std.debug.print("Unknown argument: {s}\n", .{arg});
            return error.UnknownArgument;
        }
    }
    if (parsed.sub_sample == 0) return error.InvalidSubSample;
    if (parsed.threads == 0) return error.InvalidThreads;
    return parsed;
}

pub fn main(init: std.process.Init) !void {
    const outer_alloc = init.gpa;
    const args_slice = try init.minimal.args.toSlice(init.arena.allocator());
    const cli = try parseArgs(args_slice);

    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const local_alloc = arena.allocator();

    const io = init.io;

    // 1. Load reference tri6 coords to guarantee identical camera extrinsics across tessellations.
    const ref_coord_path = try std.fs.path.join(local_alloc, &.{ cli.ref_dir, "coords.csv" });
    const ref_conn_path = try std.fs.path.join(local_alloc, &.{ cli.ref_dir, "connect.csv" });
    const ref_sim = try datio.loadSimData(local_alloc, io, ref_coord_path, ref_conn_path, null, null);
    const ref_coords = ref_sim.coords;

    // 2. Load mesh coordinates, connectivity, and displacements (first & last frames only).
    const coord_path = try std.fs.path.join(local_alloc, &.{ cli.data_dir, "coords.csv" });
    const conn_path = try std.fs.path.join(local_alloc, &.{ cli.data_dir, "connect.csv" });
    const field_files = &[_][]const u8{
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_x.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_y.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_z.csv" }),
    };

    const strain_files = &[_][]const u8{
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_strain_xx.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_strain_yy.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_strain_xy.csv" }),
    };

    const sim_data = try datio.loadSimData(
        local_alloc,
        io,
        coord_path,
        conn_path,
        if (cli.field_mode == .strain) strain_files else null,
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

    const num_frames = selected_disp.getTimeN();
    const num_nodes = sim_data.coords.mat.rows_num;
    const num_elems = sim_data.connect.table.rows_num;

    const num_nodal_fields: u8 = switch (cli.field_mode) {
        .coords_disp => NUM_NODAL_FIELDS,
        .strain => 4, // strain_xx, strain_yy, strain_xy, coverage
    };

    var nodal_field = try riley.Field.initAlloc(
        local_alloc,
        num_frames,
        num_nodes,
        num_nodal_fields,
    );
    switch (cli.field_mode) {
        .coords_disp => {
            for (0..num_frames) |t| {
                for (0..num_nodes) |n| {
                    const x0 = sim_data.coords.x(n);
                    const y0 = sim_data.coords.y(n);
                    const z0 = sim_data.coords.z(n);
                    const ux = selected_disp.array.get(&.{ t, n, 0 });
                    const uy = selected_disp.array.get(&.{ t, n, 1 });
                    const uz = selected_disp.array.get(&.{ t, n, 2 });

                    nodal_field.array.set(&.{ t, n, 0 }, x0 + ux);
                    nodal_field.array.set(&.{ t, n, 1 }, y0 + uy);
                    nodal_field.array.set(&.{ t, n, 2 }, z0 + uz);
                    nodal_field.array.set(&.{ t, n, 3 }, ux);
                    nodal_field.array.set(&.{ t, n, 4 }, uy);
                    nodal_field.array.set(&.{ t, n, 5 }, uz);
                    nodal_field.array.set(&.{ t, n, 6 }, 1.0);
                }
            }
        },
        .strain => {
            const strain_source = sim_data.field orelse return error.MissingStrainFields;
            const selected_strain = try ops.selectFieldFrames(
                local_alloc,
                &strain_source,
                frame_indices,
            );
            for (0..num_frames) |t| {
                for (0..num_nodes) |n| {
                    nodal_field.array.set(&.{ t, n, 0 }, selected_strain.array.get(&.{ t, n, 0 }));
                    nodal_field.array.set(&.{ t, n, 1 }, selected_strain.array.get(&.{ t, n, 1 }));
                    nodal_field.array.set(&.{ t, n, 2 }, selected_strain.array.get(&.{ t, n, 2 }));
                    nodal_field.array.set(&.{ t, n, 3 }, 1.0);
                }
            }
        },
    }

    const pipe_source: riley.PipeSourceInput = .{
        .nodal = .{
            .field = nodal_field,
            .scaling = .none,
        },
    };
    const stages = [_]riley.ShaderPipeStageInput{ops.stageSource(pipe_source)};
    const pipe: riley.ShaderPipeInput = .{
        .stages = &stages,
        .resolver = ops.resolverIdentity(num_nodal_fields),
    };

    const mesh_input = riley.MeshInput{
        .mesh_type = cli.mesh_type,
        .subtess_divs = cli.subtess_divs,
        .coords = sim_data.coords,
        .connect = sim_data.connect,
        .disp = selected_disp,
        .shaders = .{ .multifield_pipe = pipe },
    };

    // 4. Configure camera identically to check_bench_cylinder_tess using reference tri6 bounds.
    const roi_pos = ops.boundsCenter(&ref_coords);
    const cam_rot = maths.Rotation.init(
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(0.0),
        std.math.degreesToRadians(cli.cam_pitch_deg),
    );
    const cam_pos = ops.posFillFrameFromRot(
        &ref_coords,
        PIXELS_NUM,
        PIXELS_SIZE,
        FOCAL_LENGTH,
        cam_rot,
        cli.fov_scale,
    );

    const dx = cam_pos.vec[0] - roi_pos.vec[0];
    const dy = cam_pos.vec[1] - roi_pos.vec[1];
    const dz = cam_pos.vec[2] - roi_pos.vec[2];
    const cam_dist_m = @sqrt(dx * dx + dy * dy + dz * dz);

    const cam_in = riley.CameraInput{
        .render_format = .{ .multifield = num_nodal_fields },
        .pixels_num = PIXELS_NUM,
        .pixels_size = PIXELS_SIZE,
        .pos_world = cam_pos,
        .rot_world = cam_rot,
        .roi_cent_world = roi_pos,
        .focal_length = FOCAL_LENGTH,
        .sub_sample = cli.sub_sample,
        .background_value = 0.0,
    };
    const pixel_scale_m_per_px = ops.calcPixelResolution(cam_in, roi_pos);

    const config = riley.RasterConfig{
        .render_mode = .offline,
        .parallel = .{ .threads = cli.threads },
        .save_strategy = .memory,
        .report_perf = .off,
        .report_console = false,
    };

    var images = (try riley.raster(
        outer_alloc,
        io,
        &.{cam_in},
        &.{mesh_input},
        config,
        null,
    )) orelse return error.MissingRasterOutput;
    defer {
        outer_alloc.free(images.slice);
        images.deinit(outer_alloc);
    }

    // 5. Write raw float64 frames [num_fields, height, width] and metadata JSON.
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, cli.out_dir);
    var out_dir = try cwd.openDir(io, cli.out_dir, .{});
    defer out_dir.close(io);

    const frame_stride = @as(usize, num_nodal_fields) * @as(usize, PIXELS_NUM[1]) * @as(usize, PIXELS_NUM[0]);
    for (0..num_frames) |t| {
        var name_buf: [64]u8 = undefined;
        const fname = try std.fmt.bufPrint(&name_buf, "frame{d}_fields.f64", .{t});
        var f = try out_dir.createFile(io, fname, .{});
        defer f.close(io);
        const start = t * frame_stride;
        const frame_slice = images.slice[start .. start + frame_stride];
        try f.writeStreamingAll(io, std.mem.sliceAsBytes(frame_slice));
    }

    var meta_file = try out_dir.createFile(io, "meta.json", .{});
    defer meta_file.close(io);
    var write_buf: [4096]u8 = undefined;
    var buffered = meta_file.writer(io, &write_buf);
    const w = &buffered.interface;
    const eff_elems: usize = if (cli.subtess_divs) |d| blk: {
        const d_usize: usize = d;
        const mult: usize = if (cli.mesh_type == .tri6) d_usize * d_usize else 2 * d_usize * d_usize;
        break :blk num_elems * mult;
    } else num_elems;
    const field_names_json: []const u8 = switch (cli.field_mode) {
        .coords_disp => "[\"x_def\", \"y_def\", \"z_def\", \"disp_x\", \"disp_y\", \"disp_z\", \"coverage\"]",
        .strain => "[\"strain_xx\", \"strain_yy\", \"strain_xy\", \"coverage\"]",
    };

    try w.print(
        "{{\n" ++
            "  \"mesh_type\": \"{s}\",\n" ++
            "  \"subtess_divs\": {d},\n" ++
            "  \"num_nodes\": {d},\n" ++
            "  \"num_elems\": {d},\n" ++
            "  \"eff_elems\": {d},\n" ++
            "  \"num_frames\": {d},\n" ++
            "  \"sub_sample\": {d},\n" ++
            "  \"width\": {d},\n" ++
            "  \"height\": {d},\n" ++
            "  \"num_fields\": {d},\n" ++
            "  \"field_names\": {s},\n" ++
            "  \"cam_pos_m\": [{e:.12}, {e:.12}, {e:.12}],\n" ++
            "  \"roi_pos_m\": [{e:.12}, {e:.12}, {e:.12}],\n" ++
            "  \"cam_dist_m\": {e:.12},\n" ++
            "  \"focal_length_m\": {e:.12},\n" ++
            "  \"pixel_size_m\": {e:.12},\n" ++
            "  \"pixel_scale_m_per_px\": {e:.12}\n" ++
            "}}\n",
        .{
            @tagName(cli.mesh_type),
            cli.subtess_divs orelse 0,
            num_nodes,
            num_elems,
            eff_elems,
            num_frames,
            cli.sub_sample,
            PIXELS_NUM[0],
            PIXELS_NUM[1],
            num_nodal_fields,
            field_names_json,
            cam_pos.vec[0],
            cam_pos.vec[1],
            cam_pos.vec[2],
            roi_pos.vec[0],
            roi_pos.vec[1],
            roi_pos.vec[2],
            cam_dist_m,
            FOCAL_LENGTH,
            PIXELS_SIZE[0],
            pixel_scale_m_per_px,
        },
    );
    try buffered.flush();
}

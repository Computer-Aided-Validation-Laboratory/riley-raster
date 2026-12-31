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
const riley_core = @import("riley/zig/riley.zig");
const report = @import("riley/zig/report.zig");
const maths = riley.maths;
const datio = riley.dataio;
const ops = riley.ops;

const DEFAULT_DATA_DIR = "data/FE/cylinder/cylinder_comp_out";
const DEFAULT_REF_DIR = "data/FE/cylinder/cylinder_comp_out";
const DEFAULT_TEX_PATH = "texture/speckle_mono.bmp";
const DEFAULT_OUT_DIR = "out/bench5_cylinder_tess/rend/tri6_ss2";
const PIXELS_NUM = [2]u32{ 2464, 2056 };
const PIXELS_SIZE = [2]maths.F{ 3.45e-6, 3.45e-6 };
const FOCAL_LENGTH: maths.F = 50.0e-3;
const FOV_SCALE_FACTOR: maths.F = 1.05;
const CAM_PITCH_DEG: maths.F = -18.0;

const CliArgs = struct {
    data_dir: []const u8 = DEFAULT_DATA_DIR,
    ref_dir: []const u8 = DEFAULT_REF_DIR,
    texture_path: []const u8 = DEFAULT_TEX_PATH,
    out_dir: []const u8 = DEFAULT_OUT_DIR,
    mesh_type: riley.MeshType = .tri6,
    subtess_divs: ?u8 = null,
    sub_sample: u32 = 2,
    threads: u16 = 1,
    warmup: usize = 1,
    reps: usize = 5,
    save_images: bool = false,
    fov_scale: maths.F = FOV_SCALE_FACTOR,
    cam_pitch_deg: maths.F = CAM_PITCH_DEG,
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
                "Usage: bench_cylinder_tess_rend [--data-dir PATH] [--ref-dir PATH] " ++
                    "[--texture-path PATH] [--out-dir PATH] [--mesh-type tri6|tri3|quad4|quad8|quad9] " ++
                    "[--subtess-divs N] [--sub-sample N] [--threads N] [--warmup N] [--reps N] [--save-images]\n",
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
        } else if (std.mem.eql(u8, arg, "--texture-path")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.texture_path = args[idx];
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
        } else if (std.mem.eql(u8, arg, "--warmup")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.warmup = try std.fmt.parseInt(usize, args[idx], 10);
        } else if (std.mem.eql(u8, arg, "--reps")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.reps = try std.fmt.parseInt(usize, args[idx], 10);
        } else if (std.mem.eql(u8, arg, "--save-images")) {
            parsed.save_images = true;
        } else if (std.mem.eql(u8, arg, "--fov-scale")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.fov_scale = try std.fmt.parseFloat(maths.F, args[idx]);
        } else if (std.mem.eql(u8, arg, "--cam-pitch-deg")) {
            idx += 1;
            if (idx >= args.len) return error.MissingArgValue;
            parsed.cam_pitch_deg = try std.fmt.parseFloat(maths.F, args[idx]);
        } else {
            std.debug.print("Unknown argument: {s}\n", .{arg});
            return error.UnknownArgument;
        }
    }
    if (parsed.sub_sample == 0) return error.InvalidSubSample;
    if (parsed.threads == 0) return error.InvalidThreads;
    if (parsed.reps == 0) return error.InvalidReps;
    return parsed;
}

fn medianOf(alloc: std.mem.Allocator, vals: []const f64) !f64 {
    const sorted = try alloc.dupe(f64, vals);
    std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
    return if (sorted.len % 2 == 1)
        sorted[sorted.len / 2]
    else
        0.5 * (sorted[sorted.len / 2 - 1] + sorted[sorted.len / 2]);
}

pub fn main(init: std.process.Init) !void {
    const outer_alloc = init.gpa;
    const args_slice = try init.minimal.args.toSlice(init.arena.allocator());
    const cli = try parseArgs(args_slice);

    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const local_alloc = arena.allocator();

    const io = init.io;

    // 1. Load reference tri6 coords so all tessellations share identical camera extrinsics.
    const ref_coord_path = try std.fs.path.join(local_alloc, &.{ cli.ref_dir, "coords.csv" });
    const ref_conn_path = try std.fs.path.join(local_alloc, &.{ cli.ref_dir, "connect.csv" });
    const ref_sim = try datio.loadSimData(local_alloc, io, ref_coord_path, ref_conn_path, null, null);
    const ref_coords = ref_sim.coords;

    // 2. Load cylinder mesh, first & last displacement frames, UVs, and speckle texture.
    const coord_path = try std.fs.path.join(local_alloc, &.{ cli.data_dir, "coords.csv" });
    const conn_path = try std.fs.path.join(local_alloc, &.{ cli.data_dir, "connect.csv" });
    const field_files = &[_][]const u8{
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_x.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_y.csv" }),
        try std.fs.path.join(local_alloc, &.{ cli.data_dir, "field_disp_z.csv" }),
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

    const uv_path = try std.fs.path.join(local_alloc, &.{ cli.data_dir, "uvs.csv" });
    const uvs = try datio.loadUVMap(local_alloc, io, uv_path);

    const texture = try datio.loadImage(
        u8,
        1,
        local_alloc,
        io,
        cli.texture_path,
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

    const mesh_input = riley.MeshInput{
        .mesh_type = cli.mesh_type,
        .subtess_divs = cli.subtess_divs,
        .coords = sim_data.coords,
        .connect = sim_data.connect,
        .disp = selected_disp,
        .shaders = .{ .mono_direct = speckle_shader },
    };

    // 3. Configure camera identically to check_bench_cylinder_tess using reference tri6 bounds.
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

    const cam_in = riley.CameraInput{
        .pixels_num = PIXELS_NUM,
        .pixels_size = PIXELS_SIZE,
        .pos_world = cam_pos,
        .rot_world = cam_rot,
        .roi_cent_world = roi_pos,
        .focal_length = FOCAL_LENGTH,
        .sub_sample = cli.sub_sample,
        .background_value = 0.5 * @as(maths.F, std.math.maxInt(u8)),
    };

    const timed_config = riley.RasterConfig{
        .render_mode = .offline,
        .parallel = .{ .threads = cli.threads },
        .save_strategy = .memory,
        .report_perf = .bench,
        .report_console = false,
    };

    // 4. Warmup passes (untimed).
    for (0..cli.warmup) |_| {
        const imgs = try riley_core.rasterAdvanced(
            outer_alloc,
            io,
            &.{cam_in},
            &.{mesh_input},
            timed_config,
            null,
            .{},
        );
        if (imgs) |img| {
            outer_alloc.free(img.slice);
            img.deinit(outer_alloc);
        }
    }

    // 5. Timed end-to-end render passes capturing subtess, setup, dispatch, and total times.
    const rep_total_ms = try local_alloc.alloc(f64, cli.reps);
    const rep_subtess_ms = try local_alloc.alloc(f64, cli.reps);
    const rep_setup_ms = try local_alloc.alloc(f64, cli.reps);
    const rep_dispatch_ms = try local_alloc.alloc(f64, cli.reps);

    for (0..cli.reps) |r| {
        var e2e = report.EndToEndTimes{};
        const imgs = try riley_core.rasterAdvanced(
            outer_alloc,
            io,
            &.{cam_in},
            &.{mesh_input},
            timed_config,
            null,
            .{ .end_to_end_capture = &e2e },
        );
        if (imgs) |img| {
            outer_alloc.free(img.slice);
            img.deinit(outer_alloc);
        }
        rep_subtess_ms[r] = e2e.subtess_time * 1.0e-6;
        rep_setup_ms[r] = e2e.setup_time * 1.0e-6;
        rep_dispatch_ms[r] = e2e.dispatch_time * 1.0e-6;
        rep_total_ms[r] = e2e.total_time * 1.0e-6;
    }

    // Optional visual verification pass saving BMPs to disk.
    if (cli.save_images) {
        const save_config = riley.RasterConfig{
            .render_mode = .offline,
            .parallel = .{ .threads = cli.threads },
            .save_strategy = .disk,
            .report_perf = .off,
            .report_console = false,
        };
        const imgs = try riley.raster(
            outer_alloc,
            io,
            &.{cam_in},
            &.{mesh_input},
            save_config,
            cli.out_dir,
        );
        if (imgs) |img| {
            outer_alloc.free(img.slice);
            img.deinit(outer_alloc);
        }
    }

    // 6. Compute summary statistics and write timing.json.
    const median_total_ms = try medianOf(local_alloc, rep_total_ms);
    const median_subtess_ms = try medianOf(local_alloc, rep_subtess_ms);
    const median_setup_ms = try medianOf(local_alloc, rep_setup_ms);
    const median_dispatch_ms = try medianOf(local_alloc, rep_dispatch_ms);

    const sorted_total = try local_alloc.dupe(f64, rep_total_ms);
    std.mem.sort(f64, sorted_total, {}, std.sort.asc(f64));

    var sum: f64 = 0.0;
    for (rep_total_ms) |v| sum += v;
    const mean_total_ms = sum / @as(f64, @floatFromInt(rep_total_ms.len));

    var var_sum: f64 = 0.0;
    for (rep_total_ms) |v| {
        const d = v - mean_total_ms;
        var_sum += d * d;
    }
    const std_total_ms = if (rep_total_ms.len > 1)
        @sqrt(var_sum / @as(f64, @floatFromInt(rep_total_ms.len - 1)))
    else
        0.0;

    const num_frames = selected_disp.getTimeN();
    const num_frames_f: f64 = @floatFromInt(num_frames);
    const total_mpx = @as(f64, @floatFromInt(PIXELS_NUM[0])) *
        @as(f64, @floatFromInt(PIXELS_NUM[1])) * 1.0e-6;
    const median_frame_ms = median_total_ms / num_frames_f;
    const mean_frame_ms = mean_total_ms / num_frames_f;
    const median_dispatch_frame_ms = median_dispatch_ms / num_frames_f;
    const median_mpx_per_s = total_mpx / (median_frame_ms * 1.0e-3);
    const subtess_pct = if (median_total_ms > 0.0)
        100.0 * median_subtess_ms / median_total_ms
    else
        0.0;

    const num_elems = sim_data.connect.table.rows_num;
    const eff_elems: usize = if (cli.subtess_divs) |d| blk: {
        const d_usize: usize = d;
        const mult: usize = if (cli.mesh_type == .tri6) d_usize * d_usize else 2 * d_usize * d_usize;
        break :blk num_elems * mult;
    } else num_elems;

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, cli.out_dir);
    var out_dir = try cwd.openDir(io, cli.out_dir, .{});
    defer out_dir.close(io);

    var out_file = try out_dir.createFile(io, "timing.json", .{});
    defer out_file.close(io);
    var write_buf: [4096]u8 = undefined;
    var buffered = out_file.writer(io, &write_buf);
    const w = &buffered.interface;

    try w.print(
        "{{\n" ++
            "  \"mesh_type\": \"{s}\",\n" ++
            "  \"subtess_divs\": {d},\n" ++
            "  \"num_nodes\": {d},\n" ++
            "  \"num_elems\": {d},\n" ++
            "  \"eff_elems\": {d},\n" ++
            "  \"num_frames\": {d},\n" ++
            "  \"sub_sample\": {d},\n" ++
            "  \"threads\": {d},\n" ++
            "  \"warmup\": {d},\n" ++
            "  \"reps\": {d},\n" ++
            "  \"width\": {d},\n" ++
            "  \"height\": {d},\n" ++
            "  \"shader\": \"mono_direct_cubic_catmull_rom\",\n" ++
            "  \"median_subtess_ms\": {d:.6},\n" ++
            "  \"median_setup_ms\": {d:.6},\n" ++
            "  \"median_dispatch_ms\": {d:.6},\n" ++
            "  \"median_total_ms\": {d:.6},\n" ++
            "  \"mean_total_ms\": {d:.6},\n" ++
            "  \"std_total_ms\": {d:.6},\n" ++
            "  \"min_total_ms\": {d:.6},\n" ++
            "  \"max_total_ms\": {d:.6},\n" ++
            "  \"median_frame_ms\": {d:.6},\n" ++
            "  \"mean_frame_ms\": {d:.6},\n" ++
            "  \"median_dispatch_frame_ms\": {d:.6},\n" ++
            "  \"median_mpx_per_s\": {d:.6},\n" ++
            "  \"subtess_pct_of_total\": {d:.6},\n" ++
            "  \"rep_total_ms\": [",
        .{
            @tagName(cli.mesh_type),
            cli.subtess_divs orelse 0,
            sim_data.coords.mat.rows_num,
            num_elems,
            eff_elems,
            num_frames,
            cli.sub_sample,
            cli.threads,
            cli.warmup,
            cli.reps,
            PIXELS_NUM[0],
            PIXELS_NUM[1],
            median_subtess_ms,
            median_setup_ms,
            median_dispatch_ms,
            median_total_ms,
            mean_total_ms,
            std_total_ms,
            sorted_total[0],
            sorted_total[sorted_total.len - 1],
            median_frame_ms,
            mean_frame_ms,
            median_dispatch_frame_ms,
            median_mpx_per_s,
            subtess_pct,
        },
    );
    for (rep_total_ms, 0..) |v, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("{d:.6}", .{v});
    }
    try w.writeAll("]\n}\n");
    try buffered.flush();
}

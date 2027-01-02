// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const meshtypes = @import("../riley/zig/meshtypes.zig");
const std = @import("std");
const luca = @import("luca");
const lm = @import("luca").lagomath;
const riley = @import("../riley/zig/riley.zig");
const mo = @import("../riley/zig/meshpipeline.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const DistortParams = luca.DistortParams;
const report = @import("../riley/zig/report.zig");
const rastcfg = @import("../riley/zig/rasterconfig.zig");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const F = buildconfig.F;
const scalingpolicy = @import("../riley/zig/scalingpolicy.zig");
const tcfg = @import("testconfig.zig");
const Timestamp = std.Io.Clock.Timestamp;
const orch = @import("orchestration.zig");

pub const CalculatedMetrics = struct {
    raster_tpx_mpx_s: F,
    frame_tpx_mpx_s: F,
    e2e_tpx_mpx_s: F,
    msubpx_sec: F,
    mshades_sec: F,
    msubshades_sec: F,
    melems_sec: F,
    mnodes_sec: F,
    mops_sec: F,
};

pub const BenchResult = struct {
    e2e_ms: F,
    setup_ms: F = 0.0,
    geom_ms: F,
    raster_ms: F,
    cam_ms: F,
    resolve_ms: F,
    fps: F,
    total_elems: usize,
    vis_elems: usize,
    total_px: u64,
    shaded_px: u64,
    metrics: CalculatedMetrics,
    pipeline_times: report.FrameTimes,
    image: ?lm.NDArray(F) = null,

    pub fn deinit(self: *BenchResult, allocator: std.mem.Allocator) void {
        if (self.image) |img| {
            allocator.free(img.slice);
            img.deinit(allocator);
        }
    }
};

pub fn calcOutputChannels(shader_type: ShaderType) u8 {
    return switch (shader_type) {
        .nodal_rgb, .tex8_rgb, .func_rgb => 3,
        else => 1,
    };
}

pub const BenchStats = struct {
    name: []const u8,
    mesh_type: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,

    total_elems: MedianMAD,
    vis_elems: MedianMAD,
    total_px: MedianMAD,
    shaded_px: MedianMAD,
    e2e: MedianMAD,
    geom: MedianMAD,
    raster: MedianMAD,
    cam_invert: MedianMAD,
    elem_loop: MedianMAD,
    scratch_resolve: MedianMAD,
    save: MedianMAD,
    frame: MedianMAD,
    geom_tpx: MedianMAD,
    raster_tpx: MedianMAD,
    frame_tpx: MedianMAD,
    e2e_tpx: MedianMAD,
    msubpx: MedianMAD,
    mshades: MedianMAD,
    msubshades: MedianMAD,
    melems: MedianMAD,
    mnodes: MedianMAD,
    mops: MedianMAD,

    geom_prep: MedianMAD,
    tile_overlap: MedianMAD,
    raster_loop: MedianMAD,
    save_frame: MedianMAD,
    setup_frame_buff: MedianMAD,
    prepare_frame_context: MedianMAD,
    geom_coord_ops: MedianMAD,
    geom_cull_ops: MedianMAD,
    geom_prep_hulls_shaders: MedianMAD,
    geom_remap_inds: MedianMAD,
};

pub const MedianMAD = struct {
    median: F,
    mad: F,
    min: F,
    max: F,
};

pub fn calcMetrics(
    etype: luca.MeshType,
    pixel_num: [2]u32,
    sub_samp: u32,
    e2e_ms: F,
    frame_times: report.FrameTimes,
    bench_log: report.BenchLog,
) CalculatedMetrics {
    const raster_sec = report.rasterStageTime(frame_times) / 1e9;
    const geom_tiling_sec = (frame_times.geometry_prep + frame_times.tile_overlap) / 1e9;
    const active_sec = frame_times.active_time / 1e9;

    const nodes_per_elem = @as(F, @floatFromInt(etype.getNodesNum()));
    const pixels_x = @as(F, @floatFromInt(pixel_num[0]));
    const pixels_y = @as(F, @floatFromInt(pixel_num[1]));
    const sub_samp_f = @as(F, @floatFromInt(sub_samp));

    const total_px = pixels_x * pixels_y;
    const total_subpx = total_px * sub_samp_f * sub_samp_f;

    // 1. MPx/s
    const raster_tpx_mpx_s = if (raster_sec > 0)
        (total_px / (raster_sec * 1e6))
    else
        0;

    const frame_tpx_mpx_s = if (active_sec > 0)
        (total_px / (active_sec * 1e6))
    else
        0;

    const e2e_tpx_mpx_s = if (e2e_ms > 0.0)
        total_px / ((e2e_ms / 1e3) * 1e6)
    else
        0;

    // 2. MsubPx/s
    const msubpx_sec = if (raster_sec > 0) (total_subpx / (raster_sec * 1e6)) else 0;

    // 3. MShades/s (Approximated)
    const shaded_subpx = @as(F, @floatFromInt(bench_log.total_shaded_px));
    const est_shaded_px = shaded_subpx / (sub_samp_f * sub_samp_f);
    const mshades_sec = if (raster_sec > 0) (est_shaded_px / (raster_sec * 1e6)) else 0;

    // 4. MsubShades/s
    const msubshades_sec = if (raster_sec > 0) (shaded_subpx / (raster_sec * 1e6)) else 0;

    // 5. MElems/s
    const total_elems = @as(F, @floatFromInt(bench_log.total_elems));
    const melems_sec = if (geom_tiling_sec > 0)
        (total_elems / (geom_tiling_sec * 1e6))
    else
        0;

    // 6. MNodes/s
    const mnodes_sec = if (geom_tiling_sec > 0)
        (total_elems * nodes_per_elem / (geom_tiling_sec * 1e6))
    else
        0;

    // 7. MOps/s
    const mops_sec = if (active_sec > 0)
        (nodes_per_elem * total_subpx / (active_sec * 1e6))
    else
        0;

    return .{
        .raster_tpx_mpx_s = raster_tpx_mpx_s,
        .frame_tpx_mpx_s = frame_tpx_mpx_s,
        .e2e_tpx_mpx_s = e2e_tpx_mpx_s,
        .msubpx_sec = msubpx_sec,
        .mshades_sec = mshades_sec,
        .msubshades_sec = msubshades_sec,
        .melems_sec = melems_sec,
        .mnodes_sec = mnodes_sec,
        .mops_sec = mops_sec,
    };
}

pub fn calcMedianMAD(outer_alloc: std.mem.Allocator, data: []F) !MedianMAD {
    if (data.len == 0) {
        return .{
            .median = 0,
            .mad = 0,
            .min = 0,
            .max = 0,
        };
    }
    const data_copy = try outer_alloc.dupe(F, data);
    defer outer_alloc.free(data_copy);
    std.mem.sort(F, data_copy, {}, std.sort.asc(F));

    const mid = data_copy.len / 2;
    const median = if (data_copy.len % 2 == 0)
        (data_copy[mid - 1] + data_copy[mid]) / 2.0
    else
        data_copy[mid];

    var abs_devs = try outer_alloc.alloc(F, data_copy.len);
    defer outer_alloc.free(abs_devs);
    for (data_copy, 0..) |val, ii| {
        abs_devs[ii] = @abs(val - median);
    }
    std.mem.sort(F, abs_devs, {}, std.sort.asc(F));
    const mad = if (abs_devs.len % 2 == 0)
        (abs_devs[mid - 1] + abs_devs[mid]) / 2.0
    else
        abs_devs[mid];

    return .{
        .median = median,
        .mad = mad,
        .min = data_copy[0],
        .max = data_copy[data_copy.len - 1],
    };
}

pub fn getCPUModel(outer_alloc: std.mem.Allocator) []const u8 {
    return outer_alloc.dupe(u8, "BenchCPU") catch "BenchCPU";
}

pub fn getDateString() ![]const u8 {
    return "17-03-2026";
}

pub fn calcActualTileSize(
    config: rastcfg.RasterConfig,
    pixel_num: [2]u32,
    sub_sample: u32,
    halo_px: u16,
) u16 {
    return scalingpolicy.tileSize(
        config.advanced.raster.tile_size_override,
        config.advanced.raster.tile_size_min,
        config.advanced.raster.tile_size_max,
        pixel_num,
        sub_sample,
        halo_px,
    );
}

fn calcActiveThreadsTotal(
    render_group_workers: []const u16,
) u32 {
    var total: u32 = 0;
    for (render_group_workers) |workers| {
        total += workers;
    }
    return total;
}

fn calcActiveThreadsRaster(
    render_group_workers: []const u16,
    max_raster_workers_per_job: u16,
) u32 {
    var total: u32 = 0;
    const per_job_cap = @max(@as(u16, 1), max_raster_workers_per_job);
    for (render_group_workers) |workers| {
        total += @min(workers, per_job_cap);
    }
    return total;
}

fn calcActiveThreadsGeomSpread(
    render_group_workers: []const u16,
    max_geom_jobs_in_flight_per_group: u16,
    max_geom_workers_per_job: u16,
) u32 {
    var total: u32 = 0;
    const jobs_cap = @max(@as(u16, 1), max_geom_jobs_in_flight_per_group);
    const workers_cap = @max(@as(u16, 1), max_geom_workers_per_job);
    for (render_group_workers) |workers| {
        total += @min(workers, jobs_cap * workers_cap);
    }
    return total;
}

fn calcActiveThreadsGeomPack(
    render_group_workers: []const u16,
    max_geom_workers_per_job: u16,
) u32 {
    var total: u32 = 0;
    const workers_cap = @max(@as(u16, 1), max_geom_workers_per_job);
    for (render_group_workers) |workers| {
        total += @min(workers, workers_cap);
    }
    return total;
}

pub fn writeBenchmarkConfig(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    stats_out_dir_base: []const u8,
    image_out_dir_base: []const u8,
    benchmark_name: []const u8,
    argv: anytype,
    subpixel_center_map: luca.SubPixelCenterMap,
    config: rastcfg.RasterConfig,
    render_group_workers: []const u16,
    pixel_num: [2]u32,
    sub_sample: u32,
    runs: usize,
    fov_scale: F,
    actual_tile_size: u16,
) !void {
    const cwd = std.Io.Dir.cwd();
    cwd.createDir(
        io,
        stats_out_dir_base,
        .default_dir,
    ) catch |err| if (err != error.PathAlreadyExists) return err;

    const config_path = try std.fs.path.join(
        outer_alloc,
        &[_][]const u8{ stats_out_dir_base, "config.txt" },
    );
    defer outer_alloc.free(config_path);

    var file = try cwd.createFile(io, config_path, .{});
    defer file.close(io);

    var write_buf: [4096]u8 = undefined;
    var buffered_writer = file.writer(io, &write_buf);
    const writer = &buffered_writer.interface;

    try writer.print("benchmark={s}\n", .{benchmark_name});
    try writer.print("stats_out_dir={s}\n", .{stats_out_dir_base});
    try writer.print("image_out_dir={s}\n", .{image_out_dir_base});
    try writer.print("render_mode={s}\n", .{@tagName(config.render_mode)});
    try writer.print("render_group_count={d}\n", .{render_group_workers.len});
    for (render_group_workers, 0..) |workers, ii| {
        try writer.print(
            "render_group_{d}_workers={d}\n",
            .{ ii, workers },
        );
    }
    const active_threads_total = calcActiveThreadsTotal(
        render_group_workers,
    );
    const total_threads = switch (config.parallel) {
        .auto => 0,
        .serial => 1,
        .threads => |t| t,
    };
    try writer.print("total_threads={d}\n", .{total_threads});
    try writer.print(
        "active_threads_total_max={d}\n",
        .{active_threads_total},
    );
    if (config.advanced.threading) |threading| {
        try writer.print(
            "frame_batch_size_per_group={d}\n",
            .{threading.frame_batch_size_per_group},
        );
        try writer.print(
            "max_geom_jobs_in_flight_per_group={d}\n",
            .{threading.max_geom_jobs_in_flight_per_group},
        );
        try writer.print(
            "max_geom_workers_per_job={d}\n",
            .{threading.max_geom_workers_per_job},
        );
        try writer.print(
            "geom_scheduling_mode={s}\n",
            .{@tagName(threading.geom_scheduling_mode)},
        );
        try writer.print(
            "max_raster_workers_per_job={d}\n",
            .{threading.max_raster_workers_per_job},
        );
        try writer.print(
            "active_threads_raster_max={d}\n",
            .{calcActiveThreadsRaster(
                render_group_workers,
                threading.max_raster_workers_per_job,
            )},
        );
        try writer.print(
            "active_threads_geom_spread_max={d}\n",
            .{calcActiveThreadsGeomSpread(
                render_group_workers,
                threading.max_geom_jobs_in_flight_per_group,
                threading.max_geom_workers_per_job,
            )},
        );
        try writer.print(
            "active_threads_geom_pack_max={d}\n",
            .{calcActiveThreadsGeomPack(
                render_group_workers,
                threading.max_geom_workers_per_job,
            )},
        );
    }
    const hull = config.advanced.solver.oneroot.hull;
    const hull_mode = if (hull.mode == .on_binning_and_pre_newton)
        (if (hull.fallback == .convex) "on_convex_fallback" else "on_no_fallback")
    else
        @tagName(hull.mode);
    try writer.print("hull_mode={s}\nhull_fallback={s}\nnodal_bbox_padding_fraction={d}\n", .{ hull_mode, @tagName(hull.fallback), hull.nodal_bbox_padding_fraction });

    try writer.print(
        "subpixel_center_map={s}\n",
        .{@tagName(subpixel_center_map)},
    );
    try writer.print("save_strategy={s}\n", .{@tagName(config.save_strategy)});
    try writer.print("pixels_x={d}\n", .{pixel_num[0]});
    try writer.print("pixels_y={d}\n", .{pixel_num[1]});
    try writer.print("sub_sample={d}\n", .{sub_sample});
    try writer.print("runs={d}\n", .{runs});
    try writer.print("fov_scale={d:.6}\n", .{fov_scale});
    try writer.print(
        "tile_size_min={d}\n",
        .{config.advanced.raster.tile_size_min},
    );
    try writer.print(
        "tile_size_max={d}\n",
        .{config.advanced.raster.tile_size_max},
    );
    try writer.print("actual_tile_size={d}\n", .{actual_tile_size});
    try writer.print("build_simd={s}\n", .{
        @tagName(buildconfig.config.simd),
    });
    try writer.print("build_simd_vector_width={d}\n", .{
        buildconfig.config.simd_vec_width,
    });
    try writer.print("build_max_nodal_fields={d}\n", .{
        buildconfig.config.max_nodal_fields,
    });
    try writer.print("build_max_image_channels={d}\n", .{
        buildconfig.config.max_image_channels,
    });
    try writer.print("build_raster_newton_iter_max={d}\n", .{
        buildconfig.config.raster_newton_iter_max,
    });
    try writer.print("build_distort_newton_iter_max={d}\n", .{
        buildconfig.config.distort_newton_iter_max,
    });
    try writer.print("build_interp_lut_size={d}\n", .{
        buildconfig.config.interp_lut_size,
    });
    try writer.print("build_precision={s}\n", .{
        @typeName(buildconfig.config.precision),
    });
    try writer.writeAll("argv_begin\n");
    for (argv, 0..) |arg, aa| {
        try writer.print(
            "argv_{d}={s}\n",
            .{ aa, argToSlice(arg) },
        );
    }
    try writer.writeAll("argv_end\n");
    try buffered_writer.flush();
}

pub const ShaderType = enum {
    nodal_grey,
    nodal_rgb,
    tex8_grey,
    tex8_rgb,
    func,
    func_rgb,
    speckle_disk,
};
pub const TexFuncCoordMode = enum { uv, param, world_reference };
pub const TexFuncCase = struct {
    builtin: luca.FuncShaderBuiltin,
    coord_mode: TexFuncCoordMode,
};

pub const BenchShaderPath = enum { direct, one_stage_pipe, multi_source_pipe, static_preparation };

pub const BenchRenderDefaults = struct {
    pixels_num: [2]u32,
    sub_sample: u32,
    focal_leng: F,
    pixels_size: [2]F,
    fov_scale: F,
    rot: luca.Rotation,
    distort: DistortParams = .none,
    psf: luca.PointSpreadFunc = .{ .pixel_box = .{} },
    subpixel_center_map: luca.SubPixelCenterMap = .per_tile,
    num_frames: usize = 1,
    shader_path: BenchShaderPath = .direct,
    speckle_disk_radius: F = @floatCast(0.02),
    uv_rot_deg: F = 0.0,
};

pub const RunMode = enum { all, element, texture, interpolator };
pub const BenchConfig = struct {
    run: RunMode = .all,
    element_type: luca.MeshType = .tri3,
    texture_type: ShaderType = .tex8_grey,
    samp_cfg: luca.TexSampConfig = .{
        .sample = .cubic_catmull_rom,
        .mode = .direct,
    },
};

pub fn shouldRun(
    config: BenchConfig,
    mt: luca.MeshType,
    st: ShaderType,
    sc: luca.TexSampConfig,
    data_dir: []const u8,
) bool {
    _ = data_dir;
    const is_tex = (st == .tex8_grey or st == .tex8_rgb);
    if (!is_tex and (sc.sample != .linear or sc.mode != .direct)) return false;

    return switch (config.run) {
        .all => true,
        .element => mt == config.element_type,
        .texture => st == config.texture_type,
        .interpolator => is_tex and
            sc.sample == config.samp_cfg.sample and
            sc.mode == config.samp_cfg.mode,
    };
}

pub fn loadNDArray(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    requested_channels: usize,
    is_time_series: bool,
) !lm.NDArray(F) {
    if (std.mem.endsWith(u8, path, ".fimg")) {
        const array = try luca.imageio.loadFIMG(outer_alloc, io, path);
        if (array.dims[0] != requested_channels) {
            return error.ChannelMismatch;
        }
        return array;
    }
    return try loadNDArrayFromCSV(outer_alloc, io, path, requested_channels, is_time_series);
}

pub fn loadDuplicatedDisplacements(
    allocator: std.mem.Allocator,
    io: std.Io,
    data_dir: []const u8,
    nodes_num: usize,
    num_frames: usize,
) !luca.Field {
    var field = try luca.Field.initAlloc(allocator, num_frames, nodes_num, 3);
    errdefer field.deinit(allocator);

    const disp_names = [_][]const u8{
        "field_disp_x.csv",
        "field_disp_y.csv",
        "field_disp_z.csv",
    };

    for (disp_names, 0..) |fname, comp_idx| {
        const disp_path = try std.fs.path.join(
            allocator,
            &[_][]const u8{ data_dir, fname },
        );
        const csv_data = luca.csvio.loadScalarCsv2D(
            allocator,
            io,
            disp_path,
        ) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        const src_nodes = @min(nodes_num, csv_data.dims[0]);
        const src_frames = csv_data.dims[1];
        if (src_frames == 0) continue;

        for (0..num_frames) |ff| {
            const src_col = ff % src_frames;
            for (0..src_nodes) |nn| {
                const val = csv_data.get(&[_]usize{ nn, src_col });
                field.array.set(&[_]usize{ ff, nn, comp_idx }, val);
            }
        }
    }
    return field;
}

pub fn loadNDArrayFromCSV(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    requested_channels: usize,
    is_time_series: bool,
) !lm.NDArray(F) {
    if (is_time_series) {
        var base = try luca.csvio.loadScalarCsv2D(outer_alloc, io, path);
        defer {
            outer_alloc.free(base.slice);
        }

        var arr = try lm.NDArray(F).initFlat(
            outer_alloc,
            &[_]usize{ 1, base.dims[0], requested_channels },
        );
        errdefer {
            outer_alloc.free(arr.slice);
        }

        for (0..base.dims[0]) |rr| {
            for (0..requested_channels) |cc| {
                arr.set(&[_]usize{ 0, rr, cc }, base.get(&[_]usize{ rr, cc }));
            }
        }
        return arr;
    }

    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const aa = arena.allocator();
    const lines = try luca.csvio.readCsvToList(aa, io, path);

    if (luca.csvio.hasPackedChannels(lines.items[0])) {
        return luca.csvio.loadPackedCsv2DFromLines(
            outer_alloc,
            lines.items,
            requested_channels,
        );
    }

    return luca.csvio.loadScalarCsv2DFromLines(outer_alloc, lines.items);
}

pub fn calcCaseName(
    allocator: std.mem.Allocator,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    fov_scale: F,
) ![]const u8 {
    const name = if (shader_type == .tex8_grey or shader_type == .tex8_rgb)
        try std.fmt.allocPrint(
            allocator,
            "{s}_{s}_{s}_{s}",
            .{
                @tagName(etype),
                @tagName(shader_type),
                @tagName(samp_cfg.?.sample),
                @tagName(samp_cfg.?.mode),
            },
        )
    else if (shader_type == .func or shader_type == .func_rgb)
        try std.fmt.allocPrint(
            allocator,
            "{s}_{s}_{s}_{s}",
            .{
                @tagName(etype),
                @tagName(shader_type),
                @tagName(tex_func_case.?.coord_mode),
                @tagName(tex_func_case.?.builtin),
            },
        )
    else
        try std.fmt.allocPrint(
            allocator,
            "{s}_{s}",
            .{ @tagName(etype), @tagName(shader_type) },
        );
    defer allocator.free(name);

    if (fov_scale < 0.99) {
        return std.fmt.allocPrint(allocator, "{s}_zoom", .{name});
    }
    return allocator.dupe(u8, name);
}

pub fn extractFirstFrameImage(
    allocator: std.mem.Allocator,
    image_arr: *const lm.NDArray(F),
) !lm.NDArray(F) {
    std.debug.assert(image_arr.dims.len == 5);
    const num_fields = image_arr.dims[2];
    const rows = image_arr.dims[3];
    const cols = image_arr.dims[4];
    var image = try lm.NDArray(F).initFlat(
        allocator,
        &[_]usize{ num_fields, rows, cols },
    );

    for (0..num_fields) |ff| {
        for (0..rows) |rr| {
            for (0..cols) |cc| {
                image.set(
                    &[_]usize{ ff, rr, cc },
                    image_arr.get(&[_]usize{ 0, 0, ff, rr, cc }),
                );
            }
        }
    }

    return image;
}

fn rotateUVsInPlace(uvs: anytype, deg: F) void {
    if (deg == 0.0) return;
    const rad: F = deg * (@as(F, std.math.pi) / @as(F, 180.0));
    const cos_t: F = @cos(rad);
    const sin_t: F = @sin(rad);
    const num_nodes = uvs.dims[0];
    for (0..num_nodes) |nn| {
        const du = uvs.get(&[_]usize{ nn, 0 }) - @as(F, 0.5);
        const dv = uvs.get(&[_]usize{ nn, 1 }) - @as(F, 0.5);
        uvs.set(&[_]usize{ nn, 0 }, @as(F, 0.5) + du * cos_t - dv * sin_t);
        uvs.set(&[_]usize{ nn, 1 }, @as(F, 0.5) + du * sin_t + dv * cos_t);
    }
}

pub fn loadBenchmarkMeshInput(
    comptime T: type,
    allocator: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    speckle_disk_radius: F,
    uv_rot_deg: F,
) !luca.MeshInput {
    const coord_path = try std.fs.path.join(allocator, &[_][]const u8{
        data_dir,
        "coords.csv",
    });
    const conn_path = try std.fs.path.join(allocator, &[_][]const u8{
        data_dir,
        "connect.csv",
    });
    const field_path = try std.fs.path.join(allocator, &[_][]const u8{
        data_dir,
        "field.csv",
    });
    const uv_path = try std.fs.path.join(allocator, &[_][]const u8{
        data_dir,
        "uvs.csv",
    });

    const sim_data = try luca.meshio.loadSimData(
        allocator,
        io,
        coord_path,
        conn_path,
        null,
        null,
    );
    const is_rgb = (calcOutputChannels(shader_type) == 3);
    const shaders: luca.MeshShaderSetInput = if (is_rgb) blk: {
        const pipe_source: luca.PipeSourceInput = switch (shader_type) {
            .nodal_rgb => blk_n: {
                const field_raw = try loadNDArrayFromCSV(
                    allocator,
                    io,
                    field_path,
                    3,
                    true,
                );
                break :blk_n .{ .nodal = .{
                    .field = .{ .array = field_raw, .array_mem = field_raw.slice },
                    .scaling = .none,
                } };
            },
            .tex8_rgb => blk_t: {
                const uvs_raw = try loadNDArrayFromCSV(
                    allocator,
                    io,
                    uv_path,
                    2,
                    false,
                );
                if (T == u8) {
                    break :blk_t .{ .tex_rgb_u8 = .{
                        .uvs = .{ .nodal = uvs_raw },
                        .tex = texture_rgb,
                        .samp_cfg = samp_cfg.?,
                    } };
                } else if (T == u16) {
                    break :blk_t .{ .tex_rgb_u16 = .{
                        .uvs = .{ .nodal = uvs_raw },
                        .tex = texture_rgb,
                        .samp_cfg = samp_cfg.?,
                    } };
                } else {
                    @compileError("Unsupported texture storage type.");
                }
            },
            .func_rgb => blk_f: {
                const tex_case = tex_func_case.?;
                const tex_func_uvs = if (tex_case.coord_mode == .uv)
                    try loadNDArrayFromCSV(
                        allocator,
                        io,
                        uv_path,
                        2,
                        false,
                    )
                else
                    null;
                break :blk_f .{ .func_rgb = .{
                    .uvs = if (tex_func_uvs) |uv| .{ .nodal = uv } else null,
                    .coord_mode = switch (tex_case.coord_mode) {
                        .uv => .uv,
                        .param => .para,
                        .world_reference => .world_reference,
                    },
                    .builtin = tex_case.builtin,
                    .params = calcTexFuncParams(tex_case),
                    .scaling = .none,
                } };
            },
            else => unreachable,
        };
        const stages = try allocator.alloc(luca.ShaderPipeStageInput, 1);
        stages[0] = luca.shaderops.stageSource(pipe_source);
        break :blk .{
            .rgb_pipe = .{
                .stages = stages,
                .resolver = .{ .identity = luca.shaderpipe.identity_channels_3 },
            },
        };
    } else blk: {
        const mono_shader: luca.ShaderMonoInput = switch (shader_type) {
            .nodal_grey => blk_n: {
                const field_raw = try loadNDArrayFromCSV(
                    allocator,
                    io,
                    field_path,
                    1,
                    true,
                );
                break :blk_n .{ .nodal = .{
                    .field = .{ .array = field_raw, .array_mem = field_raw.slice },
                    .scaling = .none,
                } };
            },
            .tex8_grey => blk_t: {
                var uvs_raw = try loadNDArrayFromCSV(
                    allocator,
                    io,
                    uv_path,
                    2,
                    false,
                );
                rotateUVsInPlace(&uvs_raw, uv_rot_deg);
                if (T == u8) {
                    break :blk_t .{ .tex_u8 = .{
                        .uvs = .{ .nodal = uvs_raw },
                        .tex = texture_grey,
                        .samp_cfg = samp_cfg.?,
                    } };
                } else if (T == u16) {
                    break :blk_t .{ .tex_u16 = .{
                        .uvs = .{ .nodal = uvs_raw },
                        .tex = texture_grey,
                        .samp_cfg = samp_cfg.?,
                    } };
                } else {
                    @compileError("Unsupported texture storage type.");
                }
            },
            .func => blk_f: {
                const tex_case = tex_func_case.?;
                const tex_func_uvs = if (tex_case.coord_mode == .uv)
                    try loadNDArrayFromCSV(
                        allocator,
                        io,
                        uv_path,
                        2,
                        false,
                    )
                else
                    null;
                break :blk_f .{ .func = .{
                    .uvs = if (tex_func_uvs) |uv| .{ .nodal = uv } else null,
                    .coord_mode = switch (tex_case.coord_mode) {
                        .uv => .uv,
                        .param => .para,
                        .world_reference => .world_reference,
                    },
                    .builtin = tex_case.builtin,
                    .params = calcTexFuncParams(tex_case),
                    .scaling = .none,
                } };
            },
            .speckle_disk => blk_s: {
                var uvs_raw = try loadNDArrayFromCSV(
                    allocator,
                    io,
                    uv_path,
                    2,
                    false,
                );
                rotateUVsInPlace(&uvs_raw, uv_rot_deg);
                break :blk_s .{ .speckle = .{
                    .uvs = .{ .nodal = uvs_raw },
                    .params = .{ .disk = .{
                        .coverage = @floatCast(0.5),
                        .radius = speckle_disk_radius,
                        .edge_softness = @floatCast(0.0),
                    } },
                    .bits = 8,
                    .scaling = .auto,
                } };
            },
            else => unreachable,
        };
        break :blk .{
            .mono_direct = mono_shader,
        };
    };

    return .{
        .mesh_type = etype,
        .coords = sim_data.coords,
        .connect = sim_data.connect,
        .disp = null,
        .shaders = shaders,
    };
}

pub fn runBenchmark(
    comptime T: type,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    render_defaults: BenchRenderDefaults,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    config: rastcfg.RasterConfig,
    out_dir_base: []const u8,
) !BenchResult {
    return runBenchmarkWithImageOut(
        T,
        outer_alloc,
        io,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        data_dir,
        render_defaults,
        texture_grey,
        texture_rgb,
        config,
        out_dir_base,
        "",
    );
}

pub fn runBenchmarkWithImageOut(
    comptime T: type,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    render_defaults: BenchRenderDefaults,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    config: rastcfg.RasterConfig,
    stats_out_dir_base: []const u8,
    image_out_dir_base: []const u8,
) !BenchResult {
    return runBenchmarkInternal(
        .bench,
        T,
        outer_alloc,
        io,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        data_dir,
        render_defaults,
        texture_grey,
        texture_rgb,
        config,
        stats_out_dir_base,
        image_out_dir_base,
    );
}

pub fn runBenchmarkQuiet(
    comptime T: type,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    render_defaults: BenchRenderDefaults,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    config: rastcfg.RasterConfig,
    out_dir_base: []const u8,
) !BenchResult {
    return runBenchmarkQuietWithImageOut(
        T,
        outer_alloc,
        io,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        data_dir,
        render_defaults,
        texture_grey,
        texture_rgb,
        config,
        out_dir_base,
        "",
    );
}

pub fn runBenchmarkQuietWithImageOut(
    comptime T: type,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    render_defaults: BenchRenderDefaults,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    config: rastcfg.RasterConfig,
    stats_out_dir_base: []const u8,
    image_out_dir_base: []const u8,
) !BenchResult {
    return runBenchmarkInternal(
        .off,
        T,
        outer_alloc,
        io,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        data_dir,
        render_defaults,
        texture_grey,
        texture_rgb,
        config,
        stats_out_dir_base,
        image_out_dir_base,
    );
}

fn runBenchmarkInternal(
    report_mode: rastcfg.ReportMode,
    comptime T: type,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    etype: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    data_dir: []const u8,
    render_defaults: BenchRenderDefaults,
    texture_grey: luca.TexDataFix(T, 1),
    texture_rgb: luca.TexDataFix(T, 3),
    config: rastcfg.RasterConfig,
    stats_out_dir_base: []const u8,
    image_out_dir_base: []const u8,
) !BenchResult {
    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const aa = arena.allocator();

    var mesh_input = try loadBenchmarkMeshInput(
        T,
        aa,
        io,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        data_dir,
        texture_grey,
        texture_rgb,
        render_defaults.speckle_disk_radius,
        render_defaults.uv_rot_deg,
    );
    if (render_defaults.num_frames > 1) {
        mesh_input.disp = try loadDuplicatedDisplacements(
            aa,
            io,
            data_dir,
            mesh_input.coords.mat.rows_num,
            render_defaults.num_frames,
        );
    }
    const base_source: luca.PipeSourceInput = if (calcOutputChannels(shader_type) == 3)
        mesh_input.shaders.rgb_pipe.?.stages[0].shader.shader
    else
        luca.shaderops.monoToPipeSource(mesh_input.shaders.mono_direct.?);

    const output_slot: luca.Register = .{ .kind = .channel, .index = 0 };
    const pipe_stages = [_]luca.ShaderPipeStageInput{.{ .shader = .{
        .shader = base_source,
        .register_dest = output_slot,
    } }};
    const pipe_slots = [_]luca.Register{output_slot};
    var deformed_source = base_source;
    if (render_defaults.shader_path == .multi_source_pipe) {
        std.debug.assert(deformed_source == .func);
        deformed_source.func.coord_mode = .world_deformed;
    }
    const multi_stages = [_]luca.ShaderPipeStageInput{
        .{ .shader = .{
            .shader = base_source,
            .register_dest = .{ .kind = .channel, .index = 0 },
        } },
        .{ .shader = .{
            .shader = deformed_source,
            .register_dest = .{ .kind = .channel, .index = 1 },
        } },
        .{ .shader = .{
            .shader = base_source,
            .register_dest = .{ .kind = .channel, .index = 2 },
        } },
    };
    const multi_slots = [_]luca.Register{
        .{ .kind = .channel, .index = 0 },
        .{ .kind = .channel, .index = 1 },
        .{ .kind = .channel, .index = 2 },
    };
    if (render_defaults.shader_path == .one_stage_pipe) {
        std.debug.assert(calcOutputChannels(shader_type) == 1);
        mesh_input.shaders = .{ .mono_pipe = .{
            .stages = &pipe_stages,
            .resolver = .{ .identity = &pipe_slots },
        } };
    } else if (render_defaults.shader_path == .multi_source_pipe) {
        std.debug.assert(calcOutputChannels(shader_type) == 1);
        mesh_input.shaders = .{ .mono_pipe = .{
            .stages = &multi_stages,
            .resolver = .{ .sum = &multi_slots },
        } };
    }

    // Preparation stress variant: scaled base source, independent function channels,
    // dynamic integer texture conversion, averaged normals, and constant pipe metadata.
    if (render_defaults.shader_path == .static_preparation) {
        var scaled_source = base_source;
        switch (scaled_source) {
            .func_multi => unreachable,
            inline else => |*source| source.scaling = .auto,
        }
        const uv_path = try std.fs.path.join(aa, &.{ data_dir, "uvs.csv" });
        const uvs = try loadNDArrayFromCSV(aa, io, uv_path, 2, false);
        const channels = try aa.alloc(luca.FuncChannel, 2);
        channels[0] = .{ .builtin = .lambertian_normal_z, .params = .{ .settings = .{ .lambertian_normal_z = .{} } } };
        channels[1] = .{ .builtin = .constant, .params = .{ .settings = .{ .constant = .{ .value = 300 } } } };
        const radiance = luca.LookupTable{ .first = 250, .step = 50, .values = &.{ 1, 2, 4, 8 } };
        const stages = try aa.alloc(luca.ShaderPipeStageInput, 8);
        stages[0] = .{ .shader = .{ .shader = scaled_source, .register_dest = .{ .kind = .channel, .index = 0 } } };
        stages[1] = .{ .shader = .{
            .shader = .{ .func_multi = .{ .coord_mode = .world_reference, .channels = channels } },
            .register_dest = .{ .kind = .field, .index = 0 },
        } };
        const dyn_tex = luca.TexDataDyn(T){ .array = texture_rgb.array, .rows_num = texture_rgb.rows_num, .cols_num = texture_rgb.cols_num };
        stages[2] = .{ .shader = .{
            .shader = if (T == u8) .{ .tex_multi_u8 = .{ .uvs = .{ .nodal = uvs }, .tex = dyn_tex, .scaling = .auto } } else .{ .tex_multi_u16 = .{ .uvs = .{ .nodal = uvs }, .tex = dyn_tex, .scaling = .auto } },
            .register_dest = .{ .kind = .parameter, .index = 0 },
        } };
        stages[3] = .{ .grey_to_emissivity = .{
            .register_source = .{ .kind = .channel, .index = 0 },
            .register_dest = .{ .kind = .parameter, .index = 3 },
            .emissivity_at_black = 0.1,
            .emissivity_at_white = 0.9,
        } };
        stages[4] = .{ .lut_map = .{
            .register_source = .{ .kind = .parameter, .index = 0 },
            .register_dest = .{ .kind = .parameter, .index = 4 },
            .lookup = .{ .first = 0, .step = 0.5, .values = &.{ 0, 0.5, 1 } },
        } };
        stages[5] = .{ .blend = .{
            .a = .{ .kind = .field, .index = 0 },
            .b = .{ .kind = .parameter, .index = 4 },
            .register_dest = .{ .kind = .parameter, .index = 5 },
            .alpha = .{ .fixed = 0.4 },
        } };
        stages[6] = .{ .blend = .{
            .a = .{ .kind = .parameter, .index = 3 },
            .b = .{ .kind = .parameter, .index = 5 },
            .register_dest = .{ .kind = .parameter, .index = 6 },
            .alpha = .{ .fixed = 0.2 },
        } };
        stages[7] = .{ .clamp = .{
            .register_source = .{ .kind = .parameter, .index = 6 },
            .register_dest = .{ .kind = .parameter, .index = 7 },
            .lower = 0,
            .upper = 1,
        } };
        const pipe = luca.ShaderPipeInput{ .stages = stages, .resolver = .{ .greybody_band_apparent_c = .{
            .temperature = .{ .kind = .field, .index = 1 },
            .emissivity = .{ .kind = .parameter, .index = 7 },
            .radiance = radiance,
            .ambient_k = 285,
        } } };
        mesh_input.shaders = .{ .ir_pipe = pipe };
        mesh_input.normals = .{ .avg = null };
    }

    const roi_pos = luca.sceneops.boundsCenter(&mesh_input.coords);
    const cam_pos = luca.cameraframeops.posFillFrameFromRot(
        &mesh_input.coords,
        render_defaults.pixels_num,
        render_defaults.pixels_size,
        render_defaults.focal_leng,
        render_defaults.rot,
        render_defaults.fov_scale,
    );
    const camera = try luca.cameraprojops.CameraPrepared.init(
        aa,
        .{
            .pixels_num = render_defaults.pixels_num,
            .pixels_size = render_defaults.pixels_size,
            .pos_world = cam_pos,
            .rot_world = render_defaults.rot,
            .roi_cent_world = roi_pos,
            .focal_length = render_defaults.focal_leng,
            .sub_sample = render_defaults.sub_sample,
            .distort = render_defaults.distort,
            .psf = render_defaults.psf,
        },
    );
    defer camera.deinit(aa);
    const camera_input = luca.CameraInput{
        .pixels_num = camera.pixels_num,
        .pixels_size = camera.pixels_size,
        .pos_world = camera.pos_world,
        .rot_world = camera.rot_world,
        .roi_cent_world = camera.roi_cent_world,
        .focal_length = camera.focal_length,
        .sub_sample = camera.sub_sample,
        .distort = render_defaults.distort,
        .psf = render_defaults.psf,
        .subpixel_center_map = render_defaults.subpixel_center_map,
        .render_format = if (render_defaults.shader_path == .static_preparation) .ir else if (calcOutputChannels(shader_type) == 3) .rgb else .mono,
    };

    var config_run = config;
    config_run.report_perf = report_mode;

    if (stats_out_dir_base.len > 0) {
        var out_dir = try orch.openDirEnsured(io, stats_out_dir_base);
        out_dir.close(io);
    }

    const case_name = try calcCaseName(
        aa,
        etype,
        shader_type,
        samp_cfg,
        tex_func_case,
        render_defaults.fov_scale,
    );
    const out_path = if (image_out_dir_base.len > 0)
        image_out_dir_base
    else if (stats_out_dir_base.len > 0)
        try std.fs.path.join(
            aa,
            &[_][]const u8{ stats_out_dir_base, case_name },
        )
    else
        null;

    if (out_path) |case_out_path| {
        var case_out_dir = try orch.openDirEnsured(io, case_out_path);
        case_out_dir.close(io);
    }

    const num_frames = @max(@as(usize, 1), render_defaults.num_frames);
    const bench_capture_storage = try aa.alloc(report.FrameBenchCapture, num_frames);
    const bench_capture: ?[]report.FrameBenchCapture = bench_capture_storage;
    var e2e_times: report.EndToEndTimes = .{};

    const needs_images_arr = config_run.save_strategy == .memory or
        config_run.save_strategy == .both;
    var image_arr: ?lm.NDArray(F) = null;
    if (needs_images_arr) {
        const dims = try riley.calcAllFramesImageDims(
            &[_]luca.CameraInput{camera_input},
            &[_]luca.MeshInput{mesh_input},
            config_run,
        );
        image_arr = try lm.NDArray(F).initFlat(
            outer_alloc,
            dims[0..],
        );
    }

    const e2e_start = Timestamp.now(io, .awake);
    try riley.rasterAdvancedInto(
        outer_alloc,
        io,
        &[_]luca.CameraInput{camera_input},
        &[_]luca.MeshInput{mesh_input},
        config_run,
        out_path,
        if (image_arr) |*arr| arr else null,
        .{
            .bench_capture = bench_capture,
            .end_to_end_capture = &e2e_times,
        },
    );
    const e2e_end = Timestamp.now(io, .awake);

    const e2e_ms = @as(F, @floatFromInt(
        e2e_start.durationTo(e2e_end).raw.nanoseconds,
    )) / 1e6;
    const setup_ms: F = if (report_mode == .bench) e2e_times.setup_time / 1e6 else 0.0;
    var sum_geom_ns: F = 0.0;
    var sum_raster_ns: F = 0.0;
    var sum_cam_ns: F = 0.0;
    var sum_resolve_ns: F = 0.0;
    if (report_mode == .bench) {
        for (bench_capture_storage) |capt| {
            const ft = capt.bench_log.frame_times;
            sum_geom_ns += ft.geometry_prep + ft.tile_overlap;
            sum_raster_ns += report.rasterStageTime(ft);
            sum_cam_ns += ft.cam_invert;
            sum_resolve_ns += ft.scratch_resolve;
        }
    }
    const geom_ms = sum_geom_ns / 1e6;
    const raster_ms = sum_raster_ns / 1e6;
    const metrics = if (report_mode == .bench)
        calcMetrics(
            etype,
            camera.pixels_num,
            camera.sub_sample,
            e2e_ms,
            bench_capture_storage[0].bench_log.frame_times,
            bench_capture_storage[0].bench_log,
        )
    else
        CalculatedMetrics{
            .raster_tpx_mpx_s = 0.0,
            .frame_tpx_mpx_s = 0.0,
            .e2e_tpx_mpx_s = 0.0,
            .msubpx_sec = 0.0,
            .mshades_sec = 0.0,
            .msubshades_sec = 0.0,
            .melems_sec = 0.0,
            .mnodes_sec = 0.0,
            .mops_sec = 0.0,
        };

    const return_image = (config.save_strategy == .memory or config.save_strategy == .both);

    const image_final = if (return_image) blk: {
        var images = image_arr orelse return error.NoResult;
        image_arr = null;
        defer {
            outer_alloc.free(images.slice);
            images.deinit(outer_alloc);
        }
        break :blk try extractFirstFrameImage(outer_alloc, &images);
    } else null;

    if (image_arr) |images| {
        outer_alloc.free(images.slice);
        var images_mut = images;
        images_mut.deinit(outer_alloc);
    }

    const pipeline_times = bench_capture_storage[0].bench_log.frame_times;

    return .{
        .e2e_ms = e2e_ms,
        .setup_ms = setup_ms,
        .geom_ms = geom_ms,
        .raster_ms = raster_ms,
        .cam_ms = sum_cam_ns / 1e6,
        .resolve_ms = sum_resolve_ns / 1e6,
        .fps = if (e2e_ms > 0.0) 1000.0 / e2e_ms else 0.0,
        .total_elems = if (report_mode == .bench)
            bench_capture_storage[0].bench_log.total_elems
        else
            0,
        .vis_elems = if (report_mode == .bench)
            bench_capture_storage[0].bench_log.vis_elems
        else
            0,
        .total_px = @as(u64, camera.pixels_num[0]) *
            @as(u64, camera.pixels_num[1]),
        .shaded_px = if (report_mode == .bench)
            bench_capture_storage[0].bench_log.total_shaded_px
        else
            0,
        .metrics = metrics,
        .pipeline_times = pipeline_times,
        .image = image_final,
    };
}

fn argToSlice(arg: anytype) []const u8 {
    return switch (@typeInfo(@TypeOf(arg))) {
        .pointer => |pointer_info| switch (pointer_info.size) {
            .slice => arg,
            else => std.mem.span(arg),
        },
        .array => arg[0..],
        else => @compileError("Unsupported command line argument type."),
    };
}

fn printPaddedSafe(writer: anytype, text: []const u8, width: usize) !void {
    try writer.writeAll(text);
    for (text.len..width) |_| {
        try writer.writeByte(' ');
    }
}

fn calcTexFuncParams(tex_func_case: TexFuncCase) luca.FuncShaderParams {
    const pi: F = std.math.pi;
    const oscillations: F = if (tex_func_case.coord_mode == .param)
        2.0
    else
        6.0;
    const wave_num = 2.0 * pi * oscillations;

    return switch (tex_func_case.builtin) {
        .checker => .{
            .coord_scale = if (tex_func_case.coord_mode == .world_reference)
                .{ 1000.0, 1000.0 }
            else
                .{ 8.0, 8.0 },
            .settings = .{ .checker = .{} },
        },
        .sinusoidal => .{
            .settings = .{
                .sinusoidal = .{
                    .wave_num_scalar = .{ wave_num, wave_num },
                    .wave_num_rgb = .{ wave_num, wave_num, wave_num },
                },
            },
        },
        .sinusoidal_approx => .{
            .settings = .{
                .sinusoidal_approx = .{
                    .wave_num_scalar = .{ wave_num, wave_num },
                    .wave_num_rgb = .{ wave_num, wave_num, wave_num },
                },
            },
        },
        else => luca.shaderfunc.normFuncShaderParams(tex_func_case.builtin, .{}),
    };
}

fn calcVariantName(
    stats: BenchStats,
) []const u8 {
    if (stats.samp_cfg) |samp_cfg| {
        return @tagName(samp_cfg.sample);
    }
    if (stats.tex_func_case) |tex_func_case| {
        return @tagName(tex_func_case.builtin);
    }
    return "nodal";
}

pub const BenchmarkCSVKind = enum {
    median,
    min,
    max,
    mad,
    cov,
};

pub const BenchmarkCSVValues = struct {
    total_elems: F,
    vis_elems: F,
    total_px: F,
    shaded_px: F,
    setup_frame_buff: F,
    prepare_frame_context: F,
    geom: F,
    geom_coord_ops: F,
    geom_cull_ops: F,
    geom_prep_hulls_shaders: F,
    geom_remap_inds: F,
    cam_invert: F,
    elem_loop: F,
    scratch_resolve: F,
    raster: F,
    save_frame: F,
    frame: F,
    e2e: F,
    geom_tpx: F,
    raster_tpx: F,
    frame_tpx: F,
    e2e_tpx: F,
};

pub fn benchmarkCSVHeader() []const u8 {
    return "Case,Element,Shader,Interpolator," ++
        "Total Elems,Vis Elems,Total Px,Shaded Px," ++
        "Setup F Buff [ms],Prep Frame [ms],Geom Time [ms]," ++
        "Coord Ops [ms],Cull Ops [ms]," ++
        "Prep Hulls Shaders [ms],Remap Inds [ms]," ++
        "Cam Inv Time [ms],Elem Loop Time [ms]," ++
        "Resolve Time [ms],Raster Time [ms]," ++
        "Save Time [ms],Frame Time [ms]," ++
        "E2E Time [ms],Geom TP [MElem/s],Raster TP [MPx/s]," ++
        "Frame TP [MPx/s],E2E TP [MPx/s]\n";
}

fn calcCoVPercent(stats: MedianMAD) F {
    if (stats.median == 0.0) {
        return 0.0;
    }
    return stats.mad / stats.median * 100.0;
}

fn selectStatValue(
    stats: MedianMAD,
    kind: BenchmarkCSVKind,
) F {
    return switch (kind) {
        .median => stats.median,
        .min => stats.min,
        .max => stats.max,
        .mad => stats.mad,
        .cov => calcCoVPercent(stats),
    };
}

pub fn calcBenchmarkCSVValuesFromStats(
    stats: BenchStats,
    kind: BenchmarkCSVKind,
) BenchmarkCSVValues {
    return .{
        .total_elems = selectStatValue(stats.total_elems, kind),
        .vis_elems = selectStatValue(stats.vis_elems, kind),
        .total_px = selectStatValue(stats.total_px, kind),
        .shaded_px = selectStatValue(stats.shaded_px, kind),
        .setup_frame_buff = selectStatValue(stats.setup_frame_buff, kind),
        .prepare_frame_context = selectStatValue(stats.prepare_frame_context, kind),
        .geom = selectStatValue(stats.geom, kind),
        .geom_coord_ops = selectStatValue(stats.geom_coord_ops, kind),
        .geom_cull_ops = selectStatValue(stats.geom_cull_ops, kind),
        .geom_prep_hulls_shaders = selectStatValue(
            stats.geom_prep_hulls_shaders,
            kind,
        ),
        .geom_remap_inds = selectStatValue(stats.geom_remap_inds, kind),
        .cam_invert = selectStatValue(stats.cam_invert, kind),
        .elem_loop = selectStatValue(stats.elem_loop, kind),
        .scratch_resolve = selectStatValue(
            stats.scratch_resolve,
            kind,
        ),
        .raster = selectStatValue(stats.raster, kind),
        .save_frame = selectStatValue(stats.save, kind),
        .frame = selectStatValue(stats.frame, kind),
        .e2e = selectStatValue(stats.e2e, kind),
        .geom_tpx = selectStatValue(stats.geom_tpx, kind),
        .raster_tpx = selectStatValue(
            stats.raster_tpx,
            kind,
        ),
        .frame_tpx = selectStatValue(stats.frame_tpx, kind),
        .e2e_tpx = selectStatValue(stats.e2e_tpx, kind),
    };
}

pub fn calcBenchmarkCSVValuesFromResult(
    result: BenchResult,
) BenchmarkCSVValues {
    const conv_ms = 1.0 / 1e6;
    const cam_inv_ms = result.cam_ms;
    const resolve_ms = result.resolve_ms;
    const elem_loop_ms = result.pipeline_times.elem_loop * conv_ms;
    return .{
        .total_elems = @floatFromInt(result.total_elems),
        .vis_elems = @floatFromInt(result.vis_elems),
        .total_px = @floatFromInt(result.total_px),
        .shaded_px = @floatFromInt(result.shaded_px),
        .setup_frame_buff = result.pipeline_times.setup_frame_buff * conv_ms,
        .prepare_frame_context = result.pipeline_times.prepare_frame_context * conv_ms,
        .geom = result.geom_ms,
        .geom_coord_ops = result.pipeline_times.geom_coord_ops * conv_ms,
        .geom_cull_ops = result.pipeline_times.geom_cull_ops * conv_ms,
        .geom_prep_hulls_shaders = result.pipeline_times.geom_prep_hulls_shaders * conv_ms,
        .geom_remap_inds = result.pipeline_times.geom_remap_inds * conv_ms,
        .cam_invert = cam_inv_ms,
        .elem_loop = elem_loop_ms,
        .scratch_resolve = resolve_ms,
        .raster = result.raster_ms,
        .save_frame = result.pipeline_times.save_frame * conv_ms,
        .frame = result.pipeline_times.active_time * conv_ms,
        .e2e = result.e2e_ms,
        .geom_tpx = result.metrics.melems_sec,
        .raster_tpx = result.metrics.raster_tpx_mpx_s,
        .frame_tpx = result.metrics.frame_tpx_mpx_s,
        .e2e_tpx = result.metrics.e2e_tpx_mpx_s,
    };
}

pub fn formatBenchmarkCSVRow(
    allocator: std.mem.Allocator,
    case_name: []const u8,
    mesh_type: luca.MeshType,
    shader_type: ShaderType,
    samp_cfg: ?luca.TexSampConfig,
    tex_func_case: ?TexFuncCase,
    values: BenchmarkCSVValues,
) ![]u8 {
    const variant_name = if (samp_cfg) |sc|
        @tagName(sc.sample)
    else if (tex_func_case) |tf|
        @tagName(tf.builtin)
    else
        "nodal";

    return std.fmt.allocPrint(
        allocator,
        "{s},{s},{s},{s}," ++
            "{d:.6},{d:.6},{d:.6},{d:.6}," ++
            "{d:.6},{d:.6},{d:.6},{d:.6},{d:.6}," ++
            "{d:.6},{d:.6},{d:.6},{d:.6}," ++
            "{d:.6},{d:.6},{d:.6},{d:.6}," ++
            "{d:.6},{d:.6},{d:.6},{d:.6},{d:.6}\n",
        .{
            case_name,
            @tagName(mesh_type),
            @tagName(shader_type),
            variant_name,
            values.total_elems,
            values.vis_elems,
            values.total_px,
            values.shaded_px,
            values.setup_frame_buff,
            values.prepare_frame_context,
            values.geom,
            values.geom_coord_ops,
            values.geom_cull_ops,
            values.geom_prep_hulls_shaders,
            values.geom_remap_inds,
            values.cam_invert,
            values.elem_loop,
            values.scratch_resolve,
            values.raster,
            values.save_frame,
            values.frame,
            values.e2e,
            values.geom_tpx,
            values.raster_tpx,
            values.frame_tpx,
            values.e2e_tpx,
        },
    );
}

fn writeBenchmarkStatsCSV(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    out_dir_base: []const u8,
    stats_list: []const BenchStats,
    kind: BenchmarkCSVKind,
    file_name: []const u8,
) !void {
    const csv_name = try std.fs.path.join(
        outer_alloc,
        &[_][]const u8{ out_dir_base, file_name },
    );
    defer outer_alloc.free(csv_name);

    const cwd = std.Io.Dir.cwd();
    cwd.createDir(
        io,
        out_dir_base,
        .default_dir,
    ) catch |err| if (err != error.PathAlreadyExists) return err;

    var file = try cwd.createFile(io, csv_name, .{});
    defer file.close(io);

    var write_buf: [4096]u8 = undefined;
    var buffered_writer = file.writer(io, &write_buf);
    const writer = &buffered_writer.interface;

    try writer.writeAll(benchmarkCSVHeader());

    for (stats_list) |s| {
        const row = try formatBenchmarkCSVRow(
            outer_alloc,
            s.name,
            s.mesh_type,
            s.shader_type,
            s.samp_cfg,
            s.tex_func_case,
            calcBenchmarkCSVValuesFromStats(s, kind),
        );
        defer outer_alloc.free(row);
        try writer.writeAll(row);
    }

    try buffered_writer.flush();
}

pub fn writeBenchmarkReport(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    title: []const u8,
    out_dir_base: []const u8,
    pixel_num: [2]u32,
    stats_list: []const BenchStats,
    max_name_len: usize,
) !void {
    _ = title;
    _ = pixel_num;
    _ = max_name_len;

    try writeBenchmarkStatsCSV(
        outer_alloc,
        io,
        out_dir_base,
        stats_list,
        .median,
        "bench_stats_median.csv",
    );
    try writeBenchmarkStatsCSV(
        outer_alloc,
        io,
        out_dir_base,
        stats_list,
        .min,
        "bench_stats_min.csv",
    );
    try writeBenchmarkStatsCSV(
        outer_alloc,
        io,
        out_dir_base,
        stats_list,
        .max,
        "bench_stats_max.csv",
    );
    try writeBenchmarkStatsCSV(
        outer_alloc,
        io,
        out_dir_base,
        stats_list,
        .mad,
        "bench_stats_mad.csv",
    );
    try writeBenchmarkStatsCSV(
        outer_alloc,
        io,
        out_dir_base,
        stats_list,
        .cov,
        "bench_stats_cov.csv",
    );
}

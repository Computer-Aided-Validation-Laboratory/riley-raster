// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const luca = @import("luca");
const benchargs = @import("dev_support/benchargs.zig");
const benchstats = @import("dev_support/benchstats.zig");
const common = @import("dev_support/benchcommon.zig");
const tcfg = @import("dev_support/testconfig.zig");
const buildconfig = @import("riley/zig/buildconfig.zig");
const rasterconfig = @import("riley/zig/rasterconfig.zig");
const riley = @import("riley/zig/riley.zig");
const F = buildconfig.F;

const DEFAULT_OUT_DIR = "out/bench_stats_dicnotch";
const DEFAULT_IMAGE_OUT_DIR = "out/bench_images_dicnotch";
const DEFAULT_PIXELS_NUM = [2]u32{ 1024, 1024 };
const DEFAULT_SUB_SAMPLE: u32 = 1;
const DEFAULT_RUNS: usize = 5;
const DEFAULT_THREADS: u16 = 6;
const DEFAULT_FOCAL_LENG: F = @floatCast(50.0e-3);
const DEFAULT_PIXELS_SIZE = [2]F{
    @floatCast(5.3e-6),
    @floatCast(5.3e-6),
};
// Plate is 25x35 mm; fov_scale = 0.80 gives a ~28x28 mm square FOV centered on
// the sample so both left/right edges and notches are visible while top/bottom
// extend outside the 1024x1024 FOV.
const DEFAULT_FOV_SCALE: F = @floatCast(0.80);
const DEFAULT_TEX_GREY_PATH = "texture/speckle_mono.bmp";
const DEFAULT_TEX_RGB_PATH = "texture/speckle_rgb.bmp";
const DEFAULT_ROT = luca.Rotation.init(0, 0, 0);

// Mild barrel k1 giving ~1.0 px radial shift at the 1024x1024 sensor corners
// (5.3 um pixel pitch, 50 mm focal length => r_n = 0.0768, r_px = 724.1 px).
const MILD_BARREL_K1: F = @floatCast(-0.234);

// For 1024x1024 camera viewing ~28 mm FOV of 25x35 mm plate (0.0273 mm/px),
// a 4 px diameter (2 px radius) hard disk speckle has physical radius ~0.055 mm.
const SPECKLE_DISK_RADIUS_4PX: F = @floatCast(0.055);

const DistortCase = enum {
    off,
    mild_barrel,

    fn label(self: DistortCase) []const u8 {
        return switch (self) {
            .off => "off",
            .mild_barrel => "on",
        };
    }

    fn params(self: DistortCase) luca.DistortParams {
        return switch (self) {
            .off => .none,
            .mild_barrel => .{ .brown_con = .{
                .k1 = MILD_BARREL_K1,
                .k2 = 0.0,
                .k3 = 0.0,
                .p1 = 0.0,
                .p2 = 0.0,
            } },
        };
    }
};

const PsfCase = enum {
    off,
    gaussian_0p5,
    gaussian_1p0,
    aniso_0p5_1p5,

    fn label(self: PsfCase) []const u8 {
        return switch (self) {
            .off => "off",
            .gaussian_0p5 => "on",
            .gaussian_1p0 => "iso_1p0",
            .aniso_0p5_1p5 => "aniso_0p5_1p5",
        };
    }

    fn params(self: PsfCase) luca.PointSpreadFunc {
        return switch (self) {
            .off => .{ .pixel_box = .{} },
            .gaussian_0p5 => .{ .gaussian = .{
                .sigma_px = 0.5,
                .supp_rad_px = 1.5,
                .separable = .yes,
            } },
            .gaussian_1p0 => .{ .gaussian = .{
                .sigma_px = 1.0,
                .supp_rad_px = 3.0,
                .separable = .yes,
            } },
            .aniso_0p5_1p5 => .{ .anisotropic_gaussian = .{
                .sigma_x_px = 0.5,
                .sigma_y_px = 1.5,
                .theta_rad = 0.0,
                .supp_rad_px = 4.5,
                .separable = .yes,
            } },
        };
    }
};

const DicNotchMode = enum {
    full,
    cam,
    raster,
    cam_study,
    psf,
};

fn bufferModeLabel(mode: rasterconfig.BufferMode) []const u8 {
    return switch (mode) {
        .tile_local => "tile",
        .global_subpx_full => "global",
        .global_subpx_stripe => "stripe",
    };
}

const OpticsCase = struct {
    distort: DistortCase,
    psf: PsfCase,
};

const ShaderCase = enum {
    tex_catmull_rom,
    speckle_disk_4px,

    fn shaderType(self: ShaderCase) common.ShaderType {
        return switch (self) {
            .tex_catmull_rom => .tex8_grey,
            .speckle_disk_4px => .speckle_disk,
        };
    }

    fn sampCfg(self: ShaderCase) ?luca.TexSampConfig {
        return switch (self) {
            .tex_catmull_rom => .{
                .sample = .cubic_catmull_rom,
                .mode = .direct,
            },
            .speckle_disk_4px => null,
        };
    }

    fn label(self: ShaderCase) []const u8 {
        return switch (self) {
            .tex_catmull_rom => "catmull_rom_direct",
            .speckle_disk_4px => "speckle_disk_4px",
        };
    }
};

fn parseModeAndFilterArgs(
    alloc: std.mem.Allocator,
    raw_args: []const []const u8,
) !struct { mode: DicNotchMode, num_frames: usize, filtered: []const []const u8 } {
    var mode: DicNotchMode = .full;
    var num_frames: usize = 1;
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(alloc);

    var ii: usize = 0;
    while (ii < raw_args.len) {
        if (ii > 0 and std.mem.eql(u8, raw_args[ii], "--mode")) {
            if (ii + 1 >= raw_args.len) {
                return error.MissingModeValue;
            }
            const val = raw_args[ii + 1];
            if (std.mem.eql(u8, val, "full")) {
                mode = .full;
            } else if (std.mem.eql(u8, val, "cam")) {
                mode = .cam;
            } else if (std.mem.eql(u8, val, "raster")) {
                mode = .raster;
            } else if (std.mem.eql(u8, val, "cam_study")) {
                mode = .cam_study;
            } else if (std.mem.eql(u8, val, "psf")) {
                mode = .psf;
            } else {
                return error.InvalidModeValue;
            }
            ii += 2;
            continue;
        }
        if (ii > 0 and std.mem.eql(u8, raw_args[ii], "--frames")) {
            if (ii + 1 >= raw_args.len) {
                return error.MissingFramesValue;
            }
            num_frames = try std.fmt.parseInt(usize, raw_args[ii + 1], 10);
            if (num_frames == 0) {
                return error.InvalidFramesValue;
            }
            ii += 2;
            continue;
        }
        try list.append(alloc, raw_args[ii]);
        ii += 1;
    }
    return .{
        .mode = mode,
        .num_frames = num_frames,
        .filtered = try list.toOwnedSlice(alloc),
    };
}

pub fn main(init: std.process.Init) !void {
    const outer_alloc = init.gpa;
    const raw_args = try init.minimal.args.toSlice(init.arena.allocator());
    const parsed_mode = try parseModeAndFilterArgs(
        init.arena.allocator(),
        raw_args,
    );
    const dicnotch_mode = parsed_mode.mode;
    const num_frames = parsed_mode.num_frames;
    const args = parsed_mode.filtered;

    const base_raster_config = tcfg.getRasterConfig(.bench);
    var default_bench_args = benchargs.defaultBenchArgs(
        DEFAULT_OUT_DIR,
        base_raster_config,
    );
    default_bench_args.image_out_dir = DEFAULT_IMAGE_OUT_DIR;
    default_bench_args.pixels_num = DEFAULT_PIXELS_NUM;
    default_bench_args.sub_sample = DEFAULT_SUB_SAMPLE;
    default_bench_args.runs = DEFAULT_RUNS;
    default_bench_args.total_threads = DEFAULT_THREADS;

    const bench_args = try benchargs.parseArgsWithDefaults(
        args,
        default_bench_args,
    );
    var threaded_io = riley.getThreadedIo(
        outer_alloc,
        init.minimal,
        bench_args.total_threads,
    );
    defer threaded_io.deinit();
    const io = threaded_io.io();

    const texture_grey = try luca.imageio.loadImage(
        u8,
        1,
        outer_alloc,
        io,
        DEFAULT_TEX_GREY_PATH,
        .bmp,
    );
    defer texture_grey.deinit(outer_alloc);
    const texture_rgb = try luca.imageio.loadImage(
        u8,
        3,
        outer_alloc,
        io,
        DEFAULT_TEX_RGB_PATH,
        .bmp,
    );
    defer texture_rgb.deinit(outer_alloc);

    const is_single_mesh_study =
        dicnotch_mode == .cam_study or dicnotch_mode == .psf;
    const mesh_types_all = [_]luca.MeshType{
        .tri3,
        .tri6,
        .quad4,
        .quad8,
        .quad9,
    };
    const mesh_types_single = [_]luca.MeshType{.tri3};
    const mesh_types: []const luca.MeshType = if (is_single_mesh_study)
        mesh_types_single[0..]
    else
        mesh_types_all[0..];

    const mesh_refs_all = [_]u32{ 1, 4, 12 };
    const mesh_refs_single = [_]u32{1};
    const mesh_refs: []const u32 = if (is_single_mesh_study)
        mesh_refs_single[0..]
    else
        mesh_refs_all[0..];

    const sub_samples = [_]u32{ 1, 4 };
    const optics_full = [_]OpticsCase{
        .{ .distort = .off, .psf = .off },
        .{ .distort = .mild_barrel, .psf = .gaussian_0p5 },
    };
    const optics_raster = [_]OpticsCase{
        .{ .distort = .off, .psf = .off },
    };
    const optics_cam = [_]OpticsCase{
        .{ .distort = .mild_barrel, .psf = .gaussian_0p5 },
    };
    const optics_cam_study = [_]OpticsCase{
        .{ .distort = .off, .psf = .off },
        .{ .distort = .off, .psf = .gaussian_0p5 },
        .{ .distort = .mild_barrel, .psf = .off },
        .{ .distort = .mild_barrel, .psf = .gaussian_0p5 },
    };
    const optics_psf = [_]OpticsCase{
        .{ .distort = .off, .psf = .off },
        .{ .distort = .off, .psf = .gaussian_1p0 },
        .{ .distort = .off, .psf = .aniso_0p5_1p5 },
    };
    const optics_cases: []const OpticsCase = switch (dicnotch_mode) {
        .full => optics_full[0..],
        .raster => optics_raster[0..],
        .cam => optics_cam[0..],
        .cam_study => optics_cam_study[0..],
        .psf => optics_psf[0..],
    };
    const shader_cases_all = [_]ShaderCase{
        .tex_catmull_rom,
        .speckle_disk_4px,
    };
    const shader_cases_single = [_]ShaderCase{.tex_catmull_rom};
    const shader_cases: []const ShaderCase = if (is_single_mesh_study)
        shader_cases_single[0..]
    else
        shader_cases_all[0..];

    const uv_rot_degs_all = [_]F{ 0.0, 45.0 };
    const uv_rot_degs_single = [_]F{0.0};
    const uv_rot_degs: []const F = if (is_single_mesh_study)
        uv_rot_degs_single[0..]
    else
        uv_rot_degs_all[0..];

    const bench_raster_config = benchargs.applyRasterConfig(
        base_raster_config,
        bench_args,
    );
    const buffer_modes_psf = [_]rasterconfig.BufferMode{
        .tile_local,
        .global_subpx_full,
        .global_subpx_stripe,
    };
    const buffer_modes_single = [_]rasterconfig.BufferMode{
        bench_raster_config.advanced.raster.buffer_mode,
    };
    const buffer_modes: []const rasterconfig.BufferMode = if (dicnotch_mode == .psf)
        buffer_modes_psf[0..]
    else
        buffer_modes_single[0..];

    var stats = try benchstats.BenchStatsCollector.init(
        outer_alloc,
        bench_args.runs,
    );
    defer stats.deinit(outer_alloc);

    std.debug.print(
        "Starting DIC Notched-Plate Benchmark (mode={s}, {d}x{d}, {d} run(s)/case, {d} threads)...\n",
        .{
            @tagName(dicnotch_mode),
            bench_args.pixels_num[0],
            bench_args.pixels_num[1],
            bench_args.runs,
            bench_args.total_threads,
        },
    );

    const actual_tile_size = common.calcActualTileSize(
        bench_raster_config,
        bench_args.pixels_num,
        bench_args.sub_sample,
        0,
    );
    const render_group_workers = [_]u16{bench_args.total_threads};
    try common.writeBenchmarkConfig(
        outer_alloc,
        io,
        bench_args.out_dir,
        bench_args.image_out_dir,
        "bench_dicnotch.zig",
        args,
        bench_args.subpixel_center_map,
        bench_raster_config,
        render_group_workers[0..],
        bench_args.pixels_num,
        bench_args.sub_sample,
        bench_args.runs,
        DEFAULT_FOV_SCALE,
        actual_tile_size,
    );

    const run_out_dir_base = if (bench_args.save_strategy == .disk or
        bench_args.save_strategy == .both)
        bench_args.out_dir
    else
        "";

    for (mesh_types) |mesh_type| {
        if (bench_args.smoke and mesh_type != .tri3) {
            continue;
        }
        for (mesh_refs) |mesh_ref| {
            if (bench_args.smoke and mesh_ref != 1) {
                continue;
            }
            var data_dir_buf: [256]u8 = undefined;
            const data_dir = try std.fmt.bufPrint(
                &data_dir_buf,
                "data/FE/notchedplate/riley_csv/platenotch_2d_elas_unif_{s}_ref{d}",
                .{ @tagName(mesh_type), mesh_ref },
            );

            for (sub_samples) |sub_sample| {
                if (bench_args.smoke and sub_sample != 1) {
                    continue;
                }
                for (optics_cases) |optics_case| {
                    if (bench_args.smoke and optics_case.distort != .off) {
                        continue;
                    }
                    const distort_case = optics_case.distort;
                    const psf_case = optics_case.psf;
                    for (shader_cases) |shader_case| {
                        const shader_type = shader_case.shaderType();
                        const samp_cfg = shader_case.sampCfg();
                        for (uv_rot_degs) |uv_rot_deg| {
                            for (buffer_modes) |buffer_mode| {
                                const render_defaults = common.BenchRenderDefaults{
                                    .pixels_num = bench_args.pixels_num,
                                    .sub_sample = sub_sample,
                                    .focal_leng = DEFAULT_FOCAL_LENG,
                                    .pixels_size = DEFAULT_PIXELS_SIZE,
                                    .fov_scale = DEFAULT_FOV_SCALE,
                                    .rot = DEFAULT_ROT,
                                    .distort = distort_case.params(),
                                    .psf = psf_case.params(),
                                    .subpixel_center_map = bench_args.subpixel_center_map,
                                    .num_frames = num_frames,
                                    .speckle_disk_radius = SPECKLE_DISK_RADIUS_4PX,
                                    .uv_rot_deg = uv_rot_deg,
                                };

                                const case_name = if (dicnotch_mode == .psf)
                                    try std.fmt.allocPrint(
                                        outer_alloc,
                                        "{s}_ref{d}_ss{d}_buf-{s}_dist-{s}_psf-{s}_{s}_uvrot{d}",
                                        .{
                                            @tagName(mesh_type),
                                            mesh_ref,
                                            sub_sample,
                                            bufferModeLabel(buffer_mode),
                                            distort_case.label(),
                                            psf_case.label(),
                                            shader_case.label(),
                                            @as(i32, @intFromFloat(uv_rot_deg)),
                                        },
                                    )
                                else
                                    try std.fmt.allocPrint(
                                        outer_alloc,
                                        "{s}_ref{d}_ss{d}_dist-{s}_psf-{s}_{s}_uvrot{d}",
                                        .{
                                            @tagName(mesh_type),
                                            mesh_ref,
                                            sub_sample,
                                            distort_case.label(),
                                            psf_case.label(),
                                            shader_case.label(),
                                            @as(i32, @intFromFloat(uv_rot_deg)),
                                        },
                                    );
                                defer outer_alloc.free(case_name);

                                std.debug.print("Case: {s}\n", .{case_name});

                                var case_samples = try benchstats.CaseSamples.init(
                                    outer_alloc,
                                    bench_args.runs,
                                );
                                defer case_samples.deinit(outer_alloc);

                                const case_image_out_dir = if (bench_args.image_out_dir.len > 0)
                                    try std.fs.path.join(
                                        outer_alloc,
                                        &[_][]const u8{ bench_args.image_out_dir, case_name },
                                    )
                                else
                                    "";
                                defer if (bench_args.image_out_dir.len > 0)
                                    outer_alloc.free(case_image_out_dir);

                                for (0..bench_args.runs) |rr| {
                                    var raster_config = benchargs.applyRasterConfig(
                                        base_raster_config,
                                        bench_args,
                                    );
                                    raster_config.advanced.raster.buffer_mode = buffer_mode;
                                    var res = try common.runBenchmarkWithImageOut(
                                        u8,
                                        outer_alloc,
                                        io,
                                        mesh_type,
                                        shader_type,
                                        samp_cfg,
                                        null,
                                        data_dir,
                                        render_defaults,
                                        texture_grey,
                                        texture_rgb,
                                        raster_config,
                                        run_out_dir_base,
                                        case_image_out_dir,
                                    );
                                    defer res.deinit(outer_alloc);

                                    try stats.appendRunResult(
                                        outer_alloc,
                                        rr,
                                        case_name,
                                        mesh_type,
                                        shader_type,
                                        samp_cfg,
                                        null,
                                        res,
                                    );
                                    try stats.writeRunCSV(
                                        outer_alloc,
                                        io,
                                        bench_args.out_dir,
                                        rr,
                                    );
                                    case_samples.record(rr, res);
                                }

                                try stats.appendCaseStats(
                                    outer_alloc,
                                    case_name,
                                    mesh_type,
                                    shader_type,
                                    samp_cfg,
                                    null,
                                    &case_samples,
                                );
                            }
                        }
                    }
                }
            }
        }
    }

    try stats.writeRunCSVs(outer_alloc, io, bench_args.out_dir);
    try common.writeBenchmarkReport(
        outer_alloc,
        io,
        "DIC Notched-Plate Benchmark Results",
        bench_args.out_dir,
        bench_args.pixels_num,
        stats.stats_list.items,
        0,
    );
}

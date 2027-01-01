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
const rastcfg = @import("../riley/zig/rasterconfig.zig");

pub fn parseHullMode(hull: *rastcfg.SingleRootHullConfig, value: []const u8) !void {
    // Existing paper benchmark commands use the two combined presets.
    if (std.mem.eql(u8, value, "on_no_fallback")) {
        hull.mode = .on_binning_and_pre_newton;
        hull.fallback = .none;
    } else if (std.mem.eql(u8, value, "on_convex_fallback")) {
        hull.mode = .on_binning_and_pre_newton;
        hull.fallback = .convex;
    } else {
        hull.mode = try parseEnum(rastcfg.SingleRootHullMode, value);
    }
}

pub const BenchArgs = struct {
    smoke: bool = false,
    data_dir: []const u8 = "data/tilt",
    data_suffix: []const u8 = "fullraster",
    out_dir: []const u8,
    image_out_dir: []const u8,
    render_mode: rastcfg.RenderMode,
    render_group_count: u16,
    total_threads: u16,
    frame_batch_size_per_group: u16,
    max_geom_jobs_in_flight_per_group: u16,
    max_geom_workers_per_job: u16,
    geom_scheduling_mode: rastcfg.GeometrySchedulingMode,
    max_raster_workers_per_job: u16,
    hull: rastcfg.SingleRootHullConfig,
    subpixel_center_map: luca.SubPixelCenterMap,
    save_strategy: rastcfg.SaveStrategy,
    disk_save_overlap: bool,
    sample: ?luca.TexSamp,
    sample_mode: ?luca.TexSampMode,
    texture_storage: TextureStorage,
    shader_subset: ShaderSubset,
    mesh_subset: MeshSubset,
    pixels_num: [2]u32,
    sub_sample: u32,
    runs: usize,
    tile_size_override: ?u16 = null,
    distort: DistortMode = .none,
};

pub const DistortMode = enum {
    none,
    mild_barrel,
    brown,
    brownext,
};

pub const TextureStorage = enum {
    u8,
    u16,
};

pub const ShaderSubset = enum {
    paper,
    static_preparation,
    all,
    texture,
    shaderpipe_baseline,
    shaderpipe_compare,
    shaderpipe_multisource,
};

pub const MeshSubset = enum {
    all,
    tri3,
    tri3opt,
    tri3_compare,
};

pub fn defaultBenchArgs(
    default_out_dir: []const u8,
    raster_config: rastcfg.RasterConfig,
) BenchArgs {
    const threading = raster_config.advanced.threading orelse rastcfg.AdvancedThreading{};
    return .{
        .out_dir = default_out_dir,
        .image_out_dir = "",
        .render_mode = raster_config.render_mode,
        .render_group_count = threading.render_group_count orelse 1,
        .total_threads = switch (raster_config.parallel) {
            .auto => 1,
            .serial => 1,
            .threads => |th| th,
        },
        .frame_batch_size_per_group = threading.frame_batch_size_per_group,
        .max_geom_jobs_in_flight_per_group = threading.max_geom_jobs_in_flight_per_group,
        .max_geom_workers_per_job = threading.max_geom_workers_per_job,
        .geom_scheduling_mode = threading.geom_scheduling_mode,
        .max_raster_workers_per_job = threading.max_raster_workers_per_job,
        .hull = raster_config.advanced.solver.oneroot.hull,
        .subpixel_center_map = .per_tile,
        .save_strategy = .memory,
        .disk_save_overlap = raster_config.output.disk_save_overlap,
        .sample = null,
        .sample_mode = null,
        .texture_storage = .u8,
        .shader_subset = .all,
        .mesh_subset = .all,
        .pixels_num = .{ 800, 500 },
        .sub_sample = 2,
        .runs = 10,
        .distort = .none,
    };
}

pub fn parseArgs(
    args: anytype,
    default_out_dir: []const u8,
    raster_config: rastcfg.RasterConfig,
) !BenchArgs {
    return parseArgsWithDefaults(
        args,
        defaultBenchArgs(
            default_out_dir,
            raster_config,
        ),
    );
}

pub fn parseArgsWithDefaults(
    args: anytype,
    defaults: BenchArgs,
) !BenchArgs {
    var bench_args = defaults;
    var total_threads_overridden = false;
    var frame_batch_overridden = false;
    var max_geom_jobs_overridden = false;
    var max_geom_workers_per_job_overridden = false;
    var max_raster_workers_per_job_overridden = false;
    var skip_next = false;
    var positional_arg_count: usize = 0;

    for (args[1..], 1..) |raw_arg, ii| {
        if (skip_next) {
            skip_next = false;
            continue;
        }

        const arg = argToSlice(raw_arg);
        if (std.mem.startsWith(u8, arg, "--")) {
            if (ii + 1 >= args.len) {
                return error.MissingArgumentValue;
            }

            const value = argToSlice(args[ii + 1]);
            skip_next = true;

            if (std.mem.eql(u8, arg, "--data-dir")) {
                bench_args.data_dir = value;
            } else if (std.mem.eql(u8, arg, "--data-suffix")) {
                bench_args.data_suffix = value;
            } else if (std.mem.eql(u8, arg, "--render-mode")) {
                bench_args.render_mode =
                    try parseEnum(rastcfg.RenderMode, value);
            } else if (std.mem.eql(u8, arg, "--render-group-count")) {
                bench_args.render_group_count = try parseInt(u16, value);
            } else if (std.mem.eql(u8, arg, "--total-threads")) {
                bench_args.total_threads = try parseInt(u16, value);
                total_threads_overridden = true;
            } else if (std.mem.eql(u8, arg, "--frame-batch-size-per-group")) {
                bench_args.frame_batch_size_per_group = try parseInt(u16, value);
                frame_batch_overridden = true;
            } else if (std.mem.eql(u8, arg, "--max-geom-jobs-in-flight-per-group")) {
                bench_args.max_geom_jobs_in_flight_per_group = try parseInt(u16, value);
                max_geom_jobs_overridden = true;
            } else if (std.mem.eql(u8, arg, "--max-geom-workers-per-job")) {
                bench_args.max_geom_workers_per_job = try parseInt(u16, value);
                max_geom_workers_per_job_overridden = true;
            } else if (std.mem.eql(u8, arg, "--geom-scheduling-mode")) {
                bench_args.geom_scheduling_mode =
                    try parseEnum(rastcfg.GeometrySchedulingMode, value);
            } else if (std.mem.eql(u8, arg, "--max-raster-workers-per-job")) {
                bench_args.max_raster_workers_per_job = try parseInt(u16, value);
                max_raster_workers_per_job_overridden = true;
            } else if (std.mem.eql(u8, arg, "--hull-mode")) {
                try parseHullMode(&bench_args.hull, value);
            } else if (std.mem.eql(u8, arg, "--hull-fallback")) {
                bench_args.hull.fallback = try parseEnum(rastcfg.AdaptiveHullFallback, value);
            } else if (std.mem.eql(u8, arg, "--nodal-bbox-padding-fraction")) {
                bench_args.hull.nodal_bbox_padding_fraction = try std.fmt.parseFloat(@TypeOf(bench_args.hull.nodal_bbox_padding_fraction), value);
            } else if (std.mem.eql(u8, arg, "--subpixel-center-map")) {
                bench_args.subpixel_center_map =
                    try parseEnum(luca.SubPixelCenterMap, value);
            } else if (std.mem.eql(u8, arg, "--save-strategy")) {
                bench_args.save_strategy =
                    try parseEnum(rastcfg.SaveStrategy, value);
            } else if (std.mem.eql(u8, arg, "--disk-save-overlap")) {
                bench_args.disk_save_overlap = try parseBool(value);
            } else if (std.mem.eql(u8, arg, "--image-out-dir")) {
                bench_args.image_out_dir = value;
            } else if (std.mem.eql(u8, arg, "--sample")) {
                bench_args.sample =
                    try parseEnum(luca.TexSamp, value);
            } else if (std.mem.eql(u8, arg, "--sample-mode")) {
                bench_args.sample_mode =
                    try parseEnum(luca.TexSampMode, value);
            } else if (std.mem.eql(u8, arg, "--texture-storage")) {
                bench_args.texture_storage =
                    try parseEnum(TextureStorage, value);
            } else if (std.mem.eql(u8, arg, "--shader-subset")) {
                bench_args.shader_subset =
                    try parseEnum(ShaderSubset, value);
            } else if (std.mem.eql(u8, arg, "--mesh-subset")) {
                bench_args.mesh_subset =
                    try parseEnum(MeshSubset, value);
            } else if (std.mem.eql(u8, arg, "--out-dir")) {
                bench_args.out_dir = value;
            } else if (std.mem.eql(u8, arg, "--pixels-x")) {
                bench_args.pixels_num[0] = try parseInt(u32, value);
            } else if (std.mem.eql(u8, arg, "--pixels-y")) {
                bench_args.pixels_num[1] = try parseInt(u32, value);
            } else if (std.mem.eql(u8, arg, "--sub-sample")) {
                bench_args.sub_sample = try parseInt(u32, value);
            } else if (std.mem.eql(u8, arg, "--smoke")) {
                bench_args.smoke = try parseBool(value);
            } else if (std.mem.eql(u8, arg, "--runs")) {
                bench_args.runs = try parseInt(usize, value);
            } else if (std.mem.eql(u8, arg, "--distort")) {
                bench_args.distort =
                    try parseEnum(DistortMode, value);
            } else if (std.mem.eql(u8, arg, "--tile-size-override")) {
                bench_args.tile_size_override = try parseInt(u16, value);
            } else {
                return error.UnknownArgument;
            }
        } else {
            if (positional_arg_count != 0) {
                return error.UnknownArgument;
            }
            bench_args.total_threads = try parseInt(u16, arg);
            total_threads_overridden = true;
            positional_arg_count += 1;
        }
    }

    if (bench_args.pixels_num[0] == 0 or bench_args.pixels_num[1] == 0) {
        return error.InvalidPixelsNum;
    }
    if (bench_args.render_group_count == 0) {
        return error.InvalidRenderGroupCount;
    }
    if (bench_args.sub_sample == 0) {
        return error.InvalidSubSample;
    }
    if (bench_args.runs == 0) {
        return error.InvalidRuns;
    }

    if (total_threads_overridden and !max_geom_workers_per_job_overridden) {
        bench_args.max_geom_workers_per_job = bench_args.total_threads;
    }
    if (total_threads_overridden and !max_raster_workers_per_job_overridden) {
        bench_args.max_raster_workers_per_job = bench_args.total_threads;
    }

    return bench_args;
}

pub fn applyRasterConfig(
    base_config: rastcfg.RasterConfig,
    bench_args: BenchArgs,
) rastcfg.RasterConfig {
    var raster_config = base_config;
    raster_config.render_mode = bench_args.render_mode;
    raster_config.parallel = .{ .threads = bench_args.total_threads };
    raster_config.advanced.threading = .{
        .render_group_count = bench_args.render_group_count,
        .frame_batch_size_per_group = bench_args.frame_batch_size_per_group,
        .max_geom_jobs_in_flight_per_group = bench_args.max_geom_jobs_in_flight_per_group,
        .max_geom_workers_per_job = bench_args.max_geom_workers_per_job,
        .geom_scheduling_mode = bench_args.geom_scheduling_mode,
        .max_raster_workers_per_job = bench_args.max_raster_workers_per_job,
    };
    raster_config.advanced.solver.oneroot.hull = bench_args.hull;
    raster_config.advanced.raster.tile_size_override = bench_args.tile_size_override;
    raster_config.save_strategy = bench_args.save_strategy;
    raster_config.output.disk_save_overlap = bench_args.disk_save_overlap;
    return raster_config;
}

fn parseInt(comptime T: type, value: []const u8) !T {
    return std.fmt.parseInt(T, value, 10);
}

fn parseEnum(comptime T: type, value: []const u8) !T {
    return std.meta.stringToEnum(T, value) orelse error.InvalidEnumValue;
}

fn parseBool(value: []const u8) !bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    return error.InvalidBoolValue;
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

test "parse bench args defaults" {
    const args = [_][]const u8{"bench_geom"};
    var raster_config = rastcfg.RasterConfig{
        .render_mode = .offline,
        .parallel = .{ .threads = 3 },
    };
    raster_config.advanced.solver.oneroot.hull.fallback = .convex;
    const bench_args = try parseArgs(
        args[0..],
        "out/geom",
        raster_config,
    );

    try std.testing.expectEqual(
        defaultBenchArgs("out/geom", raster_config),
        bench_args,
    );
}

test "parse bench args named options" {
    const args = [_][]const u8{
        "bench_geom",
        "--render-mode",
        "offline",
        "--render-group-count",
        "2",
        "--total-threads",
        "8",
        "--frame-batch-size-per-group",
        "4",
        "--max-geom-jobs-in-flight-per-group",
        "6",
        "--max-geom-workers-per-job",
        "2",
        "--geom-scheduling-mode",
        "pack",
        "--max-raster-workers-per-job",
        "7",
        "--hull-mode",
        "on_no_fallback",
        "--subpixel-center-map",
        "per_tile",
        "--save-strategy",
        "both",
        "--sample",
        "linear",
        "--sample-mode",
        "direct",
        "--texture-storage",
        "u16",
        "--shader-subset",
        "texture",
        "--mesh-subset",
        "tri3opt",
        "--out-dir",
        "out/custom",
        "--pixels-x",
        "1024",
        "--pixels-y",
        "768",
        "--sub-sample",
        "4",
        "--runs",
        "7",
    };
    const bench_args = try parseArgs(
        args[0..],
        "out/geom",
        rastcfg.RasterConfig{},
    );

    try std.testing.expectEqual(rastcfg.RenderMode.offline, bench_args.render_mode);
    try std.testing.expectEqual(@as(u16, 2), bench_args.render_group_count);
    try std.testing.expectEqual(@as(u16, 8), bench_args.total_threads);
    try std.testing.expectEqual(
        @as(u16, 4),
        bench_args.frame_batch_size_per_group,
    );
    try std.testing.expectEqual(
        @as(u16, 6),
        bench_args.max_geom_jobs_in_flight_per_group,
    );
    try std.testing.expectEqual(
        @as(u16, 2),
        bench_args.max_geom_workers_per_job,
    );
    try std.testing.expectEqual(
        rastcfg.GeometrySchedulingMode.pack,
        bench_args.geom_scheduling_mode,
    );
    try std.testing.expectEqual(
        @as(u16, 7),
        bench_args.max_raster_workers_per_job,
    );
    try std.testing.expectEqual(
        rastcfg.SingleRootHullMode.on_binning_and_pre_newton,
        bench_args.hull.mode,
    );
    try std.testing.expectEqual(
        luca.SubPixelCenterMap.per_tile,
        bench_args.subpixel_center_map,
    );
    try std.testing.expectEqual(
        rastcfg.SaveStrategy.both,
        bench_args.save_strategy,
    );
    try std.testing.expectEqual(
        luca.TexSamp.linear,
        bench_args.sample.?,
    );
    try std.testing.expectEqual(
        luca.TexSampMode.direct,
        bench_args.sample_mode.?,
    );
    try std.testing.expectEqual(
        TextureStorage.u16,
        bench_args.texture_storage,
    );
    try std.testing.expectEqual(
        ShaderSubset.texture,
        bench_args.shader_subset,
    );
    try std.testing.expectEqual(
        MeshSubset.tri3opt,
        bench_args.mesh_subset,
    );
    try std.testing.expectEqualStrings("out/custom", bench_args.out_dir);
    try std.testing.expectEqual([2]u32{ 1024, 768 }, bench_args.pixels_num);
    try std.testing.expectEqual(@as(u8, 4), bench_args.sub_sample);
    try std.testing.expectEqual(@as(usize, 7), bench_args.runs);
}

test "parse bench args rejects obsolete save strategies" {
    const obsolete_names = [_][]const u8{
        "memory_direct_write",
        "memory_per_frame_copy",
        "both_direct_write",
        "both_per_frame_copy",
    };
    for (obsolete_names) |name| {
        const args = [_][]const u8{ "bench_geom", "--save-strategy", name };
        try std.testing.expectError(
            error.InvalidEnumValue,
            parseArgs(args[0..], "out/geom", rastcfg.RasterConfig{}),
        );
    }
}

test "parse bench args legacy thread positional" {
    const args = [_][]const u8{ "bench_geom", "6" };
    const bench_args = try parseArgs(
        args[0..],
        "out/geom",
        rastcfg.RasterConfig{},
    );

    try std.testing.expectEqual(@as(u16, 6), bench_args.total_threads);
    try std.testing.expectEqual(
        @as(u16, 6),
        bench_args.max_geom_workers_per_job,
    );
    try std.testing.expectEqual(
        @as(u16, 6),
        bench_args.max_raster_workers_per_job,
    );
}

test "parse split single-root hull options" {
    const args = [_][]const u8{
        "bench_geom",                    "--hull-mode", "on_binning_only", "--hull-fallback", "convex",
        "--nodal-bbox-padding-fraction", "0.25",
    };
    const parsed = try parseArgs(&args, "out/geom", .{});
    try std.testing.expectEqualDeep(rastcfg.SingleRootHullConfig{
        .mode = .on_binning_only,
        .fallback = .convex,
        .nodal_bbox_padding_fraction = 0.25,
    }, parsed.hull);
}

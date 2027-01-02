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
const lm = @import("luca").lagomath;

const buildconfig = @import("buildconfig.zig");

const meshtypes = @import("meshtypes.zig");

const rasterfrontend = @import("rasterfrontend.zig");
const elemtilebinning = @import("elemtilebinning.zig");
const elemtilebinning_globbuff = @import("elemtilebinning_globbuff.zig");
const meshpipeline = @import("meshpipeline.zig");

const saveoverlap = @import("saveoverlap.zig");
const scalingpolicy = @import("scalingpolicy.zig");
const report = @import("report.zig");
const validateinput = @import("validateinput.zig");

const geometrykernels = @import("geometrykernels.zig");
const rasterengine = @import("rasterengine.zig");
const scratchresolve_globbuff = @import("scratchresolve_globbuff.zig");
const subpxframe_globbuff = @import("subpxframe_globbuff.zig");

const rasterconfig = @import("rasterconfig.zig");
const F = buildconfig.F;

// --------------------------------------------------------------------------------------
// Public Constants & Public Types
// --------------------------------------------------------------------------------------

pub const RasterAdvancedOptions = struct {
    render_groups: union(enum) {
        from_config,
        /// Borrow caller-owned groups, which must stay valid until rendering returns.
        supplied: []const luca.rendergroups.RenderGroup,
    } = .from_config,
    /// Optional benchmark destination in frame-major, camera-minor order.
    bench_capture: ?[]report.FrameBenchCapture = null,
    /// Optional destination for end-to-end stage timings (including sub-tessellation).
    end_to_end_capture: ?*report.EndToEndTimes = null,
};

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

/// Render the scene and return an image batch shaped by `calcAllFramesImageDims`
/// for `.memory` or `.both`; otherwise return `null`. The caller frees the
/// returned `slice` and calls `deinit` with `outer_alloc`.
pub fn raster(
    outer_alloc: std.mem.Allocator,
    user_io: std.Io,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    out_dir_path: ?[]const u8,
) !?lm.NDArray(F) {
    return rasterAdvanced(
        outer_alloc,
        user_io,
        cam_inps,
        meshes,
        config,
        out_dir_path,
        .{},
    );
}

/// Render into caller-owned `images_arr` with the shape from
/// `calcAllFramesImageDims`. Supply it for `.memory` or `.both`, otherwise pass `null`.
pub fn rasterInto(
    outer_alloc: std.mem.Allocator,
    user_io: std.Io,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    out_dir_path: ?[]const u8,
    images_arr: ?*lm.NDArray(F),
) !void {
    try rasterAdvancedInto(
        outer_alloc,
        user_io,
        cam_inps,
        meshes,
        config,
        out_dir_path,
        images_arr,
        .{},
    );
}

pub fn rasterAdvanced(
    outer_alloc: std.mem.Allocator,
    user_io: std.Io,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    out_dir_path: ?[]const u8,
    options: RasterAdvancedOptions,
) !?lm.NDArray(F) {
    try checkSceneCounts(meshes.len, cam_inps.len);

    var managed_groups: ?luca.rendergroups.ManagedRenderGroups = null;
    defer if (managed_groups) |*groups| groups.deinit(outer_alloc);

    const render_groups: []const luca.rendergroups.RenderGroup = switch (options.render_groups) {
        .from_config => blk: {
            const plan = resolveRenderParallelPlan(cam_inps, meshes, config);
            managed_groups = try luca.rendergroups.ManagedRenderGroups.init(
                outer_alloc,
                null,
                plan.total_threads,
                plan.render_group_count,
            );
            break :blk managed_groups.?.groups;
        },
        .supplied => |groups| groups,
    };
    if (render_groups.len == 0) return error.NoRenderGroups;

    const time_start_render = report.timestamp(user_io, config.report_perf);
    const valid_summary = try validateAndSummarise(
        render_groups,
        cam_inps,
        meshes,
        config,
        null,
        false,
        options.bench_capture,
    );

    var images_arr_opt: ?lm.NDArray(F) = null;
    if (config.save_strategy == .memory or config.save_strategy == .both) {
        images_arr_opt = try luca.imageops.initImageBatchArray(
            outer_alloc,
            valid_summary.img_dims,
        );
    }
    errdefer if (images_arr_opt) |*images_arr| {
        outer_alloc.free(images_arr.slice);
        images_arr.deinit(outer_alloc);
    };

    try rasterIntoValidated(
        outer_alloc,
        user_io,
        render_groups,
        cam_inps,
        meshes,
        config,
        out_dir_path,
        if (images_arr_opt) |*images_arr| images_arr else null,
        options.bench_capture,
        options.end_to_end_capture,
        valid_summary,
        time_start_render,
    );

    return images_arr_opt;
}

pub fn rasterAdvancedInto(
    outer_alloc: std.mem.Allocator,
    user_io: std.Io,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    out_dir_path: ?[]const u8,
    images_arr: ?*lm.NDArray(F),
    options: RasterAdvancedOptions,
) !void {
    try checkSceneCounts(meshes.len, cam_inps.len);

    var managed_groups: ?luca.rendergroups.ManagedRenderGroups = null;
    defer if (managed_groups) |*groups| groups.deinit(outer_alloc);

    const render_groups: []const luca.rendergroups.RenderGroup = switch (options.render_groups) {
        .from_config => blk: {
            const plan = resolveRenderParallelPlan(cam_inps, meshes, config);
            managed_groups = try luca.rendergroups.ManagedRenderGroups.init(
                outer_alloc,
                null,
                plan.total_threads,
                plan.render_group_count,
            );
            break :blk managed_groups.?.groups;
        },
        .supplied => |groups| groups,
    };
    if (render_groups.len == 0) return error.NoRenderGroups;

    const time_start_render = report.timestamp(user_io, config.report_perf);
    const valid_summary = try validateAndSummarise(
        render_groups,
        cam_inps,
        meshes,
        config,
        images_arr,
        true,
        options.bench_capture,
    );

    try rasterIntoValidated(
        outer_alloc,
        user_io,
        render_groups,
        cam_inps,
        meshes,
        config,
        out_dir_path,
        images_arr,
        options.bench_capture,
        options.end_to_end_capture,
        valid_summary,
        time_start_render,
    );
}

pub fn getThreadedIo(
    outer_alloc: std.mem.Allocator,
    minimal: std.process.Init.Minimal,
    num_threads: u16,
) std.Io.Threaded {
    // User-facing thread counts include the caller; Zig's limits do not.
    const limit: std.Io.Limit =
        if (num_threads <= 1) .nothing else .limited(num_threads - 1);

    return std.Io.Threaded.init(outer_alloc, .{
        .argv0 = .init(minimal.args),
        .environ = minimal.environ,
        .async_limit = limit,
        .concurrent_limit = limit,
    });
}

/// Return the image batch shape `[camera][frame][channel][row][column]`.
/// Cameras follow input order; channel, row and column extents are their scene-wide maxima.
pub fn calcAllFramesImageDims(
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
) ![5]usize {
    try checkSceneCounts(meshes.len, cam_inps.len);

    var max_pix_num: [2]u32 = .{ 0, 0 };
    for (cam_inps) |camera| {
        const cols, const rows = camera.pixels_num;
        if (cols == 0 or rows == 0) return error.InvalidCameraPixels;
        max_pix_num[0] = @max(max_pix_num[0], cols);
        max_pix_num[1] = @max(max_pix_num[1], rows);
    }

    for (cam_inps) |camera| {
        var compatible = false;
        for (meshes) |mesh| {
            if (luca.shaderops.hasShader(mesh.shaders, camera.render_format)) {
                compatible = true;
            }
        }
        if (!compatible) return error.NoCompatibleShader;
    }

    const num_time = meshpipeline.countFrames(meshes, cam_inps);
    const raw_num_fields = meshpipeline.countOutputFields(meshes, cam_inps);
    const num_fields = raw_num_fields;
    _ = config;

    return .{
        cam_inps.len,
        num_time,
        @as(usize, num_fields),
        max_pix_num[1],
        max_pix_num[0],
    };
}

// --------------------------------------------------------------------------------------
// Internal Implementation Functions
// --------------------------------------------------------------------------------------

pub fn checkSceneCounts(meshes_len: usize, cameras_len: usize) error{ NoMeshes, NoCameras }!void {
    if (meshes_len == 0) return error.NoMeshes;
    if (cameras_len == 0) return error.NoCameras;
}

fn resolveRenderParallelPlan(
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
) scalingpolicy.RenderParallelPlan {
    const num_time = meshpipeline.countFrames(meshes, cam_inps);
    const total_elems = meshpipeline.countMeshInputElems(meshes);

    const workload = scalingpolicy.ParallelWorkload{
        .camera_count = cam_inps.len,
        .frame_count = num_time,
        .element_count = total_elems,
        .render_mode = config.render_mode,
    };

    return scalingpolicy.resolveRenderParallelPlan(
        workload,
        config.parallel,
        config.advanced.threading,
    );
}

fn rasterIntoValidated(
    outer_alloc: std.mem.Allocator,
    user_io: std.Io,
    render_groups: []const luca.rendergroups.RenderGroup,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    out_dir_path: ?[]const u8,
    images_arr: ?*lm.NDArray(F),
    bench_capt: ?[]report.FrameBenchCapture,
    end_to_end_capt: ?*report.EndToEndTimes,
    valid_summary: validateinput.ValidSummary,
    time_start_render: std.Io.Clock.Timestamp,
) !void {
    var out_dir: ?std.Io.Dir = null;
    if (out_dir_path) |path| {
        const cwd = std.Io.Dir.cwd();
        cwd.createDirPath(user_io, path) catch |err| {
            if (err != error.PathAlreadyExists) {
                return err;
            }
        };
        out_dir = try cwd.openDir(user_io, path, .{});
    }
    defer if (out_dir) |*od| od.close(user_io);

    var static_arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer static_arena.deinit();
    const static_alloc = static_arena.allocator();

    const cam_prep_workers: u16 = blk: {
        var total_workers: usize = 0;
        for (render_groups) |group| {
            total_workers += group.workers;
        }
        break :blk @intCast(@max(1, @min(total_workers, std.math.maxInt(u16))));
    };

    const cams = try initCameraPreparedSlice(
        outer_alloc,
        user_io,
        cam_prep_workers,
        cam_inps,
    );
    defer {
        for (cams) |cam_prep| cam_prep.deinit(outer_alloc);
        outer_alloc.free(cams);
    }

    const num_time = valid_summary.num_time;
    const num_fields = valid_summary.raw_num_fields;

    // Preprocess meshes once for all frames: sub-tessellate any mesh with `subtess_divs`.
    const time_start_subtess = report.timestamp(user_io, config.report_perf);
    const effective_meshes = try luca.meshsubtess.preprocessMeshes(static_alloc, meshes);
    const time_end_subtess = report.timestamp(user_io, config.report_perf);

    // Init. static data across all frames - here we reshape uv's once if we have them so
    // we don't need to do this every frames
    const mesh_static = try createMeshStaticSliceFromInput(static_alloc, effective_meshes, cams);
    const camera_meshes = try initCameraMeshSelections(static_alloc, cams, mesh_static);

    // Timing hooks for frame buffer setup, render time and E2E times
    const time_start_frame_buff = report.timestamp(user_io, config.report_perf);
    const time_end_setup = report.timestamp(user_io, config.report_perf);
    var end_to_end_times = report.EndToEndTimes{
        .subtess_time = @floatFromInt(
            time_start_subtess.durationTo(time_end_subtess).raw.nanoseconds,
        ),
        .setup_time = @floatFromInt(
            time_start_render.durationTo(time_end_setup).raw.nanoseconds,
        ),
        .setup_other_time = @floatFromInt(
            time_start_render.durationTo(
                time_start_frame_buff,
            ).raw.nanoseconds,
        ),
        .setup_frame_buff_time = @floatFromInt(
            time_start_frame_buff.durationTo(
                time_end_setup,
            ).raw.nanoseconds,
        ),
    };
    const time_start_dispatch = report.timestamp(user_io, config.report_perf);

    // Dispatch frame jobs to render groups to run the geomtry then raster pipelines
    if (config.render_mode == .in_order) {
        try dispatchFrameJobsInOrder(
            outer_alloc,
            render_groups,
            cams,
            config,
            out_dir,
            out_dir_path,
            num_time,
            num_fields,
            camera_meshes,
            images_arr,
            bench_capt,
        );
    } else {
        try dispatchFrameJobsOffline(
            outer_alloc,
            render_groups,
            cams,
            config,
            out_dir,
            out_dir_path,
            num_time,
            num_fields,
            camera_meshes,
            images_arr,
            bench_capt,
        );
    }

    const time_end_render = report.timestamp(user_io, config.report_perf);
    end_to_end_times.dispatch_time = @floatFromInt(
        time_start_dispatch.durationTo(time_end_render).raw.nanoseconds,
    );
    end_to_end_times.total_time = @floatFromInt(
        time_start_render.durationTo(time_end_render).raw.nanoseconds,
    );
    if (end_to_end_capt) |capt| {
        capt.* = end_to_end_times;
    }

    try report.printRenderSummary(
        user_io,
        cams,
        config,
        num_time,
        config.report_perf,
        end_to_end_times,
        if (bench_capt) |capt| capt else null,
    );
}

fn validateAndSummarise(
    render_groups: []const luca.rendergroups.RenderGroup,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    imgs_arr: ?*lm.NDArray(F),
    require_out_buff: bool,
    bench_capt: ?[]report.FrameBenchCapture,
) !validateinput.ValidSummary {
    return switch (config.validation) {
        .off => validateinput.summariseRenderInpsAssumeValid(
            cam_inps,
            meshes,
            config,
        ),
        .fast => try validateinput.checkRenderInps(
            render_groups,
            cam_inps,
            meshes,
            config,
            imgs_arr,
            require_out_buff,
            bench_capt,
        ),
        .full => blk: {
            const summary = try validateinput.checkRenderInps(
                render_groups,
                cam_inps,
                meshes,
                config,
                imgs_arr,
                require_out_buff,
                bench_capt,
            );
            try luca.validatearrays.checkRenderArrs(meshes);
            break :blk summary;
        },
    };
}

// --------------------------------------------------------------------------------------
// Offline Dispatch Path
// --------------------------------------------------------------------------------------

const FrameJobErrorState = struct {
    mutex: std.atomic.Mutex = .unlocked,
    first_err: ?anyerror = null,

    fn setFirst(
        self: *FrameJobErrorState,
        err: anyerror,
    ) void {
        while (!self.mutex.tryLock()) {
            std.atomic.spinLoopHint();
        }
        defer self.mutex.unlock();
        if (self.first_err == null) {
            self.first_err = err;
        }
    }
};

const OfflineDispatchShared = struct {
    outer_alloc: std.mem.Allocator,
    cameras: []const luca.cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    num_time: usize,
    num_fields: u8,
    camera_meshes: []const []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
    total_scene_elems: usize,
    batch_size: usize,
    next_job: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    err_state: *FrameJobErrorState,
};

fn dispatchFrameJobsOffline(
    outer_alloc: std.mem.Allocator,
    render_groups: []const luca.rendergroups.RenderGroup,
    cameras: []const luca.cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    num_time: usize,
    num_fields: u8,
    camera_meshes: []const []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
) !void {
    var err_state = FrameJobErrorState{};
    var shared = OfflineDispatchShared{
        .outer_alloc = outer_alloc,
        .cameras = cameras,
        .config = config,
        .out_dir = out_dir,
        .out_dir_path = out_dir_path,
        .num_time = num_time,
        .num_fields = num_fields,
        .camera_meshes = camera_meshes,
        .images_arr = images_arr,
        .bench_capture = bench_capture,
        .total_scene_elems = maxCameraMeshElems(camera_meshes),
        .batch_size = if (config.advanced.threading) |threading|
            @max(@as(usize, 1), threading.frame_batch_size_per_group)
        else
            1,
        .err_state = &err_state,
    };

    var threads = try outer_alloc.alloc(std.Thread, render_groups.len -| 1);
    defer outer_alloc.free(threads);

    for (render_groups[1..], 0..) |render_group, ii| {
        threads[ii] = try std.Thread.spawn(
            .{},
            processOfflineRenderGroupThread,
            .{ render_group, &shared },
        );
    }

    processOfflineRenderGroupLoop(render_groups[0], &shared) catch |err| {
        err_state.setFirst(err);
    };

    for (threads) |thread| {
        thread.join();
    }
    if (err_state.first_err) |err| return err;
}

fn processOfflineRenderGroupThread(
    render_group: luca.rendergroups.RenderGroup,
    shared: *OfflineDispatchShared,
) void {
    processOfflineRenderGroupLoop(render_group, shared) catch |err| {
        shared.err_state.setFirst(err);
    };
}

fn processOfflineRenderGroupLoop(
    render_group: luca.rendergroups.RenderGroup,
    shared: *OfflineDispatchShared,
) !void {
    var group_arena = std.heap.ArenaAllocator.init(shared.outer_alloc);
    defer group_arena.deinit();
    const group_alloc = group_arena.allocator();
    const jobs_num = shared.cameras.len * shared.num_time;

    var save_overlap = try saveoverlap.SaveOverlap.initMaybe(
        shared.outer_alloc,
        renderGroupSaveIo(render_group),
        shared.cameras,
        shared.num_fields,
        shared.config,
        saveOverlapEnabled(shared.config),
    );
    defer save_overlap.deinit(shared.outer_alloc);

    const max_batches = @divCeil(jobs_num, shared.batch_size);
    for (0..max_batches) |_| {
        const batch_start = shared.next_job.fetchAdd(
            shared.batch_size,
            .monotonic,
        );
        if (batch_start >= jobs_num) break;

        const batch_end = @min(jobs_num, batch_start + shared.batch_size);
        const batch_len = batch_end - batch_start;
        const job_indices = try group_alloc.alloc(usize, batch_len);
        for (0..batch_len) |ii| {
            job_indices[ii] = batch_start + ii;
        }

        const jobs = try prepareJobBatch(
            group_alloc,
            shared.cameras,
            shared.config,
            shared.out_dir,
            shared.out_dir_path,
            shared.num_fields,
            shared.camera_meshes,
            shared.images_arr,
            shared.bench_capture,
            job_indices,
        );

        try processGeometryBatch(
            group_alloc,
            render_group.io,
            render_group.workers,
            shared.total_scene_elems,
            shared.config,
            jobs,
        );

        try processRasterBatch(
            shared.outer_alloc,
            render_group.io,
            group_alloc,
            render_group.workers,
            shared.config,
            if (save_overlap.enabled()) &save_overlap else null,
            jobs,
        );
        _ = group_arena.reset(.retain_capacity);
    }

    try save_overlap.checkError();
}

// --------------------------------------------------------------------------------------
// In-Order Dispatch Path
// --------------------------------------------------------------------------------------

const InOrderDispatchShared = struct {
    outer_alloc: std.mem.Allocator,
    cameras: []const luca.cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    frame_idx: usize,
    num_fields: u8,
    camera_meshes: []const []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
    total_scene_elems: usize,
    batch_size: usize,
    next_camera: std.atomic.Value(usize) =
        std.atomic.Value(usize).init(0),
    err_state: *FrameJobErrorState,
};

fn dispatchFrameJobsInOrder(
    outer_alloc: std.mem.Allocator,
    render_groups: []const luca.rendergroups.RenderGroup,
    cameras: []const luca.cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    num_time: usize,
    num_fields: u8,
    camera_meshes: []const []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
) !void {
    const total_scene_elems = maxCameraMeshElems(camera_meshes);
    const batch_size: usize = if (config.advanced.threading) |threading|
        @max(@as(usize, 1), threading.frame_batch_size_per_group)
    else
        1;

    for (0..num_time) |frame_idx| {
        var err_state = FrameJobErrorState{};
        var shared = InOrderDispatchShared{
            .outer_alloc = outer_alloc,
            .cameras = cameras,
            .config = config,
            .out_dir = out_dir,
            .out_dir_path = out_dir_path,
            .frame_idx = frame_idx,
            .num_fields = num_fields,
            .camera_meshes = camera_meshes,
            .images_arr = images_arr,
            .bench_capture = bench_capture,
            .total_scene_elems = total_scene_elems,
            .batch_size = batch_size,
            .err_state = &err_state,
        };

        var threads = try outer_alloc.alloc(
            std.Thread,
            render_groups.len -| 1,
        );
        defer outer_alloc.free(threads);

        for (render_groups[1..], 0..) |render_group, ii| {
            threads[ii] = try std.Thread.spawn(
                .{},
                processInOrderRenderGroupThread,
                .{ render_group, &shared },
            );
        }

        processInOrderRenderGroupLoop(render_groups[0], &shared) catch |err| {
            err_state.setFirst(err);
        };

        for (threads) |thread| {
            thread.join();
        }
        if (err_state.first_err) |err| return err;
    }
}

fn processInOrderRenderGroupThread(
    render_group: luca.rendergroups.RenderGroup,
    shared: *InOrderDispatchShared,
) void {
    processInOrderRenderGroupLoop(render_group, shared) catch |err| {
        shared.err_state.setFirst(err);
    };
}

fn processInOrderRenderGroupLoop(
    render_group: luca.rendergroups.RenderGroup,
    shared: *InOrderDispatchShared,
) !void {
    var group_arena = std.heap.ArenaAllocator.init(shared.outer_alloc);
    defer group_arena.deinit();
    const group_alloc = group_arena.allocator();

    var save_overlap = try saveoverlap.SaveOverlap.initMaybe(
        shared.outer_alloc,
        renderGroupSaveIo(render_group),
        shared.cameras,
        shared.num_fields,
        shared.config,
        saveOverlapEnabled(shared.config),
    );
    defer save_overlap.deinit(shared.outer_alloc);

    const max_camera_batches = @divCeil(shared.cameras.len, shared.batch_size);
    for (0..max_camera_batches) |_| {
        const batch_start_camera = shared.next_camera.fetchAdd(
            shared.batch_size,
            .monotonic,
        );
        if (batch_start_camera >= shared.cameras.len) break;

        const batch_end_camera = @min(
            shared.cameras.len,
            batch_start_camera + shared.batch_size,
        );
        const batch_len = batch_end_camera - batch_start_camera;
        const job_indices = try group_alloc.alloc(usize, batch_len);
        for (0..batch_len) |ii| {
            job_indices[ii] =
                shared.frame_idx * shared.cameras.len + batch_start_camera + ii;
        }

        const jobs = try prepareJobBatch(
            group_alloc,
            shared.cameras,
            shared.config,
            shared.out_dir,
            shared.out_dir_path,
            shared.num_fields,
            shared.camera_meshes,
            shared.images_arr,
            shared.bench_capture,
            job_indices,
        );

        try processGeometryBatch(
            group_alloc,
            render_group.io,
            render_group.workers,
            shared.total_scene_elems,
            shared.config,
            jobs,
        );

        try processRasterBatch(
            shared.outer_alloc,
            render_group.io,
            group_alloc,
            render_group.workers,
            shared.config,
            if (save_overlap.enabled()) &save_overlap else null,
            jobs,
        );

        _ = group_arena.reset(.retain_capacity);
    }
    try save_overlap.checkError();
}

// --------------------------------------------------------------------------------------
// Batch Preparation and Wave Scheduling
// --------------------------------------------------------------------------------------

fn prepareJobBatch(
    group_alloc: std.mem.Allocator,
    cameras: []const luca.cameraprojops.CameraPrepared,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    num_fields: u8,
    camera_meshes: []const []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
    job_indices: []const usize,
) ![]PreparedFrameJob {
    const jobs = try group_alloc.alloc(PreparedFrameJob, job_indices.len);

    var all_cameras_share_channels = true;
    for (cameras) |camera| {
        if (camera.render_format.channels() != num_fields) {
            all_cameras_share_channels = false;
            break;
        }
    }
    const can_write_result_direct = images_arr != null and
        luca.cameraprojops.allCamerasSharePixels(cameras) and
        all_cameras_share_channels;

    for (job_indices, 0..) |job_idx, ii| {
        const frame_idx = @divFloor(job_idx, cameras.len);
        const camera_idx = @mod(job_idx, cameras.len);

        jobs[ii] = PreparedFrameJob.init(
            group_alloc,
            .{
                .camera = &cameras[camera_idx],
                .camera_idx = camera_idx,
                .frame_idx = frame_idx,
                .num_fields = cameras[camera_idx].render_format.channels(),
                .config = config,
                .out_dir = out_dir,
                .out_dir_path = out_dir_path,
                .mesh_static = camera_meshes[camera_idx],
                .images_arr = images_arr,
                .bench_capture = bench_capture,
                .cameras_num = cameras.len,
                .can_write_result_direct = can_write_result_direct,
            },
        );
    }

    return jobs;
}

fn assignSpreadGeometryWorkers(
    allocator: std.mem.Allocator,
    group_workers: u16,
    jobs_in_wave: usize,
    max_geom_workers_per_job: u16,
) ![]u16 {
    const assigned = try allocator.alloc(u16, jobs_in_wave);
    @memset(assigned, 0);

    const max_jobs = @min(jobs_in_wave, @as(usize, @max(@as(u16, 1), group_workers)));
    for (0..max_jobs) |ii| {
        assigned[ii] = 1;
    }

    var remaining_workers = @as(usize, @max(@as(u16, 1), group_workers)) - max_jobs;
    while (remaining_workers > 0) {
        var added_any = false;
        for (assigned) |*workers| {
            if (remaining_workers == 0) break;
            if (workers.* < @max(@as(u16, 1), max_geom_workers_per_job)) {
                workers.* += 1;
                remaining_workers -= 1;
                added_any = true;
            }
        }
        if (!added_any) break;
    }

    for (assigned) |*workers| {
        if (workers.* == 0) workers.* = 1;
    }
    return assigned;
}

fn processGeometryWave(
    group_alloc: std.mem.Allocator,
    io: std.Io,
    jobs: []PreparedFrameJob,
    workers_per_job: []const u16,
) !void {
    const AsyncGeometryJob = struct {
        fn run(
            local_group_alloc: std.mem.Allocator,
            local_io: std.Io,
            job: *PreparedFrameJob,
            geom_workers: u16,
            err_state: *FrameJobErrorState,
        ) std.Io.Cancelable!void {
            runGeometryStage(
                local_group_alloc,
                local_io,
                job,
                geom_workers,
            ) catch |err| {
                err_state.setFirst(err);
            };
        }
    };

    var err_state = FrameJobErrorState{};
    var group: std.Io.Group = .init;
    errdefer group.cancel(io);

    const caller_idx = jobs.len - 1;
    for (jobs[0..caller_idx], workers_per_job[0..caller_idx]) |*job, geom_workers| {
        group.async(
            io,
            AsyncGeometryJob.run,
            .{ group_alloc, io, job, geom_workers, &err_state },
        );
    }

    try runGeometryStage(
        group_alloc,
        io,
        &jobs[caller_idx],
        workers_per_job[caller_idx],
    );
    try group.await(io);
    if (err_state.first_err) |err| return err;
}

fn processGeometryBatch(
    group_alloc: std.mem.Allocator,
    io: std.Io,
    group_workers: u16,
    total_scene_elems: usize,
    config: rasterconfig.RasterConfig,
    jobs: []PreparedFrameJob,
) !void {
    const geom_mode = scalingpolicy.resolveGeometrySchedulingMode(
        if (config.advanced.threading) |threading| threading.geom_scheduling_mode else .auto,
        total_scene_elems,
    );

    const max_geom_workers: u16 = if (config.advanced.threading) |threading|
        @max(@as(u16, 1), threading.max_geom_workers_per_job)
    else if (total_scene_elems >=
        scalingpolicy.GEOM_THREADING_ELEMENT_THRESHOLD and group_workers > 1)
        group_workers
    else
        1;

    const spread_jobs_cap: usize = if (config.advanced.threading) |threading|
        @min(
            @as(usize, @max(@as(u16, 1), threading.max_geom_jobs_in_flight_per_group)),
            @as(usize, @max(@as(u16, 1), group_workers)),
        )
    else
        @as(usize, @max(@as(u16, 1), group_workers));

    var wave_start: usize = 0;

    while (wave_start < jobs.len) {
        const jobs_remaining = jobs.len - wave_start;

        const wave_jobs = switch (geom_mode) {
            .spread => @min(jobs_remaining, spread_jobs_cap),
            .pack => @min(@as(usize, 1), jobs_remaining),
            .auto => unreachable,
        };

        const wave_end = wave_start + wave_jobs;
        const wave = jobs[wave_start..wave_end];

        const workers_per_job = switch (geom_mode) {
            .spread => try assignSpreadGeometryWorkers(
                group_alloc,
                group_workers,
                wave.len,
                max_geom_workers,
            ),
            .pack => blk: {
                const assigned = try group_alloc.alloc(u16, 1);
                assigned[0] = @min(
                    @max(@as(u16, 1), group_workers),
                    max_geom_workers,
                );
                break :blk assigned;
            },
            .auto => unreachable,
        };
        defer group_alloc.free(workers_per_job);

        try processGeometryWave(group_alloc, io, wave, workers_per_job);

        wave_start = wave_end;
    }
}

fn processRasterBatch(
    outer_alloc: std.mem.Allocator,
    group_io: std.Io,
    group_alloc: std.mem.Allocator,
    group_workers: u16,
    config: rasterconfig.RasterConfig,
    save_overlap: ?*saveoverlap.SaveOverlap,
    jobs: []PreparedFrameJob,
) !void {
    const group_cap = @max(@as(u16, 1), group_workers);
    const raster_workers = if (config.advanced.threading) |threading|
        @min(group_cap, @max(@as(u16, 1), threading.max_raster_workers_per_job))
    else
        group_cap;

    for (jobs) |*job| {
        defer job.deinit(group_alloc);

        if (save_overlap) |so| {
            try so.runRasterStageAndQueue(
                outer_alloc,
                group_io,
                job,
                raster_workers,
                runRasterStage,
            );
            continue;
        }

        try runRasterAndSaveFrame(
            outer_alloc,
            group_io,
            job,
            raster_workers,
        );
    }
}

// --------------------------------------------------------------------------------------
// Stage Runners
// --------------------------------------------------------------------------------------

const PreparedFrameJob = struct {
    desc: FrameJobDesc,
    arena: std.heap.ArenaAllocator,
    ctx: FrameContext = .{},
    time_start_frame: ?std.Io.Clock.Timestamp = null,

    fn init(
        group_alloc: std.mem.Allocator,
        desc: FrameJobDesc,
    ) PreparedFrameJob {
        return .{
            .desc = desc,
            .arena = std.heap.ArenaAllocator.init(group_alloc),
            .ctx = .{},
            .time_start_frame = null,
        };
    }

    fn deinit(
        self: *PreparedFrameJob,
        group_alloc: std.mem.Allocator,
    ) void {
        self.ctx.deinit(group_alloc, self.desc.config);
        self.arena.deinit();
    }
};

fn runGeometryStage(
    group_alloc: std.mem.Allocator,
    io: std.Io,
    job: *PreparedFrameJob,
    geom_workers: u16,
) !void {
    if (job.time_start_frame == null) {
        job.time_start_frame = report.timestamp(io, job.desc.config.report_perf);
    }

    const arena_alloc = job.arena.allocator();

    const time_start_geo = report.timestamp(io, job.desc.config.report_perf);
    const time_start_pfc = time_start_geo;

    try prepareFrameContext(
        arena_alloc,
        group_alloc,
        &job.desc,
        &job.ctx,
    );

    const time_end_pfc = report.timestamp(io, job.desc.config.report_perf);

    job.ctx.frame_times.prepare_frame_context = @floatFromInt(
        time_start_pfc.durationTo(time_end_pfc).raw.nanoseconds,
    );

    var chunk_exec = luca.parachunkexec.ParaChunkExecutor.init(io, geom_workers);

    var timing = report.GeomTimes{};
    const geo_res = try meshpipeline.prepMeshFrames(
        arena_alloc,
        &chunk_exec,
        scalingpolicy.geometryWorkers(geom_workers),
        job.desc.camera,
        job.desc.config,
        job.desc.frame_idx,
        job.desc.mesh_static,
        job.ctx.frame_meshes,
        &timing,
    );

    job.ctx.frame_times.geom_coord_ops = @floatFromInt(timing.coord_ops);
    job.ctx.frame_times.geom_cull_ops = @floatFromInt(timing.cull_ops);
    job.ctx.frame_times.geom_prep_hulls_shaders = @floatFromInt(
        timing.prep_hulls_shaders,
    );
    job.ctx.frame_times.geom_remap_inds = @floatFromInt(timing.remap_inds);

    for (job.ctx.frame_meshes, 0..) |*fm, ii| {
        job.ctx.prep_meshes[ii] = fm.mesh;
        job.ctx.elem_bboxes_by_mesh[ii] = fm.elem_bboxes;
        job.ctx.root_classes_by_mesh[ii] = fm.root_classes;
        job.ctx.mesh_types[ii] = fm.mesh_type;
        job.ctx.elem_float_bboxes_by_mesh[ii] = fm.elem_float_bboxes;
        job.ctx.elems_in_image_by_mesh[ii] = fm.elems_in_image;
        job.ctx.hull_adaptive_by_mesh[ii] = fm.hull_adaptive;
        job.ctx.hull_multiroot_by_mesh[ii] = fm.hull_multiroot;
    }
    job.ctx.total_elems_num = geo_res.total_elems_num;
    job.ctx.total_elems_in_image = geo_res.total_elems_in_image;
    job.ctx.total_nodes_num = meshpipeline.countStaticMeshNodes(job.desc.mesh_static);

    const time_end_geo = report.timestamp(io, job.desc.config.report_perf);
    job.ctx.frame_times.geometry_prep = @floatFromInt(
        time_start_geo.durationTo(time_end_geo).raw.nanoseconds,
    );

    try sceneTileOverlapBinning(
        arena_alloc,
        io,
        &job.desc,
        &chunk_exec,
        geom_workers,
        &job.ctx,
    );
}

fn sceneTileOverlapBinning(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    job: *const FrameJobDesc,
    chunk_exec: *luca.parachunkexec.ParaChunkExecutor,
    geom_workers: u16,
    ctx: *FrameContext,
) !void {
    const tiles_num_x: usize = try std.math.divCeil(
        usize,
        job.camera.pixels_num[0],
        ctx.actual_tile_size,
    );
    const tiles_num_y: usize = try std.math.divCeil(
        usize,
        job.camera.pixels_num[1],
        ctx.actual_tile_size,
    );

    const time_start_overlap = report.timestamp(io, job.config.report_perf);

    ctx.tiling = if (job.config.advanced.raster.buffer_mode == .tile_local)
        try elemtilebinning.binElemsInSceneTileLoc(
            outer_alloc,
            chunk_exec,
            scalingpolicy.geometryWorkers(geom_workers),
            ctx.actual_tile_size,
            tiles_num_x,
            tiles_num_y,
            @intCast(job.camera.pixels_num[0]),
            @intCast(job.camera.pixels_num[1]),
            job.camera.prep_psf.halo_px,
            ctx.elems_in_image_by_mesh,
            ctx.elem_bboxes_by_mesh,
            ctx.elem_float_bboxes_by_mesh,
            ctx.mesh_types,
            ctx.root_classes_by_mesh,
        )
    else
        try elemtilebinning_globbuff.binElemsInSceneGlobBuff(
            outer_alloc,
            ctx.actual_tile_size,
            @intCast(job.camera.pixels_num[0]),
            @intCast(job.camera.pixels_num[1]),
            0,
            @intCast(job.camera.pixels_num[1]),
            job.camera.prep_psf.halo_px,
            ctx.elems_in_image_by_mesh,
            ctx.elem_bboxes_by_mesh,
            ctx.elem_float_bboxes_by_mesh,
            ctx.mesh_types,
            ctx.root_classes_by_mesh,
        );

    const time_end_overlap = report.timestamp(io, job.config.report_perf);

    ctx.frame_times.tile_overlap = @floatFromInt(
        time_start_overlap.durationTo(time_end_overlap).raw.nanoseconds,
    );
}

fn runRasterStage(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    job: *PreparedFrameJob,
    raster_workers: u16,
) !void {
    const arena_alloc = job.arena.allocator();

    const time_start_fb = report.timestamp(io, job.desc.config.report_perf);
    try prepareFrameBuff(arena_alloc, &job.desc, &job.ctx);
    const time_end_fb = report.timestamp(io, job.desc.config.report_perf);

    job.ctx.frame_times.setup_frame_buff = @floatFromInt(
        time_start_fb.durationTo(time_end_fb).raw.nanoseconds,
    );

    switch (job.desc.config.report_perf) {
        .off => try rasterFrame(
            .off,
            outer_alloc,
            io,
            &job.desc,
            raster_workers,
            &job.ctx,
        ),
        .bench => try rasterFrame(
            .bench,
            outer_alloc,
            io,
            &job.desc,
            raster_workers,
            &job.ctx,
        ),
    }
}

fn runRasterAndSaveFrame(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    job: *PreparedFrameJob,
    raster_workers: u16,
) !void {
    try runRasterStage(
        outer_alloc,
        io,
        job,
        raster_workers,
    );

    const arena_alloc = job.arena.allocator();
    const time_start_save = report.timestamp(io, job.desc.config.report_perf);
    try saveFrame(arena_alloc, io, &job.desc, &job.ctx);
    const time_end_save = report.timestamp(io, job.desc.config.report_perf);

    job.ctx.frame_times.save_frame = @floatFromInt(
        time_start_save.durationTo(time_end_save).raw.nanoseconds,
    );
    job.ctx.frame_times.active_time =
        job.ctx.frame_times.setup_frame_buff +
        job.ctx.frame_times.geometry_prep +
        job.ctx.frame_times.tile_overlap +
        job.ctx.frame_times.raster_loop +
        job.ctx.frame_times.save_frame;

    const time_end_frame = report.timestamp(io, job.desc.config.report_perf);

    job.ctx.frame_times.latency_time = @floatFromInt(
        job.time_start_frame.?.durationTo(time_end_frame).raw.nanoseconds,
    );

    try report.publishFrameResults(
        outer_alloc,
        io,
        job.desc.config,
        job.ctx.actual_tile_size,
        job.desc.camera,
        job.desc.camera_idx,
        job.desc.frame_idx,
        job.desc.cameras_num,
        job.desc.out_dir,
        job.desc.out_dir_path,
        job.desc.bench_capture,
        &job.ctx.report_storage,
        job.ctx.frame_times,
        job.ctx.total_nodes_num,
        job.ctx.total_elems_num,
        job.ctx.total_elems_in_image,
        job.ctx.mesh_types,
    );
}

// --------------------------------------------------------------------------------------
// Private Helpers
// --------------------------------------------------------------------------------------

fn FrameReportPtr(comptime report_mode: rasterconfig.ReportMode) type {
    return *report.LogType(report_mode);
}

fn getFrameReportPtr(
    comptime report_mode: rasterconfig.ReportMode,
    ctx: *FrameContext,
) FrameReportPtr(report_mode) {
    return switch (report_mode) {
        .off => &ctx.report_storage.off,
        .bench => &ctx.report_storage.bench,
    };
}

fn initCameraPreparedSlice(
    allocator: std.mem.Allocator,
    io: std.Io,
    workers_num: u16,
    camera_inputs: []const luca.CameraInput,
) ![]luca.cameraprojops.CameraPrepared {
    const cameras = try allocator.alloc(
        luca.cameraprojops.CameraPrepared,
        camera_inputs.len,
    );
    for (camera_inputs, 0..) |camera_input, cc| {
        cameras[cc] = luca.cameraprojops.CameraPrepared.initParallel(
            allocator,
            io,
            workers_num,
            camera_input,
        ) catch |err| {
            for (0..cc) |pp| cameras[pp].deinit(allocator);
            allocator.free(cameras);
            return err;
        };
    }

    return cameras;
}

fn createMeshStaticSliceFromInput(
    allocator: std.mem.Allocator,
    meshes: []const luca.MeshInput,
    cameras: []const luca.cameraprojops.CameraPrepared,
) ![]meshtypes.MeshStatic {
    const mesh_static = try allocator.alloc(meshtypes.MeshStatic, meshes.len);

    var active_roles = luca.shadertypes.ActiveShaderRoles.empty;
    for (cameras) |camera| {
        active_roles.insert(std.meta.activeTag(camera.render_format));
    }

    for (meshes, 0..) |mesh, ii| {
        mesh_static[ii] = try meshpipeline.createMeshStaticFromInput(allocator, &mesh, active_roles);
        mesh_static[ii].scene_mesh_idx = ii;
    }

    return mesh_static;
}

fn initCameraMeshSelections(
    allocator: std.mem.Allocator,
    cameras: []const luca.cameraprojops.CameraPrepared,
    mesh_static: []const meshtypes.MeshStatic,
) ![]const []const meshtypes.MeshStatic {
    // Return Shape: [camera_idx][compatible_mesh_idx]
    const camera_meshes = try allocator.alloc(
        []const meshtypes.MeshStatic,
        cameras.len,
    );

    for (cameras, 0..) |*camera, cc| {
        for (cameras[0..cc], 0..) |*previous, pp| {
            if (std.meta.eql(previous.render_format, camera.render_format)) {
                camera_meshes[cc] = camera_meshes[pp];
                break;
            }
        } else {
            var count: usize = 0;
            for (mesh_static) |*mesh| {
                if (luca.shaderops.hasShader(mesh.shaders, camera.render_format)) {
                    count += 1;
                }
            }
            if (count == 0) return error.NoCompatibleShader;

            if (count == mesh_static.len) {
                camera_meshes[cc] = mesh_static;
                continue;
            }

            const selected = try allocator.alloc(meshtypes.MeshStatic, count);
            var nn: usize = 0;
            for (mesh_static) |*mesh| {
                if (!luca.shaderops.hasShader(mesh.shaders, camera.render_format)) {
                    continue;
                }
                selected[nn] = mesh.*;
                nn += 1;
            }
            camera_meshes[cc] = selected;
        }
    }

    return camera_meshes;
}

fn maxCameraMeshElems(camera_meshes: []const []const meshtypes.MeshStatic) usize {
    var max_elems: usize = 0;
    for (camera_meshes) |meshes| {
        max_elems = @max(max_elems, meshpipeline.countStaticMeshElems(meshes));
    }
    return max_elems;
}

fn getFrameImageView(
    allocator: std.mem.Allocator,
    images_arr: *lm.NDArray(F),
    camera_idx: usize,
    frame_idx: usize,
) !lm.NDArray(F) {
    return try luca.imageops.frameImageView(
        allocator,
        images_arr,
        camera_idx,
        frame_idx,
    );
}

fn initFrameReportStorage(
    config: rasterconfig.RasterConfig,
) report.FrameReportStorage {
    return switch (config.report_perf) {
        .off => .{ .off = .{} },
        .bench => .{ .bench = .{} },
    };
}

// -------------------------------------------------------------------------------------
// Frame Assembly and Output Helpers
// --------------------------------------------------------------------------------------
const FrameJobDesc = struct {
    camera: *const luca.cameraprojops.CameraPrepared,
    camera_idx: usize,
    frame_idx: usize,
    num_fields: u8,
    config: rasterconfig.RasterConfig,
    out_dir: ?std.Io.Dir,
    out_dir_path: ?[]const u8,
    mesh_static: []const meshtypes.MeshStatic,
    images_arr: ?*lm.NDArray(F),
    bench_capture: ?[]report.FrameBenchCapture,
    cameras_num: usize,
    can_write_result_direct: bool,
    save_slot: ?*saveoverlap.SaveSlot = null,
};

const FrameContext = struct {
    frame_meshes: []meshtypes.MeshFrame = &.{},
    prep_meshes: []?meshtypes.MeshPrepared = &.{},
    elem_bboxes_by_mesh: [][]rasterfrontend.ElemBBox = &.{},
    elem_float_bboxes_by_mesh: []?[]luca.distortbounds.DistortBounds = &.{},
    root_classes_by_mesh: [][]rasterfrontend.ElemRootClass = &.{},
    mesh_types: []luca.MeshType = &.{},
    elems_in_image_by_mesh: []usize = &.{},
    hull_adaptive_by_mesh: []?lm.NDArray(F) = &.{},
    hull_multiroot_by_mesh: []?meshtypes.MultiRootHulls = &.{},
    tiling: ?elemtilebinning.TileElemOverlaps = null,
    total_nodes_num: usize = 0,
    total_elems_num: usize = 0,
    total_elems_in_image: usize = 0,
    actual_tile_size: u16 = 1,

    frame_arr: lm.NDArray(F) = undefined,

    report_storage: report.FrameReportStorage = .{ .off = .{} },
    frame_times: report.FrameTimes = .{},

    fn deinit(_: *FrameContext, _: std.mem.Allocator, _: rasterconfig.RasterConfig) void {}
};

fn prepareFrameContext(
    outer_alloc: std.mem.Allocator,
    group_alloc: std.mem.Allocator,
    input: *const FrameJobDesc,
    ctx: *FrameContext,
) !void {
    _ = group_alloc;
    const use_multiroot = input.config.advanced.solver.mode != .singleroot;
    const scratch_params = scalingpolicy.ScratchSizeParams{
        .fields_num = input.num_fields,
        .use_multiroot = use_multiroot,
        .child_scratch = use_multiroot and
            input.config.advanced.solver.multiroot.patch_certificate == .bernstein_solzhu,
        .psf_mode = input.camera.prep_psf.mode,
    };
    ctx.actual_tile_size = switch (input.config.advanced.raster.buffer_mode) {
        .tile_local => scalingpolicy.tileSizeForConfig(
            input.config.advanced.raster.tile_size_override,
            input.config.advanced.raster.tile_size_min,
            input.config.advanced.raster.tile_size_max,
            input.camera.pixels_num,
            input.camera.sub_sample,
            input.camera.prep_psf.halo_px,
            scratch_params,
        ),
        .global_subpx_full, .global_subpx_stripe => blk: {
            const requested_subpx =
                input.config.advanced.raster.global_subpx_tile_size_override orelse
                input.config.advanced.raster.global_subpx_tile_size_min;
            break :blk @divExact(
                requested_subpx,
                @as(u16, @intCast(input.camera.sub_sample)),
            );
        },
    };

    ctx.report_storage = initFrameReportStorage(input.config);

    const mesh_n = input.mesh_static.len;
    ctx.frame_meshes = try outer_alloc.alloc(meshtypes.MeshFrame, mesh_n);
    ctx.prep_meshes = try outer_alloc.alloc(?meshtypes.MeshPrepared, mesh_n);
    ctx.elem_bboxes_by_mesh = try outer_alloc.alloc([]rasterfrontend.ElemBBox, mesh_n);
    ctx.elem_float_bboxes_by_mesh = try outer_alloc.alloc(?[]luca.distortbounds.DistortBounds, mesh_n);
    ctx.root_classes_by_mesh = try outer_alloc.alloc([]rasterfrontend.ElemRootClass, mesh_n);
    ctx.mesh_types = try outer_alloc.alloc(luca.MeshType, mesh_n);
    ctx.elems_in_image_by_mesh = try outer_alloc.alloc(usize, mesh_n);
    ctx.hull_adaptive_by_mesh = try outer_alloc.alloc(?lm.NDArray(F), mesh_n);
    ctx.hull_multiroot_by_mesh = try outer_alloc.alloc(?meshtypes.MultiRootHulls, mesh_n);
}

fn prepareFrameBuff(
    outer_alloc: std.mem.Allocator,
    input: *const FrameJobDesc,
    ctx: *FrameContext,
) !void {
    const dims = [_]usize{
        @as(usize, input.num_fields),
        input.camera.pixels_num[1],
        input.camera.pixels_num[0],
    };

    if (input.save_slot) |save_slot| {
        ctx.frame_arr = save_slot.frame_arr;
        std.debug.assert(ctx.frame_arr.dims.len == dims.len);
        for (dims, 0..) |dim, ii| {
            if (ii == 0) {
                std.debug.assert(ctx.frame_arr.dims[ii] >= dim);
            } else {
                std.debug.assert(ctx.frame_arr.dims[ii] == dim);
            }
        }
        @memset(ctx.frame_arr.slice, input.camera.background_value);
        return;
    }

    if (input.can_write_result_direct) {
        const images_arr = input.images_arr orelse return error.NoResult;
        ctx.frame_arr = try getFrameImageView(
            outer_alloc,
            images_arr,
            input.camera_idx,
            input.frame_idx,
        );
    } else {
        ctx.frame_arr = try lm.NDArray(F).initFlat(
            outer_alloc,
            dims[0..],
        );
    }

    std.debug.assert(ctx.frame_arr.dims.len == dims.len);
    for (dims, 0..) |dim, ii| {
        std.debug.assert(ctx.frame_arr.dims[ii] == dim);
    }
    @memset(ctx.frame_arr.slice, input.camera.background_value);
}

fn copyFrameToImageBatch(
    background_val: F,
    images_arr: *lm.NDArray(F),
    camera_idx: usize,
    frame_idx: usize,
    frame_arr: *const lm.NDArray(F),
) void {
    std.debug.assert(images_arr.dims.len == 5);
    std.debug.assert(frame_arr.dims.len == 3);
    std.debug.assert(frame_arr.dims[0] <= images_arr.dims[2]);
    std.debug.assert(frame_arr.dims[1] <= images_arr.dims[3]);
    std.debug.assert(frame_arr.dims[2] <= images_arr.dims[4]);

    const dst_base = camera_idx * images_arr.strides[0] + frame_idx * images_arr.strides[1];
    const dst_field_stride = images_arr.strides[2];
    const dst_row_stride = images_arr.strides[3];
    const src_field_stride = frame_arr.strides[0];
    const src_row_stride = frame_arr.strides[1];
    const dst_rows = images_arr.dims[3];
    const dst_cols = images_arr.dims[4];
    const src_rows = frame_arr.dims[1];
    const src_cols = frame_arr.dims[2];

    for (0..frame_arr.dims[0]) |ff| {
        const dst_field_base = dst_base + ff * dst_field_stride;
        const src_field_base = ff * src_field_stride;

        for (0..dst_rows) |rr| {
            const dst_row_base = dst_field_base + rr * dst_row_stride;
            @memset(
                images_arr.slice[dst_row_base .. dst_row_base + dst_cols],
                background_val,
            );
        }

        for (0..src_rows) |rr| {
            const dst_row_base = dst_field_base + rr * dst_row_stride;
            const src_row_base = src_field_base + rr * src_row_stride;
            @memcpy(
                images_arr.slice[dst_row_base .. dst_row_base + src_cols],
                frame_arr.slice[src_row_base .. src_row_base + src_cols],
            );
        }
    }
    for (frame_arr.dims[0]..images_arr.dims[2]) |ff| {
        const dst_field_base = dst_base + ff * dst_field_stride;
        @memset(images_arr.slice[dst_field_base .. dst_field_base + dst_field_stride], background_val);
    }
}

fn rasterFrameTileLoc(
    comptime report_mode: rasterconfig.ReportMode,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    raster_workers: u16,
    ctx: *FrameContext,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
) !void {
    try rasterengine.rasterSceneTileLoc(
        report_mode,
        outer_alloc,
        io,
        ctx_rast,
        ctx_report,
        raster_workers,
        ctx.tiling.?,
        ctx.prep_meshes,
        meshtypes.MeshHulls{
            .hull_adaptive_by_mesh = ctx.hull_adaptive_by_mesh,
            .hull_multiroot_by_mesh = ctx.hull_multiroot_by_mesh,
        },
        &ctx.frame_arr,
    );

    if (report.getBenchLog(report_mode, ctx_report.log)) |bench_log| {
        ctx.frame_times.scratch_resolve = bench_log.resolve_time_ns;
    }
}

fn rasterFrameGlobBuffFull(
    comptime report_mode: rasterconfig.ReportMode,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    frame_job: *const FrameJobDesc,
    raster_workers: u16,
    ctx: *FrameContext,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
) !void {
    report.initGlobalSubpxStats(
        frame_job.config.advanced.raster.buffer_mode,
        frame_job.camera.pixels_num,
        frame_job.camera.sub_sample,
        frame_job.camera.prep_psf.halo_px,
        ctx.actual_tile_size,
        &ctx.frame_times,
    );

    const time_start_buffer_setup = report.timestamp(io, report_mode);
    const sub_samp: usize = @intCast(frame_job.camera.sub_sample);
    const halo_px = frame_job.camera.prep_psf.halo_px;
    const halo_subpx = @as(usize, halo_px) * sub_samp;

    const domain = try subpxframe_globbuff.SubpxFrameDomain.init(
        frame_job.num_fields,
        frame_job.camera.pixels_num,
        frame_job.camera.sub_sample,
        halo_subpx,
    );

    var target = try subpxframe_globbuff.SubpxTarget.init(
        outer_alloc,
        domain,
        -@as(i32, @intCast(halo_subpx)),
        -@as(i32, @intCast(halo_subpx)),
        frame_job.camera.background_value,
    );
    defer target.deinit(outer_alloc);

    ctx.frame_times.global_subpx_times.buffer_setup += @floatFromInt(
        time_start_buffer_setup.durationTo(report.timestamp(io, report_mode)).raw.nanoseconds,
    );

    report.recordGlobalSubpxStats(
        frame_job.camera.pixels_num,
        ctx.actual_tile_size,
        ctx.tiling.?,
        &ctx.frame_times,
    );

    const time_start_tile_raster = report.timestamp(io, report_mode);
    const workers_used = try rasterengine.rasterSceneGlobBuff(
        report_mode,
        outer_alloc,
        io,
        ctx_rast,
        ctx_report,
        raster_workers,
        ctx.tiling.?,
        ctx.prep_meshes,
        meshtypes.MeshHulls{
            .hull_adaptive_by_mesh = ctx.hull_adaptive_by_mesh,
            .hull_multiroot_by_mesh = ctx.hull_multiroot_by_mesh,
        },
        &target,
        &ctx.frame_arr,
    );

    ctx.frame_times.raster_workers_used = @intCast(workers_used);
    ctx.frame_times.global_subpx_times.tile_raster += @floatFromInt(
        time_start_tile_raster.durationTo(report.timestamp(io, report_mode)).raw.nanoseconds,
    );

    const time_start_resolve = report.timestamp(io, report_mode);
    const resolve_workers_used = try scratchresolve_globbuff.resolveGlobBuff(
        outer_alloc,
        io,
        &target,
        frame_job.camera,
        frame_job.camera.background_value,
        &ctx.frame_arr,
        raster_workers,
    );

    ctx.frame_times.resolve_workers_used = @intCast(resolve_workers_used);
    const global_resolve_time_ns: F = @floatFromInt(
        time_start_resolve.durationTo(report.timestamp(io, report_mode)).raw.nanoseconds,
    );
    ctx.frame_times.global_subpx_times.resolve += global_resolve_time_ns;
    ctx.frame_times.scratch_resolve = global_resolve_time_ns;
}

fn rasterFrameGlobBuffStripe(
    comptime report_mode: rasterconfig.ReportMode,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    frame_job: *const FrameJobDesc,
    raster_workers: u16,
    ctx: *FrameContext,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
) !void {
    report.initGlobalSubpxStats(
        frame_job.config.advanced.raster.buffer_mode,
        frame_job.camera.pixels_num,
        frame_job.camera.sub_sample,
        frame_job.camera.prep_psf.halo_px,
        ctx.actual_tile_size,
        &ctx.frame_times,
    );
    var global_resolve_time_ns: F = 0.0;

    const sub_samp: usize = @intCast(frame_job.camera.sub_sample);
    const halo_px = frame_job.camera.prep_psf.halo_px;
    const halo_subpx = @as(usize, halo_px) * sub_samp;
    const image_w_subpx = @as(usize, frame_job.camera.pixels_num[0]) * sub_samp;
    const image_h_subpx = @as(usize, frame_job.camera.pixels_num[1]) * sub_samp;
    const requested_stripe_subpx =
        frame_job.config.advanced.raster.global_subpx_stripe_size_override orelse
        frame_job.config.advanced.raster.global_subpx_stripe_size_min;
    const stripe_subpx: usize = requested_stripe_subpx;
    const first_core_suby_max = @min(image_h_subpx, stripe_subpx);

    const time_start_buffer_setup = report.timestamp(io, report_mode);
    var stripe = try subpxframe_globbuff.SubpxStripe.init(
        outer_alloc,
        frame_job.num_fields,
        image_w_subpx,
        0,
        @intCast(first_core_suby_max),
        halo_subpx,
        halo_subpx,
        frame_job.camera.background_value,
    );
    defer stripe.deinit(outer_alloc);

    ctx.frame_times.global_subpx_times.buffer_setup += @floatFromInt(
        time_start_buffer_setup.durationTo(report.timestamp(io, report_mode)).raw.nanoseconds,
    );

    var core_suby_min: usize = 0;
    while (core_suby_min < image_h_subpx) {
        const core_suby_max = @min(
            image_h_subpx,
            core_suby_min + stripe_subpx,
        );

        const time_start_buffer_plan = report.timestamp(io, report_mode);
        stripe.reset(
            @intCast(core_suby_min),
            @intCast(core_suby_max),
            halo_subpx,
            frame_job.camera.background_value,
        );

        var stripe_tiling: elemtilebinning.TileElemOverlaps = undefined;
        var stripe_tiling_owned = false;
        if (core_suby_min == 0 and core_suby_max == image_h_subpx) {
            stripe_tiling = ctx.tiling.?;
        } else {
            stripe_tiling = try elemtilebinning_globbuff.binElemsInSceneGlobBuff(
                outer_alloc,
                ctx.actual_tile_size,
                @intCast(frame_job.camera.pixels_num[0]),
                @intCast(frame_job.camera.pixels_num[1]),
                @intCast(core_suby_min / sub_samp),
                @intCast(core_suby_max / sub_samp),
                halo_px,
                ctx.elems_in_image_by_mesh,
                ctx.elem_bboxes_by_mesh,
                ctx.elem_float_bboxes_by_mesh,
                ctx.mesh_types,
                ctx.root_classes_by_mesh,
            );
            stripe_tiling_owned = true;
        }

        const time_end_buffer_plan = report.timestamp(io, report_mode);
        ctx.frame_times.global_subpx_times.buffer_setup += @floatFromInt(
            time_start_buffer_plan.durationTo(time_end_buffer_plan).raw.nanoseconds,
        );

        report.recordGlobalSubpxStripeStats(
            frame_job.camera.pixels_num[0],
            ctx.actual_tile_size,
            core_suby_min,
            core_suby_max,
            sub_samp,
            stripe_subpx,
            stripe.target.domain.storage_w_subpx,
            stripe.target.domain.storage_h_subpx,
            stripe_tiling,
            &ctx.frame_times,
        );
        errdefer {
            if (stripe_tiling_owned) {
                outer_alloc.free(stripe_tiling.active_tiles);
                outer_alloc.free(stripe_tiling.overlaps);
            }
        }

        const time_start_tile_raster = report.timestamp(io, report_mode);
        const workers_used = try rasterengine.rasterSceneGlobBuff(
            report_mode,
            outer_alloc,
            io,
            ctx_rast,
            ctx_report,
            raster_workers,
            stripe_tiling,
            ctx.prep_meshes,
            meshtypes.MeshHulls{
                .hull_adaptive_by_mesh = ctx.hull_adaptive_by_mesh,
                .hull_multiroot_by_mesh = ctx.hull_multiroot_by_mesh,
            },
            &stripe.target,
            &ctx.frame_arr,
        );

        ctx.frame_times.raster_workers_used = @max(
            ctx.frame_times.raster_workers_used,
            @as(u16, @intCast(workers_used)),
        );

        const time_end_tile_raster = report.timestamp(io, report_mode);
        ctx.frame_times.global_subpx_times.tile_raster += @floatFromInt(
            time_start_tile_raster.durationTo(time_end_tile_raster).raw.nanoseconds,
        );
        const time_start_resolve = report.timestamp(io, report_mode);

        const resolve_workers_used = try scratchresolve_globbuff.resolveRowsGlobBuff(
            outer_alloc,
            io,
            &stripe.target,
            frame_job.camera,
            frame_job.camera.background_value,
            &ctx.frame_arr,
            core_suby_min / sub_samp,
            core_suby_max / sub_samp,
            raster_workers,
        );

        ctx.frame_times.resolve_workers_used = @max(
            ctx.frame_times.resolve_workers_used,
            @as(u16, @intCast(resolve_workers_used)),
        );

        const time_end_resolve = report.timestamp(io, report_mode);
        global_resolve_time_ns += @floatFromInt(
            time_start_resolve.durationTo(time_end_resolve).raw.nanoseconds,
        );

        ctx.frame_times.global_subpx_times.resolve += @floatFromInt(
            time_start_resolve.durationTo(time_end_resolve).raw.nanoseconds,
        );

        if (stripe_tiling_owned) {
            outer_alloc.free(stripe_tiling.active_tiles);
            outer_alloc.free(stripe_tiling.overlaps);
        }

        core_suby_min = core_suby_max;
    }
    ctx.frame_times.scratch_resolve = global_resolve_time_ns;
}

fn rasterFrame(
    comptime report_mode: rasterconfig.ReportMode,
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    frame_job: *const FrameJobDesc,
    raster_workers: u16,
    ctx: *FrameContext,
) !void {
    const report_ptr = getFrameReportPtr(report_mode, ctx);
    const ctx_report = report.ReportContext(report_mode){ .log = report_ptr };
    const time_start_loop = report.timestamp(io, report_mode);
    ctx.frame_times.raster_workers_requested = raster_workers;
    ctx.frame_times.resolve_workers_requested = raster_workers;

    const ctx_rast = rasterfrontend.RasterContext{
        .camera = frame_job.camera,
        .config = frame_job.config,
        .frame_idx = frame_job.frame_idx,
        .tile_size = ctx.actual_tile_size,
    };
    switch (frame_job.config.advanced.raster.buffer_mode) {
        .tile_local => try rasterFrameTileLoc(
            report_mode,
            outer_alloc,
            io,
            raster_workers,
            ctx,
            ctx_rast,
            ctx_report,
        ),
        .global_subpx_full => try rasterFrameGlobBuffFull(
            report_mode,
            outer_alloc,
            io,
            frame_job,
            raster_workers,
            ctx,
            ctx_rast,
            ctx_report,
        ),
        .global_subpx_stripe => try rasterFrameGlobBuffStripe(
            report_mode,
            outer_alloc,
            io,
            frame_job,
            raster_workers,
            ctx,
            ctx_rast,
            ctx_report,
        ),
    }

    const time_end_loop = report.timestamp(io, report_mode);
    ctx.frame_times.raster_loop = @floatFromInt(
        time_start_loop.durationTo(time_end_loop).raw.nanoseconds,
    );
    if (report.getBenchLog(report_mode, report_ptr)) |bench_log| {
        ctx.frame_times.cam_invert = bench_log.cam_time_ns;
        ctx.frame_times.elem_loop = bench_log.elem_time_ns;
    }
}

fn saveFrame(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    input: *const FrameJobDesc,
    ctx: *FrameContext,
) !void {
    _ = outer_alloc;
    if (input.config.save_strategy == .disk or input.config.save_strategy == .both) {
        try luca.imageio.saveImages(
            io,
            input.out_dir,
            input.camera_idx,
            input.frame_idx,
            input.camera.render_format.channels(),
            &ctx.frame_arr,
            if (input.camera.render_format == .rgb) 3 else 1,
            input.camera.output_files,
            input.config.output_name_format,
        );
    }
    if ((input.config.save_strategy == .memory or
        input.config.save_strategy == .both) and
        !input.can_write_result_direct)
    {
        const images_arr = input.images_arr orelse return error.NoResult;
        copyFrameToImageBatch(
            input.camera.background_value,
            images_arr,
            input.camera_idx,
            input.frame_idx,
            &ctx.frame_arr,
        );
    }
}

fn renderGroupSaveIo(render_group: luca.rendergroups.RenderGroup) std.Io {
    return render_group.save_frame_io orelse render_group.io;
}

fn saveOverlapEnabled(config: rasterconfig.RasterConfig) bool {
    return config.save_strategy == .disk and config.output.disk_save_overlap;
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "experimental speckles render a partial packet through direct and pipe shaders" {
    if (comptime !buildconfig.enable_all_evaluators) return error.SkipZigTest;
    const outer_alloc = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const static_alloc = arena.allocator();

    // The crop lies inside the plate. The last 8-pixel tile has just six SSAA columns.
    const cols = 35;
    const rows = 20;
    const pitch: F = 1.0 / 32.0;
    const width: F = 1.25;
    const height: F = 0.75;
    const cams = try initCameraPreparedSlice(static_alloc, std.testing.io, 1, &.{.{
        .pixels_num = .{ cols, rows },
        .pixels_size = .{ pitch, pitch },
        .pos_world = luca.Vec3F.initSlice(&.{ 0, 0, 2 }),
        .rot_world = luca.Rotation.init(0, 0, 0),
        .roi_cent_world = luca.Vec3F.initZeros(),
        .focal_length = 2,
        .sub_sample = 2,
        .background_value = -1,
    }});
    const config: rasterconfig.RasterConfig = .{
        .save_strategy = .memory,
        .advanced = .{ .raster = .{ .buffer_mode = .tile_local, .tile_size_override = 8 } },
    };
    var coords = [_]F{
        -width / 2, -height / 2, 0,
        width / 2,  -height / 2, 0,
        width / 2,  height / 2,  0,
        -width / 2, height / 2,  0,
    };
    var nodes = [_]usize{ 0, 1, 2, 0, 2, 3 };
    var uv_values = [_]F{ 0, 0, 1, 0, 1, 1, 0, 1 };
    const direct: luca.ShaderMonoInput = .{ .speckle = .{
        .uvs = .{ .nodal = try lm.NDArray(F).init(static_alloc, &uv_values, &.{ 4, 2 }) },
        .params = .{ .perlin = .{ .cell_size = 0.25 } },
        .bits = null,
    } };
    var mock_resources = try luca.speckleops.Resources.init(outer_alloc, .{ .evaluator = .mock });
    defer mock_resources.deinit(outer_alloc);
    var pixels: [rows * cols]F = undefined;
    var image = try lm.NDArray(F).init(static_alloc, &pixels, &.{ 1, 1, 1, rows, cols });

    for ([_]bool{ false, true }) |piped| {
        var input_stages: [1]luca.ShaderPipeStageInput = undefined;
        const mesh = luca.MeshInput{
            .mesh_type = .tri3,
            .coords = luca.Coords.init(&coords, 4),
            .connect = luca.Connect.init(&nodes, 2, 3),
            .disp = null,
            .shaders = if (piped)
                .{ .mono_pipe = luca.shaderops.identityMulti(1, luca.shaderops.monoToPipeSource(direct), &input_stages) }
            else
                .{ .mono_direct = direct },
        };
        const mesh_static = try createMeshStaticSliceFromInput(static_alloc, &.{mesh}, cams);
        const shader = &mesh_static[0].shaders.mono.?;
        try std.testing.expectEqual(piped, shader.* == .pipe);
        // Keep the normally prepared UVs and pipeline layout, substituting only the sampler.
        var mock = switch (shader.*) {
            .direct => |mono| mono.speckle.*,
            .pipe => |pipe| pipe.stages[0].shader.shader.speckle.*,
        };
        mock.resources = mock_resources;
        var stage: [1]luca.shadertypes.ShaderPipeStageStatic = undefined;
        switch (shader.*) {
            .direct => |*mono| mono.speckle = &mock,
            .pipe => |*pipe| {
                stage[0] = pipe.stages[0];
                stage[0].shader.shader.speckle = &mock;
                pipe.stages = &stage;
            },
        }
        const selections = try initCameraMeshSelections(static_alloc, cams, mesh_static);
        @memset(&pixels, std.math.nan(F));
        try dispatchFrameJobsOffline(
            outer_alloc,
            &.{.{ .io = std.testing.io, .workers = 1 }},
            cams,
            config,
            null,
            null,
            1,
            1,
            selections,
            &image,
            null,
        );

        const tol: F = if (F == f32) 2e-5 else 1e-12;
        for (0..rows) |row| for (0..cols) |col| {
            // Projection is one-to-one on the plate; averaging an affine field over SSAA gives the pixel centre.
            const u = 0.5 + (@as(F, @floatFromInt(col)) + 0.5 - @as(F, cols) / 2) * pitch / width;
            const v = 0.5 - (@as(F, @floatFromInt(row)) + 0.5 - @as(F, rows) / 2) * pitch / height;
            errdefer std.debug.print("experimental speckle pixel ({d}, {d}), piped={}\n", .{ col, row, piped });
            try std.testing.expectApproxEqAbs(0.5 * (u + v), pixels[row * cols + col], tol);
        };
    }
}

test "public render and dimension queries reject empty scenes with validation off" {
    const config = rasterconfig.RasterConfig{ .validation = .off, .save_strategy = .memory };
    const outer_alloc = std.testing.allocator;
    const io = std.testing.io;
    // The nonempty input must not be inspected when the other input is empty.
    const mesh: luca.MeshInput = undefined;
    const camera: luca.CameraInput = undefined;
    const cases = [_]struct {
        meshes: []const luca.MeshInput,
        cameras: []const luca.CameraInput,
        err: anyerror,
    }{
        .{ .meshes = &.{mesh}, .cameras = &.{}, .err = error.NoCameras },
        .{ .meshes = &.{}, .cameras = &.{camera}, .err = error.NoMeshes },
        .{ .meshes = &.{}, .cameras = &.{}, .err = error.NoMeshes },
    };
    for (cases) |case| {
        const meshes = case.meshes;
        const cameras = case.cameras;
        try std.testing.expectError(case.err, calcAllFramesImageDims(cameras, meshes, config));
        try std.testing.expectError(case.err, raster(outer_alloc, io, cameras, meshes, config, null));
        try std.testing.expectError(case.err, rasterInto(outer_alloc, io, cameras, meshes, config, null, null));
    }
}

test "dimension query rejects zero camera pixels with validation off" {
    var coords = [_]F{ -0.5, -0.5, 0, 0.5, -0.5, 0, 0, 0.5, 0 };
    var nodes = [_]usize{ 0, 1, 2 };
    const meshes = [_]luca.MeshInput{.{
        .mesh_type = .tri3,
        .coords = luca.Coords.init(&coords, 3),
        .connect = luca.Connect.init(&nodes, 1, 3),
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = .{ .builtin = .constant } } },
    }};
    const camera = luca.CameraInput{
        .pixels_num = .{ 8, 6 },
        .pixels_size = .{ 0.01, 0.01 },
        .pos_world = luca.Vec3F.initSlice(&.{ 0, 0, 1 }),
        .rot_world = luca.Rotation.init(0, 0, 0),
        .roi_cent_world = luca.Vec3F.initZeros(),
        .focal_length = 1,
        .sub_sample = 1,
    };
    var cameras = [_]luca.CameraInput{ camera, camera };
    const config = rasterconfig.RasterConfig{ .validation = .off, .save_strategy = .memory };
    for (0..2) |axis| {
        cameras[1].pixels_num = camera.pixels_num;
        cameras[1].pixels_num[axis] = 0;
        try std.testing.expectError(error.InvalidCameraPixels, calcAllFramesImageDims(cameras[1..], &meshes, config));
        try std.testing.expectError(error.InvalidCameraPixels, calcAllFramesImageDims(&cameras, &meshes, config));
    }
}

test "render group save I/O prefers the supplied override" {
    var groups = try luca.rendergroups.ManagedRenderGroups.init(std.testing.allocator, null, 1, null);
    defer groups.deinit(std.testing.allocator);

    const group = luca.rendergroups.RenderGroup{ .io = std.testing.io, .workers = 1 };
    try std.testing.expectEqual(group.io.userdata, renderGroupSaveIo(group).userdata);

    var overridden = group;
    overridden.save_frame_io = groups.groups[0].io;
    try std.testing.expectEqual(
        groups.groups[0].io.userdata,
        renderGroupSaveIo(overridden).userdata,
    );
}

test "ideal sensor bounds are prepared once per camera with effective halo" {
    const outer_alloc = std.testing.allocator;
    const base_input = luca.CameraInput{
        .pixels_num = .{ 8, 6 },
        .pixels_size = .{ 0.01, 0.01 },
        .pos_world = luca.Vec3F.initSlice(&.{ 0.0, 0.0, 1.0 }),
        .rot_world = luca.Rotation.init(0.0, 0.0, 0.0),
        .roi_cent_world = luca.Vec3F.initZeros(),
        .focal_length = 1.0,
        .sub_sample = 2,
    };
    const undistorted = try luca.cameraprojops.CameraPrepared.init(outer_alloc, base_input);
    defer undistorted.deinit(outer_alloc);
    try std.testing.expect(undistorted.ideal_sensor_bounds == null);

    for ([_]luca.SubPixelCenterMap{ .full_in_mem, .per_tile }) |map_mode| {
        for ([_]?u16{ null, 0, 3 }) |halo_override| {
            var distorted_input = base_input;
            distorted_input.subpixel_center_map = map_mode;
            distorted_input.distort = .{ .brown_con = .{ .k1 = 0.1 } };
            distorted_input.psf = .{ .gaussian = .{
                .sigma_px = 1.0,
                .supp_rad_px = 2.0,
                .halo_px_override = halo_override,
            } };
            const distorted = try luca.cameraprojops.CameraPrepared.init(outer_alloc, distorted_input);
            defer distorted.deinit(outer_alloc);

            const effective_halo = distorted.prep_psf.halo_px;
            const expected = try luca.distortbounds.idealSensorBounds(&distorted, effective_halo);
            try std.testing.expectEqualDeep(expected, distorted.ideal_sensor_bounds.?);
        }
    }
}

test "principal point aligns a known material point after lens distortion" {
    const allocator = std.testing.allocator;
    const cols = 48;
    const rows = 40;
    var coords = [_]F{
        -0.5, -0.5, 0,
        0.5,  -0.5, 0,
        0.5,  0.5,  0,
        -0.5, 0.5,  0,
        0,    -0.5, 0,
        0.5,  0,    0,
        0,    0.5,  0,
        -0.5, 0,    0,
    };
    var nodes = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7 };
    const mesh = luca.MeshInput{
        .mesh_type = .quad8,
        .coords = luca.Coords.init(&coords, 8),
        .connect = luca.Connect.init(&nodes, 1, 8),
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = .{
            .uvs = null,
            .coord_mode = .para,
            .builtin = .linear,
            .params = .{ .settings = .{ .linear = .{ .coeffs = .{ 0.5, 0.5, -0.25 } } } },
        } } },
    };
    const config: rasterconfig.RasterConfig = .{ .save_strategy = .memory };
    const tolerance: F = if (F == f64) 1e-8 else 1e-4;
    for ([_]F{ 0, 4 }) |k1| {
        // At (u,v) = (0.25,-0.25), the normalized raster coordinates are (1/16,1/16).
        const offset = 2 * (1 + k1 * (2.0 / 256.0));
        var cameras = [_]luca.CameraInput{
            .{
                .pixels_num = .{ cols, rows },
                .pixels_size = .{ 1.0 / 32.0, 1.0 / 32.0 },
                .pos_world = luca.Vec3F.initSlice(&.{ 0, 0, 2 }),
                .rot_world = luca.Rotation.init(0, 0, 0),
                .roi_cent_world = luca.Vec3F.initZeros(),
                .focal_length = 1,
                .sub_sample = 1,
                .background_value = -1,
                .distort = if (k1 == 0) .none else .{ .brown_con = .{ .k1 = k1 } },
                .principal_point_px = .{ 20.5 - offset, 18.5 - offset },
            },
            undefined,
        };
        cameras[1] = cameras[0];
        cameras[1].principal_point_px = .{ 27.5 - offset, 14.5 - offset };
        cameras[1].subpixel_center_map = .full_in_mem;
        const images = (try raster(allocator, std.testing.io, &cameras, &.{mesh}, config, null)).?;
        defer images.deinit(allocator);
        defer allocator.free(images.slice);

        try std.testing.expectApproxEqAbs(@as(F, 0.6875), images.get(&.{ 0, 0, 0, 18, 20 }), tolerance);
        try std.testing.expectApproxEqAbs(@as(F, 0.6875), images.get(&.{ 1, 0, 0, 14, 27 }), tolerance);
        var covered: usize = 0;
        for (4..rows) |row| {
            for (0..cols - 7) |col| {
                const base = images.get(&.{ 0, 0, 0, row, col });
                const shifted = images.get(&.{ 1, 0, 0, row - 4, col + 7 });
                try std.testing.expectApproxEqAbs(base, shifted, tolerance);
                if (base != -1) covered += 1;
            }
        }
        try std.testing.expect(covered > 100);
    }
}

test "elem shader renders per-element constants in direct mono and RGB pipe" {
    const allocator = std.testing.allocator;
    var coords = [_]F{
        -1.0, -0.5, 0.0,
        0.0,  -0.5, 0.0,
        0.0,  0.5,  0.0,
        -1.0, 0.5,  0.0,
        1.0,  -0.5, 0.0,
        1.0,  0.5,  0.0,
    };
    var nodes = [_]usize{
        0, 1, 2, 3,
        1, 4, 5, 2,
    };

    var mono_vals = [_]F{
        10.0, 20.0,
        30.0, 40.0,
    };
    const mono_field = luca.Field{
        .array = try lm.NDArray(F).init(allocator, &mono_vals, &.{ 2, 2, 1 }),
        .array_mem = &mono_vals,
    };
    defer mono_field.array.deinit(allocator);

    var rgb_vals = [_]F{
        0.1, 0.2, 0.3,
        0.7, 0.8, 0.9,
    };
    const rgb_field = luca.Field{
        .array = try lm.NDArray(F).init(allocator, &rgb_vals, &.{ 1, 2, 3 }),
        .array_mem = &rgb_vals,
    };
    defer rgb_field.array.deinit(allocator);

    const ch0 = luca.Register{ .kind = .channel, .index = 0 };
    const ch1 = luca.Register{ .kind = .channel, .index = 1 };
    const ch2 = luca.Register{ .kind = .channel, .index = 2 };
    const rgb_stages = [_]luca.ShaderPipeStageInput{
        .{ .shader = .{
            .shader = .{ .elem = .{ .field = rgb_field } },
            .register_dest = ch0,
        } },
    };
    const rgb_out = [_]luca.Register{ ch0, ch1, ch2 };

    const mesh = luca.MeshInput{
        .mesh_type = .quad4,
        .coords = luca.Coords.init(&coords, 6),
        .connect = luca.Connect.init(&nodes, 2, 4),
        .disp = null,
        .shaders = .{
            .mono_direct = .{ .elem = .{
                .field = mono_field,
                .output_gain = 2.0,
                .output_offset = 1.0,
            } },
            .rgb_pipe = .{
                .stages = &rgb_stages,
                .resolver = .{ .identity = &rgb_out },
            },
        },
    };

    const cam_mono = luca.CameraInput{
        .pixels_num = .{ 32, 16 },
        .pixels_size = .{ 1.0 / 32.0, 1.0 / 32.0 },
        .pos_world = luca.Vec3F.initSlice(&.{ 0, 0, 2 }),
        .rot_world = luca.Rotation.init(0, 0, 0),
        .roi_cent_world = luca.Vec3F.initZeros(),
        .focal_length = 1,
        .sub_sample = 2,
        .background_value = -1.0,
        .render_format = .mono,
    };
    var cam_rgb = cam_mono;
    cam_rgb.render_format = .rgb;
    const cameras = [_]luca.CameraInput{ cam_mono, cam_rgb };

    const config: rasterconfig.RasterConfig = .{ .save_strategy = .memory };
    const images = (try raster(
        allocator,
        std.testing.io,
        &cameras,
        &.{mesh},
        config,
        null,
    )).?;
    defer {
        allocator.free(images.slice);
        images.deinit(allocator);
    }

    const tol: F = 1e-6;
    // Left element interior (row 8, col 8), right element interior (row 8, col 24).
    try std.testing.expectApproxEqAbs(@as(F, 21.0), images.get(&.{ 0, 0, 0, 8, 8 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 41.0), images.get(&.{ 0, 0, 0, 8, 24 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 61.0), images.get(&.{ 0, 1, 0, 8, 8 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 81.0), images.get(&.{ 0, 1, 0, 8, 24 }), tol);

    // RGB pipe channels for left and right elements.
    try std.testing.expectApproxEqAbs(@as(F, 0.1), images.get(&.{ 1, 0, 0, 8, 8 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 0.2), images.get(&.{ 1, 0, 1, 8, 8 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 0.3), images.get(&.{ 1, 0, 2, 8, 8 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 0.7), images.get(&.{ 1, 0, 0, 8, 24 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 0.8), images.get(&.{ 1, 0, 1, 8, 24 }), tol);
    try std.testing.expectApproxEqAbs(@as(F, 0.9), images.get(&.{ 1, 0, 2, 8, 24 }), tol);
}

test "angle_avg normal type shades lambertian mesh without error" {
    const allocator = std.testing.allocator;
    var coords = [_]F{
        -0.5, -0.5, 0.0,
        0.5,  -0.5, 0.0,
        0.5,  0.5,  0.0,
        -0.5, 0.5,  0.0,
        0.0,  0.0,  0.2,
    };
    var nodes = [_]usize{
        0, 1, 4,
        1, 2, 4,
        2, 3, 4,
        3, 0, 4,
    };

    const mesh = luca.MeshInput{
        .mesh_type = .tri3,
        .normals = .{ .angle_avg = null },
        .coords = luca.Coords.init(&coords, 5),
        .connect = luca.Connect.init(&nodes, 4, 3),
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = .{
            .coord_mode = .para,
            .builtin = .lambertian_normal_z,
            .params = .{ .settings = .{ .lambertian_normal_z = .{} } },
        } } },
    };

    const camera = luca.CameraInput{
        .pixels_num = .{ 24, 24 },
        .pixels_size = .{ 1.0 / 32.0, 1.0 / 32.0 },
        .pos_world = luca.Vec3F.initSlice(&.{ 0, 0, 2 }),
        .rot_world = luca.Rotation.init(0, 0, 0),
        .roi_cent_world = luca.Vec3F.initZeros(),
        .focal_length = 1,
        .sub_sample = 1,
        .background_value = -1.0,
    };

    const config: rasterconfig.RasterConfig = .{ .save_strategy = .memory };
    const images_angle = (try raster(
        allocator,
        std.testing.io,
        &.{camera},
        &.{mesh},
        config,
        null,
    )).?;
    defer {
        allocator.free(images_angle.slice);
        images_angle.deinit(allocator);
    }

    var mesh_avg = mesh;
    mesh_avg.normals = .{ .avg = null };
    const images_avg = (try raster(
        allocator,
        std.testing.io,
        &.{camera},
        &.{mesh_avg},
        config,
        null,
    )).?;
    defer {
        allocator.free(images_avg.slice);
        images_avg.deinit(allocator);
    }

    var mesh_exact = mesh;
    mesh_exact.normals = .exact;
    const images_exact = (try raster(
        allocator,
        std.testing.io,
        &.{camera},
        &.{mesh_exact},
        config,
        null,
    )).?;
    defer {
        allocator.free(images_exact.slice);
        images_exact.deinit(allocator);
    }

    // Symmetric pyramid: angle_avg matches avg, and differs from flat exact normals.
    const tol: F = 1e-6;
    const center_angle = images_angle.get(&.{ 0, 0, 0, 12, 12 });
    const center_avg = images_avg.get(&.{ 0, 0, 0, 12, 12 });
    const center_exact = images_exact.get(&.{ 0, 0, 0, 12, 12 });
    try std.testing.expect(center_angle != -1.0);
    try std.testing.expectApproxEqAbs(center_avg, center_angle, tol);
    try std.testing.expect(@abs(center_angle - center_exact) > 1e-4);
}

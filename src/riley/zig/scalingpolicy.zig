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
const buildconfig = @import("buildconfig.zig");
const rasterconfig = @import("rasterconfig.zig");

// --------------------------------------------------------------------------------------
// Module Constants
// --------------------------------------------------------------------------------------

const l2_cache_size_bytes = 1024 * 1024;
const l2_safety_margin = 0.8;
const F = buildconfig.F;

fn bytesPerSubpixelForF64() comptime_int {
    return 64;
}

fn bytesPerSubpixelForF32() comptime_int {
    return 36;
}

const bytes_per_subpixel = switch (F) {
    f32 => bytesPerSubpixelForF32(),
    f64 => bytesPerSubpixelForF64(),
    else => @compileError("Only f32 and f64 precision are supported."),
};

const targ_subpx_per_tile: usize = @intFromFloat(
    @as(f64, l2_cache_size_bytes) * l2_safety_margin / bytes_per_subpixel,
);

pub const GEOMETRY_CHUNKS_PER_WORKER: usize = 1;
pub const RASTER_CHUNKS_PER_WORKER: usize = 4;
pub const AUTO_GEOMETRY_SPREAD_ELEMS_THRESHOLD: usize = 1_000_000;
pub const GEOM_THREADING_ELEMENT_THRESHOLD: usize = 1_000_000;

// --------------------------------------------------------------------------------------
// Public Types
// --------------------------------------------------------------------------------------

pub const ParallelWorkload = struct {
    camera_count: usize,
    frame_count: usize,
    element_count: usize,
    render_mode: rasterconfig.RenderMode,
};

pub const RenderParallelPlan = struct {
    total_threads: u16,
    render_group_count: u16,
    frame_batch_size_per_group: u16,
    max_geom_jobs_in_flight_per_group: u16,
    max_geom_workers_per_job: u16,
    geom_scheduling_mode: rasterconfig.GeometrySchedulingMode,
    max_raster_workers_per_job: u16,
};

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

pub fn resolveGeometrySchedulingMode(
    requested_mode: rasterconfig.GeometrySchedulingMode,
    total_scene_elems: usize,
) rasterconfig.GeometrySchedulingMode {
    return switch (requested_mode) {
        .spread, .pack => requested_mode,
        .auto => if (total_scene_elems < AUTO_GEOMETRY_SPREAD_ELEMS_THRESHOLD)
            .spread
        else
            .pack,
    };
}

pub fn maxIndependentRenderJobs(workload: ParallelWorkload) usize {
    return switch (workload.render_mode) {
        .offline => @max(
            @as(usize, 1),
            workload.camera_count *| workload.frame_count,
        ),
        .in_order => @max(
            @as(usize, 1),
            workload.camera_count,
        ),
    };
}

pub fn availableThreadBudget(config: rasterconfig.ParallelConfig) u16 {
    return switch (config) {
        .auto => blk: {
            const cpu_count = std.Thread.getCpuCount() catch 1;
            const clamped = @min(cpu_count, std.math.maxInt(u16));
            break :blk @as(u16, @intCast(@max(1, clamped)));
        },
        .serial => 1,
        .threads => |thread_count| @max(@as(u16, 1), thread_count),
    };
}

pub fn resolveRenderParallelPlan(
    workload: ParallelWorkload,
    parallel_config: rasterconfig.ParallelConfig,
    threading_override: ?rasterconfig.AdvancedThreading,
) RenderParallelPlan {
    const thread_budget = availableThreadBudget(parallel_config);

    const independent_jobs = maxIndependentRenderJobs(workload);

    const jobs_cap = @as(
        u16,
        @intCast(@min(independent_jobs, std.math.maxInt(u16))),
    );

    const auto_render_group_count = @max(
        @as(u16, 1),
        @min(thread_budget, jobs_cap),
    );

    if (threading_override) |adv| {
        const render_group_count = if (adv.render_group_count) |rg|
            @max(@as(u16, 1), @min(rg, thread_budget))
        else
            auto_render_group_count;

        const workers_per_group = thread_budget / render_group_count +
            @as(u16, @intFromBool(thread_budget % render_group_count != 0));

        return .{
            .total_threads = thread_budget,
            .render_group_count = render_group_count,
            .frame_batch_size_per_group = @max(@as(u16, 1), adv.frame_batch_size_per_group),
            .max_geom_jobs_in_flight_per_group = @max(
                @as(u16, 1),
                adv.max_geom_jobs_in_flight_per_group,
            ),
            .max_geom_workers_per_job = @min(
                workers_per_group,
                @max(@as(u16, 1), adv.max_geom_workers_per_job),
            ),
            .geom_scheduling_mode = resolveGeometrySchedulingMode(
                adv.geom_scheduling_mode,
                workload.element_count,
            ),
            .max_raster_workers_per_job = @min(
                workers_per_group,
                @max(@as(u16, 1), adv.max_raster_workers_per_job),
            ),
        };
    }

    const render_group_count = auto_render_group_count;

    const workers_per_group = thread_budget / render_group_count +
        @as(u16, @intFromBool(thread_budget % render_group_count != 0));

    const max_geom_workers_per_job = if (workload.element_count >=
        GEOM_THREADING_ELEMENT_THRESHOLD and workers_per_group > 1)
        workers_per_group
    else
        1;

    const max_raster_workers_per_job = workers_per_group;

    return .{
        .total_threads = thread_budget,
        .render_group_count = render_group_count,
        .frame_batch_size_per_group = 1,
        .max_geom_jobs_in_flight_per_group = 1,
        .max_geom_workers_per_job = max_geom_workers_per_job,
        .geom_scheduling_mode = resolveGeometrySchedulingMode(
            .auto,
            workload.element_count,
        ),
        .max_raster_workers_per_job = max_raster_workers_per_job,
    };
}

pub fn frameBatchSize(
    frames_in_flight: u16,
    jobs_num: usize,
) usize {
    return @min(@as(usize, frames_in_flight), jobs_num);
}

pub const ScratchSizeParams = struct {
    fields_num: u8 = 1,
    use_multiroot: bool = false,
    child_scratch: bool = false,
    psf_mode: luca.cameramodels.PreparedPSFMode = .identity_fast,
};

pub fn filterTmpCols(
    subpx_tile_size: usize,
    core_tile_size: usize,
    sub_sample: u32,
    psf_mode: luca.cameramodels.PreparedPSFMode,
) usize {
    if (psf_mode == .identity_fast) {
        return 0;
    }
    if (comptime buildconfig.psf_resolve_strat == .integrated) {
        if (sub_sample > 1) {
            return switch (psf_mode) {
                .separable => core_tile_size * subpx_tile_size,
                .nonseparable, .identity_fast => 0,
            };
        }
    }
    return subpx_tile_size * subpx_tile_size;
}

pub fn estimateTileScratchBytesForTile(
    subpx_tile_size: usize,
    core_tile_size: usize,
    sub_sample: u32,
    params: ScratchSizeParams,
) usize {
    const subpx_total = subpx_tile_size * subpx_tile_size;
    const filter_cols = filterTmpCols(
        subpx_tile_size,
        core_tile_size,
        sub_sample,
        params.psf_mode,
    );
    if (comptime buildconfig.config.simd == .off) {
        const inv_z_b = subpx_total * @sizeOf(F);
        const img_b = subpx_total * @as(usize, params.fields_num) * @sizeOf(F);
        const filter_b = filter_cols * @as(usize, params.fields_num) * @sizeOf(F);
        const ideal_b = subpx_total * 2 * @sizeOf(F);
        const row_b = subpx_tile_size * 2 * @sizeOf(usize);
        return inv_z_b + img_b + filter_b + ideal_b + row_b;
    }

    const S = buildconfig.SimdWidth;
    const padded = std.mem.alignForward(usize, subpx_total, S);
    const padded_s = padded + S;
    const fields_u: usize = @as(usize, params.fields_num);

    const inv_z_b = padded_s * @sizeOf(F);
    const img_b = padded_s * fields_u * @sizeOf(F);
    const filter_padded_s = if (filter_cols > 0)
        std.mem.alignForward(usize, filter_cols, S) + S
    else
        0;
    const filter_b = filter_padded_s * fields_u * @sizeOf(F);
    const ideal_b = padded_s * 2 * @sizeOf(F);
    const row_b = subpx_tile_size * 2 * @sizeOf(usize);

    const deferred_b = if (params.use_multiroot)
        padded_s * (@sizeOf(bool) + 2 * @sizeOf(F))
    else
        0;

    const multi_b = if (params.use_multiroot)
        padded * (@sizeOf(F) + @sizeOf(u32))
    else
        0;
    const cert_b = if (F == f64 and params.child_scratch) padded else 0;

    return inv_z_b + img_b + filter_b + ideal_b + row_b +
        deferred_b + multi_b + cert_b;
}

pub fn estimateTileScratchBytes(
    subpx_tile_size: usize,
    params: ScratchSizeParams,
) usize {
    return estimateTileScratchBytesForTile(subpx_tile_size, subpx_tile_size, 1, params);
}

pub fn tileSizeForConfig(
    tile_size_override: ?u16,
    tile_size_min: u16,
    tile_size_max: u16,
    pixels_num: [2]u32,
    sub_sample: u32,
    halo_px: u16,
    params: ScratchSizeParams,
) u16 {
    if (tile_size_override) |tile_size| {
        return tile_size;
    }

    const min_sensor_dim = @max(
        @as(u32, 1),
        @min(pixels_num[0], pixels_num[1]),
    );
    const sensor_cap: u16 = @intCast(@min(min_sensor_dim, std.math.maxInt(u16)));
    const policy_max: u16 = if (halo_px == 0) 32 else 64;
    const max_tile_size = @min(@max(@as(u16, 1), tile_size_max), @min(sensor_cap, policy_max));

    const sub_samp: usize = @max(
        @as(usize, 1),
        @as(usize, @intCast(sub_sample)),
    );

    const base_min_tile = @max(@as(u16, 1), tile_size_min);
    const halo_floor: u16 = if (halo_px > 0 and sub_samp <= 4) 32 else 1;
    const min_tile_size = @min(max_tile_size, @max(base_min_tile, halo_floor));
    const l2_budget: usize = @intFromFloat(
        @as(f64, l2_cache_size_bytes) * l2_safety_margin,
    );

    var tile_size = max_tile_size;
    while (tile_size > min_tile_size) {
        const tile_size_u: usize = @intCast(tile_size);
        const eff_tile_size_u = tile_size_u + 2 * @as(usize, halo_px);
        const subpx_tile_size = eff_tile_size_u * sub_samp;
        if (estimateTileScratchBytesForTile(
            subpx_tile_size,
            tile_size_u,
            sub_sample,
            params,
        ) <= l2_budget) {
            break;
        }
        tile_size = @max(min_tile_size, tile_size / 2);
    }

    return tile_size;
}

pub fn tileSize(
    tile_size_override: ?u16,
    tile_size_min: u16,
    tile_size_max: u16,
    pixels_num: [2]u32,
    sub_sample: u32,
    halo_px: u16,
) u16 {
    return tileSizeForConfig(
        tile_size_override,
        tile_size_min,
        tile_size_max,
        pixels_num,
        sub_sample,
        halo_px,
        .{},
    );
}

pub fn geometryWorkers(
    geom_workers: u16,
) usize {
    return @as(usize, @max(@as(u16, 1), geom_workers));
}

pub fn geometryNodeChunkSize(
    nodes_num: usize,
    workers_num: usize,
) usize {
    return chunkSize(nodes_num, workers_num, GEOMETRY_CHUNKS_PER_WORKER);
}

pub fn geometryElemChunkSize(
    elems_num: usize,
    workers_num: usize,
) usize {
    return chunkSize(elems_num, workers_num, GEOMETRY_CHUNKS_PER_WORKER);
}

pub fn geometryVisibleChunkSize(
    elems_in_image: usize,
    workers_num: usize,
) usize {
    return chunkSize(
        elems_in_image,
        workers_num,
        GEOMETRY_CHUNKS_PER_WORKER,
    );
}

pub fn tilingChunkSize(
    elems_num: usize,
    workers_num: usize,
) usize {
    return chunkSize(elems_num, workers_num, GEOMETRY_CHUNKS_PER_WORKER);
}

pub fn rasterWorkers(
    requested_workers: u16,
    active_tiles_num: usize,
) usize {
    if (active_tiles_num == 0) {
        return 1;
    }

    const requested_workers_u16 = @max(@as(u16, 1), requested_workers);
    const tile_cap = @as(
        u16,
        @intCast(@min(active_tiles_num, std.math.maxInt(u16))),
    );
    return @as(usize, @min(requested_workers_u16, tile_cap));
}

pub fn rasterGrainSize(
    active_tiles_num: usize,
    workers_num: usize,
) usize {
    return chunkSize(
        active_tiles_num,
        workers_num,
        RASTER_CHUNKS_PER_WORKER,
    );
}

fn chunkSize(
    dom_len: usize,
    workers_num: usize,
    chunks_per_worker: usize,
) usize {
    // Even an empty domain needs a positive chunk size.
    if (dom_len == 0) {
        return 1;
    }

    const actual_workers = @max(@as(usize, 1), workers_num);
    const chunk_count = @max(
        @as(usize, 1),
        actual_workers * chunks_per_worker,
    );
    return @divCeil(dom_len, chunk_count);
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "chunkSize rounds up without overflowing the domain length" {
    const max_len = std.math.maxInt(usize);
    try std.testing.expectEqual(max_len / 2 + 1, chunkSize(max_len, 1, 2));
    try std.testing.expectEqual(@as(usize, 1), chunkSize(0, 1, 2));
}

test "resolveGeometrySchedulingMode uses explicit modes unchanged" {
    try std.testing.expectEqual(
        rasterconfig.GeometrySchedulingMode.spread,
        resolveGeometrySchedulingMode(.spread, 1),
    );
    try std.testing.expectEqual(
        rasterconfig.GeometrySchedulingMode.pack,
        resolveGeometrySchedulingMode(.pack, 1),
    );
}

test "resolveGeometrySchedulingMode auto prefers spread for smaller scenes" {
    try std.testing.expectEqual(
        rasterconfig.GeometrySchedulingMode.spread,
        resolveGeometrySchedulingMode(
            .auto,
            AUTO_GEOMETRY_SPREAD_ELEMS_THRESHOLD - 1,
        ),
    );
}

test "resolveGeometrySchedulingMode auto prefers pack for larger scenes" {
    try std.testing.expectEqual(
        rasterconfig.GeometrySchedulingMode.pack,
        resolveGeometrySchedulingMode(
            .auto,
            AUTO_GEOMETRY_SPREAD_ELEMS_THRESHOLD,
        ),
    );
}

test "resolveRenderParallelPlan single job serial" {
    const workload = ParallelWorkload{
        .camera_count = 1,
        .frame_count = 1,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .serial, null);
    try std.testing.expectEqual(@as(u16, 1), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 1), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan single job 16 threads" {
    const workload = ParallelWorkload{
        .camera_count = 1,
        .frame_count = 1,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 16 }, null);
    try std.testing.expectEqual(@as(u16, 16), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 1), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(@as(u16, 16), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan 8 jobs 16 threads offline" {
    const workload = ParallelWorkload{
        .camera_count = 2,
        .frame_count = 4,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 16 }, null);
    try std.testing.expectEqual(@as(u16, 16), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 8), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(@as(u16, 2), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan reports largest remainder group" {
    const workload = ParallelWorkload{
        .camera_count = 1,
        .frame_count = 3,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 7 }, null);
    try std.testing.expectEqual(@as(u16, 3), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 3), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan 20 jobs 16 threads offline" {
    const workload = ParallelWorkload{
        .camera_count = 2,
        .frame_count = 10,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 16 }, null);
    try std.testing.expectEqual(@as(u16, 16), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 16), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(@as(u16, 1), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan in_order limits concurrency to cameras" {
    const workload = ParallelWorkload{
        .camera_count = 2,
        .frame_count = 10,
        .element_count = 100,
        .render_mode = .in_order,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 16 }, null);
    try std.testing.expectEqual(@as(u16, 16), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 2), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 8), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan large geometry enables geom workers" {
    const workload = ParallelWorkload{
        .camera_count = 1,
        .frame_count = 1,
        .element_count = 1_500_000,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(workload, .{ .threads = 8 }, null);
    try std.testing.expectEqual(@as(u16, 8), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(@as(u16, 8), resolved.max_raster_workers_per_job);
}

test "resolveRenderParallelPlan respects explicit AdvancedThreading overrides" {
    const workload = ParallelWorkload{
        .camera_count = 2,
        .frame_count = 10,
        .element_count = 100,
        .render_mode = .offline,
    };
    const resolved = resolveRenderParallelPlan(
        workload,
        .{ .threads = 12 },
        .{
            .render_group_count = 2,
            .frame_batch_size_per_group = 4,
            .max_geom_jobs_in_flight_per_group = 3,
            .max_geom_workers_per_job = 2,
            .geom_scheduling_mode = .pack,
            .max_raster_workers_per_job = 5,
        },
    );
    try std.testing.expectEqual(@as(u16, 12), resolved.total_threads);
    try std.testing.expectEqual(@as(u16, 2), resolved.render_group_count);
    try std.testing.expectEqual(@as(u16, 4), resolved.frame_batch_size_per_group);
    try std.testing.expectEqual(@as(u16, 3), resolved.max_geom_jobs_in_flight_per_group);
    try std.testing.expectEqual(@as(u16, 2), resolved.max_geom_workers_per_job);
    try std.testing.expectEqual(rasterconfig.GeometrySchedulingMode.pack, resolved.geom_scheduling_mode);
    try std.testing.expectEqual(@as(u16, 5), resolved.max_raster_workers_per_job);
}

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;

// --------------------------------------------------------------------------------------
// Public Constants & Public Types
// --------------------------------------------------------------------------------------

/// Top-level rendering options: scheduling, output, validation, reporting, and advanced
/// tuning.
pub const RasterConfig = struct {
    pub const default_output_name_format =
        "cam{camera}_frame{frame}_field{field}";

    // Core rendering behaviour.
    render_mode: RenderMode = .offline,

    // Common parallel resource control.
    parallel: ParallelConfig = .auto,

    // Common output behaviour.
    save_strategy: SaveStrategy = .memory,
    output_name_format: []const u8 = default_output_name_format,

    // Sub-configuration groups.
    output: OutputConfig = .{},
    report_perf: ReportMode = .off,
    report_console: bool = false,
    validation: ValidateInput = .fast,

    // Deep implementation tuning.
    advanced: AdvancedConfig = .{},
};

/// Render thread budget: infer it from the machine, render serially, or supply a budget.
pub const ParallelConfig = union(enum) {
    auto,
    serial,
    threads: u16,
};

/// Controls disk-write overlap and the number of frame buffers available for saving.
pub const OutputConfig = struct {
    disk_save_overlap: bool = false,
    save_frame_buff_count: usize = buildconfig.SaveFrameBuffCount,
};

/// Groups raster, lens-distortion, geometry-solver, and optional explicit threading tuning.
pub const AdvancedConfig = struct {
    raster: RasterTuning = .{},
    distortion: DistortionTuning = .{},
    solver: SolverTuning = .{},
    /// When `null`, Riley infers render groups, batching, and worker counts from
    /// `RasterConfig.parallel` and the scene workload. When non-null, these settings
    /// control the scheduler directly.
    threading: ?AdvancedThreading = null,
};

/// Direct low-level control over render-group topology, frame batching, and per-stage
/// worker limits. Used only when `RasterConfig.advanced.threading` is non-null.
pub const AdvancedThreading = struct {
    /// Optional explicit render-group count (must be >= 1 when set). When `null`,
    /// Riley infers the group count from `RasterConfig.parallel` and the workload.
    render_group_count: ?u16 = null,
    /// Maximum number of frame-camera jobs assigned to one render-group batch.
    frame_batch_size_per_group: u16 = 1,
    /// Maximum number of geometry jobs a render group may have active at once.
    max_geom_jobs_in_flight_per_group: u16 = 1,
    /// Maximum number of workers a single geometry job may use internally.
    max_geom_workers_per_job: u16 = 1,
    /// Policy for distributing render-group workers across geometry jobs.
    geom_scheduling_mode: GeometrySchedulingMode = .auto,
    /// Maximum number of workers the active raster job in a render group may use.
    max_raster_workers_per_job: u16 = 1,
};

/// Overrides or bounds the automatically chosen tile, stripe, and raster buffer settings.
pub const RasterTuning = struct {
    tile_size_override: ?u16 = null,
    tile_size_min: u16 = 1,
    tile_size_max: u16 = 256,
    buffer_mode: BufferMode = .tile_local,
    global_subpx_tile_size_override: ?u16 = null,
    global_subpx_tile_size_min: u16 = 64,
    global_subpx_tile_size_max: u16 = 1024,
    global_subpx_stripe_size_override: ?u16 = null,
    global_subpx_stripe_size_min: u16 = 256,
    global_subpx_stripe_size_max: u16 = 4096,
    raster_halo_px_override: ?u16 = null,
};

/// Controls spacing, in pixels, between samples along edges used to bound distorted
/// geometry.
pub const DistortionTuning = struct {
    edge_spacing_px: F = 1.0,
};

/// Separate tuning for elements classified as single-root or potentially multi-root under
/// projection.
pub const SolverTuning = struct {
    mode: SolverMode = .multiroot_fast,
    oneroot: SolverTuningOneRoot = .{},
    multiroot: SolverTuningMultiroot = .{},
};

/// Hull, edge-function, and Newton-seed policies for the single-root path.
pub const SolverTuningOneRoot = struct {
    hull: SingleRootHullConfig = .{},
    edge_fun_mode: EdgeFunMode = .on_the_fly,
    newton_seed_mode: NewtonSeedMode = .centroid,
    newton_seed_reuse: NewtonSeedReuse = .off,
};

/// Edge-function and search-recovery policies for the potentially multi-root path.
pub const SolverTuningMultiroot = struct {
    patch_certificate: MultirootPatchCertificate = .bernstein_solzhu,
    edge_fun_mode: EdgeFunMode = .pre_calc,
};

pub fn multirootProgressRule(mode: SolverMode) ?NewtonProgress {
    if (buildconfig.F != f64 or buildconfig.default_simd != .on or
        buildconfig.config.newton_solver_mode != .fast) return null;
    return if (mode == .multiroot_robust) .{} else null;
}

pub const NewtonProgress = struct {
    guaranteed_iters: u8 = 16,
    checkpoint_window: u8 = 8,
    min_improvement: F = 0.25,
};

pub const MultirootPatchCertificate = enum {
    bernstein,
    bernstein_solzhu,
};

/// Selects whether edge functions are evaluated on demand or precomputed.
pub const EdgeFunMode = enum {
    on_the_fly,
    pre_calc,
};

pub const SolverMode = enum {
    singleroot,
    multiroot_fast,
    multiroot_robust,
};

/// Input-validation level, from disabled through fast checks to full validation.
pub const ValidateInput = enum(u32) {
    off = 0,
    fast = 1,
    full = 2,
};

/// Subpixel raster storage: tile-local scratch, a full-frame buffer, or a stripe buffer.
pub const BufferMode = enum {
    tile_local,
    global_subpx_full,
    global_subpx_stripe,
};

/// Frame scheduling policy: process frames in time order or allow offline scheduling across
/// frames.
pub const RenderMode = enum {
    in_order,
    offline,
};

pub const GeometrySchedulingMode = enum {
    spread,
    pack,
    auto,
};

/// Selects whether rendered images go to disk, memory, both, or neither.
pub const SaveStrategy = enum {
    disk,
    memory,
    both,
    none,
};

/// Selects whether to collect benchmark timings and counters.
pub const ReportMode = enum {
    off,
    bench,
};

pub const SingleRootHullMode = enum {
    off,
    on_binning_only,
    on_binning_and_pre_newton,
};

pub const AdaptiveHullFallback = enum {
    none,
    convex,
};

pub const SingleRootHullConfig = struct {
    mode: SingleRootHullMode = .on_binning_and_pre_newton,
    fallback: AdaptiveHullFallback = .none,
    nodal_bbox_padding_fraction: F = 0.15,
};

/// Selects the centroid or hull-based initial seed for single-root Newton iteration.
pub const NewtonSeedMode = enum {
    centroid,
    hull,
};

/// Controls whether the single-root solver can reuse its last converged seed.
pub const NewtonSeedReuse = enum {
    off,
    last_conv,
};

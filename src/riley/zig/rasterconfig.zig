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

/// Groups raster, lens-distortion, and geometry-solver tuning options.
pub const AdvancedConfig = struct {
    raster: RasterTuning = .{},
    distortion: DistortionTuning = .{},
    solver: SolverTuning = .{},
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
    mode: MultirootSolverMode = .fast,
    edge_fun_mode: EdgeFunMode = .pre_calc,
    patch_certificate: MultirootPatchCertificate = .bernstein,
    depth_pruning: MultirootDepthPruning = .off,
    multiroot_backface: MultirootBackface = .visible,
    seed_order: MultirootSeedOrder = .s3,
    robust_partition: MultirootRobustPartition = .two_by_two,

    pub fn robustPartition(self: SolverTuningMultiroot) MultirootRobustPartition {
        if (self.mode != .robust) return .two_by_two;
        if (F != f64 and self.robust_partition == .four_by_four_adaptive) return .four_by_four;
        return self.robust_partition;
    }

    pub fn fastSeedOrder(self: SolverTuningMultiroot) MultirootSeedOrder {
        return if (F == f64 and self.mode == .fast) self.seed_order else .s0;
    }
};

/// Robust partition and optional fine child-centre recovery bank.
pub const MultirootRobustPartition = enum {
    two_by_two,
    four_by_four,
    four_by_four_with_seeds,
    four_by_four_adaptive,

    pub fn leafCount(self: MultirootRobustPartition) usize {
        return if (self == .two_by_two) 4 else 16;
    }
};

/// Fast multiroot seed experiments. Robust always uses the S0 order.
pub const MultirootSeedOrder = enum { s0, s1, s2, s3, s4, s5 };

/// Element-local depth pruning after a hit in an injective child.
pub const MultirootDepthPruning = enum { off, patch_bounds };

/// Visibility of the nearest geometric root on a multiroot element.
pub const MultirootBackface = enum { invisible, visible };

/// Element facing uses Bernstein bounds. Child patches optionally certify injectivity.
pub const MultirootPatchCertificate = enum { bernstein, bernstein_solzhu, bernstein_jac };

/// Selects whether edge functions are evaluated on demand or precomputed.
pub const EdgeFunMode = enum {
    on_the_fly,
    pre_calc,
};

/// In f64, fast defaults to hull-first S3. Robust uses the centroid-first order.
/// Both modes select the nearest geometric root before applying backface visibility.
pub const MultirootSolverMode = enum {
    fast,
    robust,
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

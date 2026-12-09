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
    mode: SolverMode = .multiroot_robust,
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
    hull_mode: MultirootHullMode = .four_children,
    patch_certificate: MultirootPatchCertificate = .bernstein_solzhu,
    seed_order: MultirootSeedOrder = .fixed,
    seed_bank: ?MultirootSeedBank = null,
    seed_contraction: F = buildconfig.config.multiroot_seed_contraction,
    edge_fun_mode: EdgeFunMode = .pre_calc,
    progress: MultirootProgress = .mode_default,

    pub fn progressRule(self: SolverTuningMultiroot, mode: SolverMode) ?NewtonProgress {
        if (!MultirootProgress.supported) return null;
        return switch (self.progress) {
            .mode_default => if (mode == .multiroot_robust) .{} else null,
            .off => null,
            .custom => |rule| rule,
        };
    }
};

pub const MultirootProgress = union(enum) {
    mode_default,
    off,
    custom: NewtonProgress,

    pub const supported = buildconfig.F == f64 and buildconfig.default_simd == .on and
        buildconfig.config.newton_solver_mode == .fast;

    pub fn validate(self: MultirootProgress) !void {
        switch (self) {
            .mode_default, .off => {},
            .custom => |rule| {
                if (!supported) return error.UnsupportedMultirootProgress;
                if (rule.checkpoint_window == 0 or
                    rule.checkpoint_window > rule.guaranteed_iters or
                    rule.guaranteed_iters >= buildconfig.config.multiroot_newton_iter_max or
                    !(rule.min_improvement > 0 and rule.min_improvement < 1))
                {
                    return error.InvalidMultirootProgress;
                }
            },
        }
    }
};

pub const NewtonProgress = struct {
    guaranteed_iters: u8 = 16,
    checkpoint_window: u8 = 8,
    min_improvement: F = 0.25,
};

pub const MultirootHullMode = enum {
    four_children,
    parent_only,
    fixed_flat,
    fixed_hierarchy,
    adaptive_flat,
    adaptive_hierarchy,

    pub fn refined(self: MultirootHullMode) bool {
        return self != .four_children and self != .parent_only;
    }

    pub fn hierarchical(self: MultirootHullMode) bool {
        return self == .fixed_hierarchy or self == .adaptive_hierarchy;
    }

    pub fn adaptive(self: MultirootHullMode) bool {
        return self == .adaptive_flat or self == .adaptive_hierarchy;
    }
};

pub const MultirootSeedOrder = enum {
    fixed,
    candidate_first,
    depth_first,
    candidate_depth_first,

    pub fn usesCandidateMask(self: MultirootSeedOrder) bool {
        return self == .candidate_first or self == .candidate_depth_first;
    }
};

pub const MultirootSeedBank = enum { s0, s1, s2, s3, s4, s5, s6, s7, s8, dual_corners, dual_corners_reversed };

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

test "multiroot progress defaults, overrides and validation" {
    const testing = @import("std").testing;
    try testing.expect((SolverTuningMultiroot{}).progressRule(.multiroot_fast) == null);
    const robust: SolverTuningMultiroot = .{};
    const disabled: SolverTuningMultiroot = .{ .progress = .off };
    try testing.expect(disabled.progressRule(.multiroot_robust) == null);

    const custom: MultirootProgress = .{ .custom = .{ .checkpoint_window = 4 } };
    if (!MultirootProgress.supported) {
        try testing.expect(robust.progressRule(.multiroot_robust) == null);
        try testing.expectError(error.UnsupportedMultirootProgress, custom.validate());
        return;
    }

    try testing.expectEqual(NewtonProgress{}, robust.progressRule(.multiroot_robust).?);
    try custom.validate();
    const tuned: SolverTuningMultiroot = .{ .progress = custom };
    try testing.expectEqual(custom.custom, tuned.progressRule(.multiroot_robust).?);
    for ([_]NewtonProgress{
        .{ .checkpoint_window = 0 },
        .{ .checkpoint_window = 17 },
        .{ .guaranteed_iters = buildconfig.config.multiroot_newton_iter_max },
        .{ .min_improvement = 1 },
    }) |invalid| {
        const progress: MultirootProgress = .{ .custom = invalid };
        try testing.expectError(error.InvalidMultirootProgress, progress.validate());
    }
}

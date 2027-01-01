// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const root = @import("root");
const buildoptions = @import("buildoptions.zig");

// Build wrappers publish the complete options value; plain zig run/test use its defaults.
const build_options = if (@hasDecl(root, "build_options"))
    root.build_options.values
else
    buildoptions.Options{};

pub const comptime_eval_branch_quota: comptime_int = 50000;

// --------------------------------------------------------------------------------------
// Main Config
// --------------------------------------------------------------------------------------

pub const ShaderPipeConfig = struct {
    max_stages: comptime_int = 8,
    max_registers: comptime_int = 16,
    max_ops: comptime_int = 64,
    max_stack: comptime_int = 16,
};

pub const BuildConfig = struct {
    shaderpipe: ShaderPipeConfig = .{},
    simd: SimdMode = default_simd,
    newton_solver_mode: NewtonSolverMode = default_newton_solver_mode,
    newton_simd_strat: NewtonSIMDStrat = default_newton_simd_strat,
    tile_sizing: TileSizingMode = default_tile_sizing,
    tol_tuning: TolTuning = default_tol_tuning,
    simd_vec_width: comptime_int = defaultSimdVecWidthForPrecision(F),
    max_nodal_fields: comptime_int = 8,
    max_image_channels: comptime_int = 8,
    raster_newton_iter_max: comptime_int = 10,
    multiroot_newton_iter_max: comptime_int = 24,
    multiroot_seed_contraction: F = 0.95,
    multiroot_dual_corner_contractions: [2]F = .{ 0.75, 0.99 },
    distort_newton_iter_max: comptime_int = 15,
    interp_lut_size: comptime_int = 1024,
    save_frame_buff_count: comptime_int = 3,
    precision: type = F,
    tol: Tol = defaultTolForPrecision(F),
};

comptime {
    if (config.shaderpipe.max_registers < config.max_image_channels or
        config.shaderpipe.max_registers > 256)
    {
        @compileError("Shader-pipe registers must cover image channels and fit a u8 index");
    }
    if (config.shaderpipe.max_stages < 1 or config.shaderpipe.max_ops < 1 or
        config.shaderpipe.max_stack < 1)
    {
        @compileError("Shader-pipe capacity limits must be positive");
    }
}

/// Riley's build-selected scalar floating-point type (`f32` or `f64`).
pub const default_precision = switch (build_options.precision) {
    .f32 => f32,
    .f64 => f64,
};
pub const F = default_precision;
pub const Scal = F;
pub const Scalar = Scal;

// Zig Build serializes enum values into a generated module with its own enum types.
pub const default_simd: SimdMode = @field(SimdMode, @tagName(build_options.simd));
pub const default_newton_solver_mode: NewtonSolverMode =
    @field(NewtonSolverMode, @tagName(build_options.newton_solver));
pub const default_newton_simd_strat: NewtonSIMDStrat =
    @field(NewtonSIMDStrat, @tagName(build_options.newton_simd_strat));
pub const default_tile_sizing: TileSizingMode =
    @field(TileSizingMode, @tagName(build_options.tile_sizing));
pub const default_tol_tuning: TolTuning =
    @field(TolTuning, @tagName(build_options.tol_tuning));
pub const enable_all_evaluators = build_options.enable_all_evaluators;
pub const speckle_mask_samples_per_cell: comptime_int =
    @backingInt(build_options.speckle_mask_resolution);

pub const config = configForPrecision(F);

pub const SimdWidth = config.simd_vec_width;
pub const SaveFrameBuffCount = config.save_frame_buff_count;
pub const NewtonMode = config.newton_solver_mode;
pub const NewtonSimdStrat = config.newton_simd_strat;
pub const TileSizing = config.tile_sizing;

// --------------------------------------------------------------------------------------
// Public Constants & Public Types
// --------------------------------------------------------------------------------------

pub const SimdMode = buildoptions.SimdMode;
pub const TolTuning = buildoptions.TolTuning;

pub const SimdTexInterpMode = enum {
    inner,
    over_pixels,
};

pub const NewtonSolverMode = buildoptions.NewtonSolverMode;
pub const NewtonSIMDStrat = buildoptions.NewtonSIMDStrat;
pub const TileSizingMode = buildoptions.TileSizingMode;

pub const TexSIMDPolicy = struct {
    pub fn resolve(
        comptime channels: comptime_int,
        comptime is_linear: bool,
        comptime uses_lut: bool,
    ) SimdTexInterpMode {
        if (is_linear) {
            return .over_pixels;
        }
        if (channels == 1) {
            if (uses_lut) {
                return .inner;
            }
            return .over_pixels;
        }
        return .inner;
    }
};

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

pub fn defaultSimdVecWidthForPrecision(comptime precision: type) comptime_int {
    if (build_options.simd_vector_width > 0) {
        return build_options.simd_vector_width;
    }
    const option_precision: buildoptions.Precision = switch (precision) {
        f32 => .f32,
        f64 => .f64,
        else => @compileError("Only f32 and f64 precision are supped."),
    };
    return comptime option_precision.defaultSimdVectorWidth();
}

pub fn defaultTolForPrecision(comptime precision: type) Tol {
    return switch (precision) {
        f32 => tol_f32,
        f64 => switch (default_tol_tuning) {
            .accurate => tol_f64,
            .fast => tol_f64_fast,
        },
        else => @compileError("Only f32 and f64 precision are supped."),
    };
}

pub fn configForPrecision(comptime precision: type) BuildConfig {
    _ = defaultSimdVecWidthForPrecision(precision);
    return .{
        .precision = precision,
        .newton_solver_mode = default_newton_solver_mode,
        .simd_vec_width = defaultSimdVecWidthForPrecision(precision),
        .tol = defaultTolForPrecision(precision),
    };
}

// --------------------------------------------------------------------------------------
// Major Internal Types Shared Across The File
// --------------------------------------------------------------------------------------

pub const EdgeTol = struct {
    tri_weight_inclusion: Scal = 1e-9,
    simd_raster_weight_inclusion: Scal = 1e-9,
};

pub const HullTol = struct {
    scal_inclusion: Scal = 1.0e-6,
    simd_inclusion: Scal = 1.0e-6,
    corner_midside_ang_lower_deg: Scal = 20.0,
    corner_midside_ang_upper_deg: Scal = 180.0,
};

pub const CullingTol = struct {
    behind_camera_z: Scal = 1e-3,
    projected_jacobian_abs: Scal = 1e-3,
    tri3_signed_area: Scal = 1e-6,
    projective_z_min: Scal = 1e-12,
};

pub const NormalTol = struct {
    normalise_magnitude: Scal = 1e-12,
};

pub const NewtonTol = struct {
    resid: Scal = 1e-8,
    norm_resid: Scal = 3e-11,
    stagnation_norm_resid: Scal = 1e-10,
    rel_det: Scal = 1e-12,
    para_dom: Scal = 1e-9,
    para_step_abs: Scal = 1e-12,
    para_step_rel: Scal = 1e-12,
    max_para_step: Scal = 0.5,
};

pub const DistortTol = struct {
    resid: Scal = 1e-12,
    delta: Scal = 1e-10,
    det: Scal = 1e-12,
    tilt_identity: Scal = 1e-12,
};

pub const NewtonSeedTol = struct {
    det: Scal = 1e-10,
    para_dom: Scal = 1e-5,
    resid_sq: Scal = 1e-4,
};

pub const GeometryTol = struct {
    depth_buff_inv_z_cmp: Scal = 1e-12,
};

pub const TexTol = struct {
    lancsoz_centre_snap: Scal = 1e-6,
    samp_coeff_sum: Scal = 1e-9,
};

pub const PSFTol = struct {
    supp_radius_inclusion: Scal = 1e-12,
    pixel_box_identity_supp_radius: Scal = 1e-12,
    anisotropic_axis_align: Scal = 1e-12,
};

pub const ImageTol = struct {
    auto_scale_range: Scal = 1e-9,
};

pub const LegacyTol = struct {
    oldraster_area: Scal = 1e-12,
};

pub const Tol = struct {
    edge: EdgeTol = .{},
    hull: HullTol = .{},
    culling: CullingTol = .{},
    normals: NormalTol = .{},
    newton: NewtonTol = .{},
    distort: DistortTol = .{},
    newton_seed: NewtonSeedTol = .{},
    geometry: GeometryTol = .{},
    tex: TexTol = .{},
    psf: PSFTol = .{},
    image: ImageTol = .{},
    legacy: LegacyTol = .{},
};

pub const newton_tol_accurate: NewtonTol = .{};
pub const newton_tol_fast: NewtonTol = .{ .norm_resid = 3e-10 };

pub const distort_tol_accurate: DistortTol = .{};
pub const distort_tol_fast: DistortTol = .{ .resid = 5e-11 };

pub const tol_f64: Tol = .{ .newton = newton_tol_accurate, .distort = distort_tol_accurate };
const tol_f64_fast: Tol = .{ .newton = newton_tol_fast, .distort = distort_tol_fast };

pub const tol_f32 = Tol{
    .edge = .{
        .tri_weight_inclusion = 1e-6,
        .simd_raster_weight_inclusion = 1e-6,
    },
    .hull = .{
        .scal_inclusion = 1.0e-5,
        .simd_inclusion = 1.0e-5,
        .corner_midside_ang_lower_deg = 20.0,
        .corner_midside_ang_upper_deg = 180.0,
    },
    .culling = .{
        .behind_camera_z = 1e-3,
        .projected_jacobian_abs = 1e-3,
        .tri3_signed_area = 1e-5,
        .projective_z_min = 1e-9,
    },
    .normals = .{
        .normalise_magnitude = 1e-8,
    },
    .newton = .{
        .resid = 1e-4,
        .norm_resid = 1.5e-5,
        .stagnation_norm_resid = 7.5e-5,
        .rel_det = 1e-6,
        .para_dom = 5e-5,
        .para_step_abs = 2e-6,
        .para_step_rel = 2e-6,
        .max_para_step = 0.5,
    },
    .distort = .{
        .resid = 1e-5,
        .delta = 1e-5,
        .det = 1e-7,
        .tilt_identity = 1e-12,
    },
    .newton_seed = .{
        .det = 1e-7,
        .para_dom = 2e-4,
        .resid_sq = 5e-3,
    },
    .geometry = .{
        .depth_buff_inv_z_cmp = 1e-8,
    },
    .tex = .{
        .lancsoz_centre_snap = 1e-6,
        .samp_coeff_sum = 1e-6,
    },
    .psf = .{
        .supp_radius_inclusion = 1e-6,
        .pixel_box_identity_supp_radius = 1e-6,
        .anisotropic_axis_align = 1e-6,
    },
    .image = .{
        .auto_scale_range = 1e-8,
    },
    .legacy = .{
        .oldraster_area = 1e-8,
    },
};

// --------------------------------------------------------------------------------------
// Generic Low-Level Helpers
// --------------------------------------------------------------------------------------

pub const VecSF = @Vector(SimdWidth, F);
pub const VecSU = @Vector(SimdWidth, usize);
pub const VecSI = @Vector(SimdWidth, isize);
pub const VecSB = @Vector(SimdWidth, bool);
pub const VecSU8 = @Vector(SimdWidth, u8);

pub const Tri3FixedConfig = switch (F) {
    f32 => struct {
        pub const Coord = i32;
        pub const Setup = i64;
        pub const Edge = i64;
        pub const frac_bits: comptime_int = 12;
    },
    f64 => struct {
        pub const Coord = i64;
        pub const Setup = i128;
        pub const Edge = i64;
        pub const frac_bits: comptime_int = 16;
    },
    else => @compileError("Unsupped Riley floating-point type."),
};

pub const Tri3FixedCoord = Tri3FixedConfig.Coord;
pub const Tri3FixedSetup = Tri3FixedConfig.Setup;
pub const Tri3FixedEdge = Tri3FixedConfig.Edge;
pub const Tri3FixedFracBits = Tri3FixedConfig.frac_bits;
pub const Tri3FixedOne: Tri3FixedEdge = @as(Tri3FixedEdge, 1) << Tri3FixedFracBits;
pub const VecSTri3FixedEdge = @Vector(SimdWidth, Tri3FixedEdge);

comptime {
    if (Tri3FixedFracBits <= 0) {
        @compileError("tri3 fixed-point precision must be positive.");
    }
    if (@bitSizeOf(Tri3FixedEdge) < @bitSizeOf(Tri3FixedCoord)) {
        @compileError(
            "tri3 edge type must not be narrower than coordinate type.",
        );
    }
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "TexSIMDPolicy resolves tex cases" {
    const expectEqual = std.testing.expectEqual;

    try expectEqual(
        SimdTexInterpMode.over_pixels,
        TexSIMDPolicy.resolve(1, true, false),
    );
    try expectEqual(
        SimdTexInterpMode.inner,
        TexSIMDPolicy.resolve(1, false, true),
    );
    try expectEqual(
        SimdTexInterpMode.inner,
        TexSIMDPolicy.resolve(1, false, true),
    );
    try expectEqual(
        SimdTexInterpMode.over_pixels,
        TexSIMDPolicy.resolve(1, false, false),
    );
    try expectEqual(
        SimdTexInterpMode.over_pixels,
        TexSIMDPolicy.resolve(3, true, false),
    );
    try expectEqual(
        SimdTexInterpMode.inner,
        TexSIMDPolicy.resolve(3, false, true),
    );
    try expectEqual(
        SimdTexInterpMode.inner,
        TexSIMDPolicy.resolve(3, false, false),
    );
}

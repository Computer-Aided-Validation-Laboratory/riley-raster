// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const matslice = @import("matslice.zig");
const shaderfunc = @import("shaderfunc.zig");
const geometrykernels = @import("geometrykernels.zig");
const shadertypes = @import("shadertypes.zig");
const std = @import("std");

const buildconfig = @import("buildconfig.zig");
const cfg = @import("buildconfig.zig").config;
const F = buildconfig.F;
const S = buildconfig.SimdWidth;
const VecSB = buildconfig.VecSB;
const VecSI = buildconfig.VecSI;
const VecSF = buildconfig.VecSF;

const maths_simd = @import("maths_simd.zig");
const textureops = @import("textureops.zig");
const texturetypes = @import("texturetypes.zig");
const meshhit = @import("meshhit.zig");
const simdops = @import("simdops.zig");
const shaderfill_scalar = @import("shaderfill_scalar.zig");
const speckle3d = @import("speckle3d.zig");

// --------------------------------------------------------------------------------------
// Nodal Interp Shader
// --------------------------------------------------------------------------------------

inline fn storeShadeSIMD(
    subpx_vals: []F,
    start_u: usize,
    ctx_shade: shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_vals: VecSF,
) void {
    if (ctx_shade.simd_full_vector_store_safe) {
        simdops.storeMaskedVecSF(
            subpx_vals,
            start_u,
            v_mask_active,
            v_vals,
        );
        return;
    }

    const mask_arr: [S]bool = v_mask_active;
    const vals_arr: [S]F = v_vals;
    inline for (0..S) |lane| {
        if (mask_arr[lane]) {
            subpx_vals[start_u + lane] = vals_arr[lane];
        }
    }
}

pub const ImageSink = struct {
    ctx: shadertypes.ShadeContext,
    scratch: *matslice.MatSlice(F),

    pub inline fn store(self: *@This(), channel: usize, mask: VecSB, value: VecSF) void {
        const index = channel * self.scratch.cols_num + self.ctx.scratch_idx;
        storeShadeSIMD(self.scratch.slice, index, self.ctx, mask, value);
    }
};

pub fn VectorSink(comptime C: usize) type {
    return struct {
        values: [C]VecSF = undefined,

        pub inline fn store(self: *@This(), channel: usize, mask: VecSB, value: VecSF) void {
            _ = mask;
            self.values[channel] = value;
        }
    };
}

pub inline fn fillNodalClipSIMD(
    comptime N: usize,
    ctx_shade: shadertypes.ShadeContext,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    v_weights: [N]VecSF,
    shader: *const shadertypes.NodalPrepared,
    sink: anytype,
) void {
    const v_splat_mul: VecSF = @splat(shader.scale_mul);
    const v_splat_add: VecSF = @splat(shader.scale_add);

    inline for (0..cfg.max_nodal_fields) |ff| {
        if (ff >= @as(usize, ctx_shade.actual_fields)) break;

        const base = ff * N;
        var v_weighted_sum: VecSF = @splat(0.0);
        inline for (0..N) |nn| {
            v_weighted_sum += v_weights[nn] *
                @as(VecSF, @splat(shader_buf.data[base + nn]));
        }

        const v_final = v_weighted_sum * v_splat_mul + v_splat_add;
        sink.store(ff, ctx_shade.v_mask_active.?, v_final);
    }
}

pub inline fn fillNodalPerspSIMD(
    comptime N: usize,
    ctx_shade: shadertypes.ShadeContext,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader: *const shadertypes.NodalPrepared,
    sink: anytype,
) void {
    const v_splat_mul: VecSF = @splat(shader.scale_mul);
    const v_splat_add: VecSF = @splat(shader.scale_add);

    inline for (0..cfg.max_nodal_fields) |ff| {
        if (ff >= @as(usize, ctx_shade.actual_fields)) break;

        const base = ff * N;
        var v_weighted_sum: VecSF = @splat(0.0);
        inline for (0..N) |nn| {
            v_weighted_sum += v_weights[nn] * v_nodes_inv_z[nn] *
                @as(VecSF, @splat(shader_buf.data[base + nn]));
        }

        const v_final = (v_weighted_sum * v_subpx_z) * v_splat_mul + v_splat_add;
        sink.store(ff, ctx_shade.v_mask_active.?, v_final);
    }
}

// --------------------------------------------------------------------------------------
// Texture Shader
// --------------------------------------------------------------------------------------

fn texSimdInterpMode(
    comptime C: comptime_int,
    comptime samp_cfg: texturetypes.TexSampConfig,
) buildconfig.SimdTexInterpMode {
    return buildconfig.TexSIMDPolicy.resolve(
        C,
        samp_cfg.sample == .linear,
        samp_cfg.mode == .lut or samp_cfg.mode == .lut_lerp,
    );
}

pub inline fn fillTexClipSIMD(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
    comptime samp_cfg: texturetypes.TexSampConfig,
    ctx_shade: shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    shader: *const shadertypes.TexPrepared(T, C),
    sink: anytype,
) void {
    _ = ctx_shade;
    var v_tex_u: VecSF = @splat(0.0);
    var v_tex_v: VecSF = @splat(0.0);
    inline for (0..N) |nn| {
        v_tex_u += v_weights[nn] * @as(VecSF, @splat(shader_buf.data[nn]));
        v_tex_v += v_weights[nn] * @as(VecSF, @splat(shader_buf.data[N + nn]));
    }

    const sampled_vecs = switch (comptime texSimdInterpMode(C, samp_cfg)) {
        .inner => textureops.sampLanes(
            C,
            samp_cfg,
            v_mask_active,
            shader.tex,
            v_tex_u,
            v_tex_v,
        ),
        .over_pixels => textureops.sampWide(
            C,
            samp_cfg,
            shader.tex,
            v_tex_u,
            v_tex_v,
        ),
    };

    inline for (0..C) |ch| {
        const v_final = sampled_vecs[ch] *
            @as(VecSF, @splat(shader.scale_mul)) +
            @as(VecSF, @splat(shader.scale_add));

        sink.store(ch, v_mask_active, v_final);
    }
}

pub inline fn fillTexPerspSIMD(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
    comptime samp_cfg: texturetypes.TexSampConfig,
    ctx_shade: shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    shader: *const shadertypes.TexPrepared(T, C),
    sink: anytype,
) void {
    _ = ctx_shade;
    const v_splat_mul: VecSF = @splat(shader.scale_mul);
    const v_splat_add: VecSF = @splat(shader.scale_add);

    var v_tex_u: VecSF = @splat(0.0);
    var v_tex_v: VecSF = @splat(0.0);
    inline for (0..N) |nn| {
        const v_inv_z = v_nodes_inv_z[nn];
        v_tex_u += v_weights[nn] *
            @as(VecSF, @splat(shader_buf.data[nn])) * v_inv_z;
        v_tex_v += v_weights[nn] *
            @as(VecSF, @splat(shader_buf.data[N + nn])) * v_inv_z;
    }

    v_tex_u *= v_subpx_z;
    v_tex_v *= v_subpx_z;

    const sampled_vecs = switch (comptime texSimdInterpMode(
        C,
        samp_cfg,
    )) {
        .inner => if (comptime N == 3)
            textureops.sampLanesTri3(
                C,
                samp_cfg,
                v_mask_active,
                shader.tex,
                v_tex_u,
                v_tex_v,
            )
        else
            textureops.sampLanes(
                C,
                samp_cfg,
                v_mask_active,
                shader.tex,
                v_tex_u,
                v_tex_v,
            ),
        .over_pixels => textureops.sampWide(
            C,
            samp_cfg,
            shader.tex,
            v_tex_u,
            v_tex_v,
        ),
    };

    inline for (0..C) |ch| {
        const v_final = sampled_vecs[ch] * v_splat_mul + v_splat_add;
        sink.store(ch, v_mask_active, v_final);
    }
}

// --------------------------------------------------------------------------------------
// Function Shader
// --------------------------------------------------------------------------------------

pub inline fn evalFuncShaderGreyNormSIMD(
    builtin: shaderfunc.FuncShaderBuiltin,
    coord: shaderfunc.FuncCoordSIMD,
    params: shaderfunc.FuncShaderParams,
) VecSF {
    const eval_coord = shaderfunc.applyFuncShaderCoordParamsSIMD(coord, params);
    const v_value = switch (builtin) {
        .constant => blk: {
            const p = params.settings.constant;
            break :blk @as(VecSF, @splat(p.value));
        },
        .linear => blk: {
            const p = params.settings.linear;
            break :blk @as(VecSF, @splat(p.coeffs[0])) +
                @as(VecSF, @splat(p.coeffs[1])) * eval_coord.coord_0 +
                @as(VecSF, @splat(p.coeffs[2])) * eval_coord.coord_1;
        },
        .quadratic => blk: {
            const p = params.settings.quadratic;
            const coord_u = eval_coord.coord_0;
            const coord_v = eval_coord.coord_1;
            const c = p.coeffs;
            const term_u = coord_u * (@as(VecSF, @splat(c[1])) +
                @as(VecSF, @splat(c[3])) * coord_u);
            const term_v = coord_v * (@as(VecSF, @splat(c[2])) +
                @as(VecSF, @splat(c[4])) * coord_u +
                @as(VecSF, @splat(c[5])) * coord_v);
            break :blk @as(VecSF, @splat(c[0])) + term_u + term_v;
        },
        .sinusoidal => blk: {
            const p = params.settings.sinusoidal;
            const v_bias: VecSF = @splat(p.bias);
            const v_amp_0: VecSF = @splat(p.amplitudes[0]);
            const v_amp_1: VecSF = @splat(p.amplitudes[1]);
            const v_wave_num_0: VecSF = @splat(p.wave_num_scalar[0]);
            const v_wave_num_1: VecSF = @splat(p.wave_num_scalar[1]);
            break :blk v_bias +
                v_amp_0 * @sin(v_wave_num_0 * eval_coord.coord_0) +
                v_amp_1 * @cos(v_wave_num_1 * eval_coord.coord_1);
        },
        .sinusoidal_approx => blk: {
            const p = params.settings.sinusoidal_approx;
            const v_bias: VecSF = @splat(p.bias);
            const v_amp_0: VecSF = @splat(p.amplitudes[0]);
            const v_amp_1: VecSF = @splat(p.amplitudes[1]);
            const v_wave_num_0: VecSF = @splat(p.wave_num_scalar[0]);
            const v_wave_num_1: VecSF = @splat(p.wave_num_scalar[1]);
            break :blk v_bias +
                v_amp_0 * maths_simd.sinApproxSIMD(
                    S,
                    F,
                    v_wave_num_0 * eval_coord.coord_0,
                ) +
                v_amp_1 * maths_simd.cosApproxSIMD(
                    S,
                    F,
                    v_wave_num_1 * eval_coord.coord_1,
                );
        },
        .checker => blk: {
            const p = params.settings.checker;
            const v_cell_x: VecSI = @intFromFloat(@floor(eval_coord.coord_0));
            const v_cell_y: VecSI = @intFromFloat(@floor(eval_coord.coord_1));
            const v_parity = @mod(
                v_cell_x + v_cell_y,
                @as(VecSI, @splat(2)),
            ) == @as(VecSI, @splat(0));
            break :blk @select(
                F,
                @as(VecSB, v_parity),
                @as(VecSF, @splat(p.levels[0])),
                @as(VecSF, @splat(p.levels[1])),
            );
        },
        .checker_smooth => blk: {
            const p = params.settings.checker_smooth;
            const v_half: VecSF = @splat(0.5);
            const v_freq_pi: VecSF = @splat(p.frequency * std.math.pi);
            const v_phase_x = v_half +
                v_half * @sin(v_freq_pi * eval_coord.coord_0);
            const v_phase_y = v_half +
                v_half * @sin(v_freq_pi * eval_coord.coord_1);
            break :blk shaderfunc.cubicSmoothStepSIMD(v_phase_x * v_phase_y);
        },
        .lambertian_normal_z => blk: {
            const p = params.settings.lambertian_normal_z;
            break :blk @as(VecSF, @splat(p.coeffs[0])) +
                @as(VecSF, @splat(p.coeffs[1])) * eval_coord.normal_z;
        },
        .eggbox => blk: {
            const p = params.settings.eggbox;
            const v_two_pi: VecSF = @splat(2.0 * std.math.pi);
            const v_phase_0: VecSF = @splat(p.phase[0]);
            const v_phase_1: VecSF = @splat(p.phase[1]);
            const v_pitch_0: VecSF = @splat(p.pitch[0]);
            const v_pitch_1: VecSF = @splat(p.pitch[1]);
            const v_mean: VecSF = @splat(p.mean);
            const v_half_contrast: VecSF = @splat(0.5 * p.contrast);
            const v_contrast: VecSF = @splat(p.contrast);
            const v_one: VecSF = @splat(1.0);
            const v_phase_x = v_two_pi * (eval_coord.coord_0 + v_phase_0) / v_pitch_0;
            const v_phase_y = v_two_pi * (eval_coord.coord_1 + v_phase_1) / v_pitch_1;
            break :blk v_mean + v_half_contrast * (v_one + @cos(v_phase_x)) *
                (v_one + @cos(v_phase_y)) - v_contrast;
        },
    };
    return v_value;
}

pub inline fn evalFuncShaderRGBNormSIMD(
    builtin: shaderfunc.FuncShaderBuiltin,
    coord: shaderfunc.FuncCoordSIMD,
    params: shaderfunc.FuncShaderParams,
) [3]VecSF {
    const eval_coord = shaderfunc.applyFuncShaderCoordParamsSIMD(coord, params);

    const v_vals = switch (builtin) {
        .constant => blk: {
            const p = params.settings.constant;
            break :blk .{
                @as(VecSF, @splat(p.value_rgb[0])),
                @as(VecSF, @splat(p.value_rgb[1])),
                @as(VecSF, @splat(p.value_rgb[2])),
            };
        },
        .linear => blk: {
            const p = params.settings.linear;
            const c = p.coeffs_rgb;
            break :blk .{
                @as(VecSF, @splat(c[0][0])) +
                    @as(VecSF, @splat(c[0][1])) * eval_coord.coord_0 +
                    @as(VecSF, @splat(c[0][2])) * eval_coord.coord_1,
                @as(VecSF, @splat(c[1][0])) +
                    @as(VecSF, @splat(c[1][1])) * eval_coord.coord_0 +
                    @as(VecSF, @splat(c[1][2])) * eval_coord.coord_1,
                @as(VecSF, @splat(c[2][0])) +
                    @as(VecSF, @splat(c[2][1])) * eval_coord.coord_0 +
                    @as(VecSF, @splat(c[2][2])) * eval_coord.coord_1,
            };
        },
        .quadratic => blk: {
            const p = params.settings.quadratic;
            const coord_u = eval_coord.coord_0;
            const coord_v = eval_coord.coord_1;
            const c = p.coeffs_rgb;

            const val_r = @as(VecSF, @splat(c[0][0])) +
                coord_u * (@as(VecSF, @splat(c[0][1])) +
                    @as(VecSF, @splat(c[0][3])) * coord_u) +
                coord_v * (@as(VecSF, @splat(c[0][2])) +
                    @as(VecSF, @splat(c[0][4])) * coord_u +
                    @as(VecSF, @splat(c[0][5])) * coord_v);
            const val_g = @as(VecSF, @splat(c[1][0])) +
                coord_u * (@as(VecSF, @splat(c[1][1])) +
                    @as(VecSF, @splat(c[1][3])) * coord_u) +
                coord_v * (@as(VecSF, @splat(c[1][2])) +
                    @as(VecSF, @splat(c[1][4])) * coord_u +
                    @as(VecSF, @splat(c[1][5])) * coord_v);
            const val_b = @as(VecSF, @splat(c[2][0])) +
                coord_u * (@as(VecSF, @splat(c[2][1])) +
                    @as(VecSF, @splat(c[2][3])) * coord_u) +
                coord_v * (@as(VecSF, @splat(c[2][2])) +
                    @as(VecSF, @splat(c[2][4])) * coord_u +
                    @as(VecSF, @splat(c[2][5])) * coord_v);

            break :blk .{ val_r, val_g, val_b };
        },
        .sinusoidal => blk: {
            const p = params.settings.sinusoidal;
            const v_bias_0: VecSF = @splat(p.bias_rgb[0]);
            const v_bias_1: VecSF = @splat(p.bias_rgb[1]);
            const v_bias_2: VecSF = @splat(p.bias_rgb[2]);
            const v_amp_0: VecSF = @splat(p.amplitudes_rgb[0]);
            const v_amp_1: VecSF = @splat(p.amplitudes_rgb[1]);
            const v_amp_2: VecSF = @splat(p.amplitudes_rgb[2]);
            const v_wave_num_0: VecSF = @splat(p.wave_num_rgb[0]);
            const v_wave_num_1: VecSF = @splat(p.wave_num_rgb[1]);
            const v_wave_num_2: VecSF = @splat(p.wave_num_rgb[2]);
            const v_coord_sum = eval_coord.coord_0 + eval_coord.coord_1;

            break :blk .{
                v_bias_0 + v_amp_0 * @sin(v_wave_num_0 * eval_coord.coord_0),
                v_bias_1 + v_amp_1 * @cos(v_wave_num_1 * eval_coord.coord_1),
                v_bias_2 + v_amp_2 * @sin(v_wave_num_2 * v_coord_sum),
            };
        },
        .sinusoidal_approx => blk: {
            const p = params.settings.sinusoidal_approx;
            const v_bias_0: VecSF = @splat(p.bias_rgb[0]);
            const v_bias_1: VecSF = @splat(p.bias_rgb[1]);
            const v_bias_2: VecSF = @splat(p.bias_rgb[2]);

            const v_amp_0: VecSF = @splat(p.amplitudes_rgb[0]);
            const v_amp_1: VecSF = @splat(p.amplitudes_rgb[1]);
            const v_amp_2: VecSF = @splat(p.amplitudes_rgb[2]);

            const v_wave_num_0: VecSF = @splat(p.wave_num_rgb[0]);
            const v_wave_num_1: VecSF = @splat(p.wave_num_rgb[1]);
            const v_wave_num_2: VecSF = @splat(p.wave_num_rgb[2]);

            const v_coord_sum = eval_coord.coord_0 + eval_coord.coord_1;

            const v_wc0 = v_wave_num_0 * eval_coord.coord_0;
            const v_wc1 = v_wave_num_1 * eval_coord.coord_1;
            const v_wc2 = v_wave_num_2 * v_coord_sum;

            break :blk .{
                v_bias_0 + v_amp_0 * maths_simd.sinApproxSIMD(S, F, v_wc0),
                v_bias_1 + v_amp_1 * maths_simd.cosApproxSIMD(S, F, v_wc1),
                v_bias_2 + v_amp_2 * maths_simd.sinApproxSIMD(S, F, v_wc2),
            };
        },
        .checker => blk: {
            const p = params.settings.checker;
            const v_cell_x: VecSI = @intFromFloat(@floor(eval_coord.coord_0));
            const v_cell_y: VecSI = @intFromFloat(@floor(eval_coord.coord_1));

            const v_0: VecSI = @splat(0);
            const v_2: VecSI = @splat(2);

            const v_parity = @as(VecSB, @mod(v_cell_x + v_cell_y, v_2) == v_0);
            const v_r0 = @as(VecSF, @splat(p.levels_rgb[0][0]));
            const v_r1 = @as(VecSF, @splat(p.levels_rgb[1][0]));
            const v_g0 = @as(VecSF, @splat(p.levels_rgb[0][1]));
            const v_g1 = @as(VecSF, @splat(p.levels_rgb[1][1]));
            const v_b0 = @as(VecSF, @splat(p.levels_rgb[0][2]));
            const v_b1 = @as(VecSF, @splat(p.levels_rgb[1][2]));

            break :blk .{
                @select(F, v_parity, v_r0, v_r1),
                @select(F, v_parity, v_g0, v_g1),
                @select(F, v_parity, v_b0, v_b1),
            };
        },
        .checker_smooth => blk: {
            const p = params.settings.checker_smooth;

            const v_half: VecSF = @splat(0.5);
            const v_one: VecSF = @splat(1.0);
            const v_two_pi: VecSF = @splat(2.0 * std.math.pi);
            const v_freq_pi: VecSF = @splat(p.frequency * std.math.pi);

            const v_phase_x = v_half + v_half * @sin(v_freq_pi * eval_coord.coord_0);
            const v_phase_y = v_half + v_half * @sin(v_freq_pi * eval_coord.coord_1);
            const v_base = shaderfunc.cubicSmoothStepSIMD(v_phase_x * v_phase_y);

            break :blk .{
                v_base,
                shaderfunc.cubicSmoothStepSIMD(v_one - v_base),
                v_half + v_half * @sin(v_two_pi * v_base),
            };
        },
        .lambertian_normal_z => blk: {
            const p = params.settings.lambertian_normal_z;
            const v_c00: VecSF = @as(VecSF, @splat(p.coeffs_rgb[0][0]));
            const v_c01: VecSF = @as(VecSF, @splat(p.coeffs_rgb[0][1]));
            const v_c10: VecSF = @as(VecSF, @splat(p.coeffs_rgb[1][0]));
            const v_c11: VecSF = @as(VecSF, @splat(p.coeffs_rgb[1][1]));
            const v_c20: VecSF = @as(VecSF, @splat(p.coeffs_rgb[2][0]));
            const v_c21: VecSF = @as(VecSF, @splat(p.coeffs_rgb[2][1]));

            break :blk .{
                v_c00 + v_c01 * eval_coord.normal_z,
                v_c10 + v_c11 * eval_coord.normal_z,
                v_c20 + v_c21 * eval_coord.normal_z,
            };
        },
        .eggbox => blk: {
            const p = params.settings.eggbox;
            const v_two_pi: VecSF = @splat(2.0 * std.math.pi);

            const v_phase_0: VecSF = @splat(p.phase[0]);
            const v_phase_1: VecSF = @splat(p.phase[1]);
            const v_pitch_0: VecSF = @splat(p.pitch[0]);
            const v_pitch_1: VecSF = @splat(p.pitch[1]);

            const v_mean: VecSF = @splat(p.mean);
            const v_half_contrast: VecSF = @splat(0.5 * p.contrast);
            const v_contrast: VecSF = @splat(p.contrast);
            const v_one: VecSF = @splat(1.0);

            const v_phase_x = v_two_pi * (eval_coord.coord_0 + v_phase_0) / v_pitch_0;
            const v_phase_y = v_two_pi * (eval_coord.coord_1 + v_phase_1) / v_pitch_1;

            const v_value = v_mean + v_half_contrast * (v_one + @cos(v_phase_x)) *
                (v_one + @cos(v_phase_y)) - v_contrast;

            break :blk .{ v_value, v_value, v_value };
        },
    };
    return v_vals;
}

fn calcNormalLaneVecs(
    comptime N: usize,
    has_normals: bool,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    v_weights: [N]VecSF,
) [3]VecSF {
    var normal_vecs = [3]VecSF{ @splat(0.0), @splat(0.0), @splat(0.0) };

    if (!has_normals) {
        normal_vecs[2] = @splat(1.0);
        return normal_vecs;
    }

    inline for (0..N) |nn| {
        const v_norm0 = @as(VecSF, @splat(shader_buf.normals[0 * N + nn]));
        const v_norm1 = @as(VecSF, @splat(shader_buf.normals[1 * N + nn]));
        const v_norm2 = @as(VecSF, @splat(shader_buf.normals[2 * N + nn]));

        normal_vecs[0] += v_weights[nn] * v_norm0;
        normal_vecs[1] += v_weights[nn] * v_norm1;
        normal_vecs[2] += v_weights[nn] * v_norm2;
    }

    return normal_vecs;
}

inline fn interpFuncCoordsClipSIMD(
    comptime N: usize,
    weights: [N]VecSF,
    buf: *const shadertypes.LocalShaderBuff(N),
) [2]VecSF {
    var u: VecSF = @splat(0);
    var v: VecSF = @splat(0);
    inline for (0..N) |nn| {
        const u_node: VecSF = @splat(buf.func_coords[nn]);
        const v_node: VecSF = @splat(buf.func_coords[N + nn]);
        u += weights[nn] * u_node;
        v += weights[nn] * v_node;
    }
    return .{ u, v };
}

inline fn interpFuncCoordsPerspSIMD(
    comptime N: usize,
    weights: [N]VecSF,
    nodes_inv_z: [N]VecSF,
    subpx_z: VecSF,
    buf: *const shadertypes.LocalShaderBuff(N),
) [2]VecSF {
    var u: VecSF = @splat(0);
    var v: VecSF = @splat(0);
    inline for (0..N) |nn| {
        const u_node: VecSF = @splat(buf.func_coords[nn]);
        const v_node: VecSF = @splat(buf.func_coords[N + nn]);
        u += weights[nn] * u_node * nodes_inv_z[nn];
        v += weights[nn] * v_node * nodes_inv_z[nn];
    }
    return .{ u * subpx_z, v * subpx_z };
}

pub inline fn fillFuncClipSIMD(
    comptime N: usize,
    comptime C: usize,
    ctx_shade: shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_xi: VecSF,
    v_eta: VecSF,
    hit: meshhit.MeshHitGeomSIMD,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    shader: *const shadertypes.FuncPrepared,
    sink: anytype,
) void {
    _ = ctx_shade;
    var v_coord_0: VecSF = v_xi;
    var v_coord_1: VecSF = v_eta;

    const shared_coords = switch (shader.coord_mode) {
        .world_reference => hit.coords_ref,
        .world_deformed => hit.coords_def,
        else => null,
    };
    if (shared_coords) |coords| {
        v_coord_0 = coords[0];
        v_coord_1 = coords[1];
    } else switch (shader.coord_mode) {
        .uv, .world_reference, .world_deformed => {
            v_coord_0, v_coord_1 = interpFuncCoordsClipSIMD(N, v_weights, shader_buf);
        },
        .para => {},
    }

    const normal_vecs = if (shader.needs_normal and hit.surf_norm != null)
        hit.surf_norm.?
    else
        calcNormalLaneVecs(
            N,
            shader.needs_normal,
            shader_buf,
            v_weights,
        );

    const coord = shaderfunc.FuncCoordSIMD{
        .coord_0 = v_coord_0,
        .coord_1 = v_coord_1,
        .normal_x = normal_vecs[0],
        .normal_y = normal_vecs[1],
        .normal_z = normal_vecs[2],
    };
    const params = shader.params;

    if (comptime C == 0) {
        for (shader.channels, 0..) |channel, ch| {
            const v_eval = evalFuncShaderGreyNormSIMD(
                channel.builtin,
                coord,
                channel.params,
            );
            const v_final = v_eval * @as(VecSF, @splat(channel.scale_mul)) +
                @as(VecSF, @splat(channel.scale_add));
            sink.store(ch, v_mask_active, v_final);
        }
        return;
    } else if (comptime C == 1) {
        const v_eval = evalFuncShaderGreyNormSIMD(shader.builtin, coord, params);
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_eval * v_mul + v_add;

        sink.store(0, v_mask_active, v_final);
        return;
    }

    const v_vals = evalFuncShaderRGBNormSIMD(
        shader.builtin,
        coord,
        params,
    );

    inline for (0..C) |ch| {
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_vals[ch] * v_mul + v_add;
        sink.store(ch, v_mask_active, v_final);
    }
}

pub inline fn fillFuncPerspSIMD(
    comptime N: usize,
    comptime C: usize,
    ctx_shade: shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_xi: VecSF,
    v_eta: VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    hit: meshhit.MeshHitGeomSIMD,
    shader_buf: *const shadertypes.LocalShaderBuff(N),
    shader: *const shadertypes.FuncPrepared,
    sink: anytype,
) void {
    _ = ctx_shade;
    var v_coord_0: VecSF = v_xi;
    var v_coord_1: VecSF = v_eta;

    const shared_coords = switch (shader.coord_mode) {
        .world_reference => hit.coords_ref,
        .world_deformed => hit.coords_def,
        else => null,
    };
    if (shared_coords) |coords| {
        v_coord_0 = coords[0];
        v_coord_1 = coords[1];
    } else switch (shader.coord_mode) {
        .uv, .world_reference, .world_deformed => {
            v_coord_0, v_coord_1 = interpFuncCoordsPerspSIMD(
                N,
                v_weights,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
            );
        },
        .para => {},
    }

    const normal_vecs = if (shader.needs_normal and hit.surf_norm != null)
        hit.surf_norm.?
    else
        calcNormalLaneVecs(
            N,
            shader.needs_normal,
            shader_buf,
            v_weights,
        );

    const coord = shaderfunc.FuncCoordSIMD{
        .coord_0 = v_coord_0,
        .coord_1 = v_coord_1,
        .normal_x = normal_vecs[0],
        .normal_y = normal_vecs[1],
        .normal_z = normal_vecs[2],
    };
    const params = shader.params;

    if (comptime C == 0) {
        for (shader.channels, 0..) |channel, ch| {
            const v_eval = evalFuncShaderGreyNormSIMD(
                channel.builtin,
                coord,
                channel.params,
            );
            const v_final = v_eval * @as(VecSF, @splat(channel.scale_mul)) +
                @as(VecSF, @splat(channel.scale_add));
            sink.store(ch, v_mask_active, v_final);
        }
        return;
    } else if (comptime C == 1) {
        const v_eval = evalFuncShaderGreyNormSIMD(shader.builtin, coord, params);
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_eval * v_mul + v_add;

        sink.store(0, v_mask_active, v_final);
        return;
    }

    const v_vals = evalFuncShaderRGBNormSIMD(
        shader.builtin,
        coord,
        params,
    );

    inline for (0..C) |ch| {
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_vals[ch] * v_mul + v_add;
        sink.store(ch, v_mask_active, v_final);
    }
}

pub inline fn evalSpeckleSIMD(
    comptime N: usize,
    comptime coord_space: geometrykernels.CoordSpace,
    active: VecSB,
    weights: [N]VecSF,
    nodes_inv_z: [N]VecSF,
    subpx_z: VecSF,
    buf: *const shadertypes.LocalShaderBuff(N),
    shader: *const shadertypes.SpecklePrepared,
    sample: anytype,
) VecSF {
    const u, const v = switch (comptime coord_space) {
        .clip_px_leng => interpFuncCoordsClipSIMD(N, weights, buf),
        .raster => interpFuncCoordsPerspSIMD(N, weights, nodes_inv_z, subpx_z, buf),
    };
    const value = sample(u, v, active, shader.resources) * @as(VecSF, @splat(shader.output_gain)) +
        @as(VecSF, @splat(shader.output_offset));
    return value * @as(VecSF, @splat(shader.scale_mul)) + @as(VecSF, @splat(shader.scale_add));
}

const speckle3d_packet_evaluator: ?speckle3d.PacketEvaluator = blk: {
    const cpu = @import("builtin").cpu;
    if (cpu.arch != .x86_64 or S * @bitSizeOf(F) != 512) break :blk null;
    const hash_lanes = std.simd.suggestVectorLength(u64);
    if (hash_lanes == 8 and cpu.hasAll(.x86, &.{ .avx512dq, .avx512vpopcntdq }))
        break :blk .packet_popcount_lut;
    if (hash_lanes == 4 and cpu.model == &std.Target.x86.cpu.x86_64_v3 and cpu.has(.x86, .avx2))
        break :blk .packet_hits;
    break :blk null;
};

pub fn evalSpeckle3DSIMD(
    coords_ref: [3]VecSF,
    active: VecSB,
    shader: *const shadertypes.Speckle3DPrepared,
) VecSF {
    @setFloatMode(.strict);
    if (comptime speckle3d_packet_evaluator) |evaluator| {
        const count = @popCount(@as(@Int(.unsigned, S), @bitCast(@intFromBool(active))));
        // On v3 the hash spans multiple 256-bit vectors, so sparse masks favor scalar.
        const use_packet = if (comptime evaluator == .packet_hits)
            count >= (if (F == f64) 5 else 8)
        else
            F == f64 or count != 1;
        if (use_packet) {
            const sample = shader.sampler.samplePacketWith(evaluator, S, coords_ref, active);
            const value = sample * @as(VecSF, @splat(shader.output_gain)) +
                @as(VecSF, @splat(shader.output_offset));
            const result = value * @as(VecSF, @splat(shader.scale_mul)) +
                @as(VecSF, @splat(shader.scale_add));
            return @select(F, active, result, @as(VecSF, @splat(0)));
        }
    }

    const mask: [S]bool = active;
    const x: [S]F = coords_ref[0];
    const y: [S]F = coords_ref[1];
    const z: [S]F = coords_ref[2];
    var values: [S]F = @splat(0);
    for (0..S) |lane| {
        if (mask[lane]) {
            values[lane] = shaderfill_scalar.evalSpeckle3D(.{ x[lane], y[lane], z[lane] }, shader);
        }
    }
    return values;
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "3D Perlin SIMD shader matches scalar output bits across masks" {
    const Bits = @Int(.unsigned, @bitSizeOf(F));
    const nan: F = std.math.nan(F);
    for ([_]F{ 0, 0.51 }) |width| {
        const params: speckle3d.Speckle3DParams = .{ .perlin = .{
            .cell_size = 0.37,
            .seed = 0xad21ecc3,
            .threshold = -0.03,
            .transition_width = width,
            .foreground = 0.83,
            .background = 0.17,
        } };
        const shader: shadertypes.Speckle3DPrepared = .{
            .sampler = params.prepare(),
            .output_gain = -0.821,
            .output_offset = 0.314,
            .scale_mul = 6.7,
            .scale_add = -9.7,
        };
        var all_coords: [S][3]F = undefined;
        var expected: [S]Bits = undefined;
        for (&all_coords, &expected, 0..) |*coords, *bits, lane| {
            const n: F = @floatFromInt(lane);
            coords.* = .{ -0.37 * n, n * 0.61 - 3.2, 0.12 - n * 0.47 };
            bits.* = @bitCast(shaderfill_scalar.evalSpeckle3D(coords.*, &shader));
        }
        const mask_count = if (S <= 16) @as(usize, 1) << S else S + 1;
        for (0..mask_count) |mask_bits| {
            var mask: [S]bool = undefined;
            var coords: [3][S]F = undefined;
            for (&mask, all_coords, 0..) |*enabled, xyz, lane| {
                enabled.* = if (S <= 16)
                    (mask_bits & (@as(usize, 1) << @intCast(lane))) != 0
                else
                    lane < mask_bits;
                for (&coords, xyz) |*axis, coord| axis[lane] = if (enabled.*) coord else nan;
            }
            const result: [S]F = evalSpeckle3DSIMD(.{ coords[0], coords[1], coords[2] }, mask, &shader);
            for (result, mask, expected) |value, enabled, bits| {
                try std.testing.expectEqual(if (enabled) bits else 0, @as(Bits, @bitCast(value)));
            }
        }
    }
}

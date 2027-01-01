// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const geometrykernels = @import("geometrykernels.zig");
const std = @import("std");
const luca = @import("luca");
const lm = @import("luca").lagomath;

const buildconfig = @import("buildconfig.zig");
const cfg = @import("buildconfig.zig").config;
const F = buildconfig.F;
const S = buildconfig.SimdWidth;
const VecSB = buildconfig.VecSB;
const VecSI = buildconfig.VecSI;
const VecSF = buildconfig.VecSF;

const meshhit = @import("meshhit.zig");

// --------------------------------------------------------------------------------------
// Nodal Interp Shader
// --------------------------------------------------------------------------------------

inline fn storeShadeSIMD(
    subpx_vals: []F,
    start_u: usize,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_vals: VecSF,
) void {
    if (ctx_shade.simd_full_vector_store_safe) {
        luca.simdops.storeMaskedVecSF(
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
    ctx: luca.shadertypes.ShadeContext,
    scratch: *lm.MatSlice(F),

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
    ctx_shade: luca.shadertypes.ShadeContext,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    v_weights: [N]VecSF,
    shader: *const luca.shadertypes.NodalPrepared,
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
    ctx_shade: luca.shadertypes.ShadeContext,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader: *const luca.shadertypes.NodalPrepared,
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
// Per-Element Constant Shader
// --------------------------------------------------------------------------------------

pub inline fn fillElemSIMD(
    comptime N: usize,
    ctx_shade: luca.shadertypes.ShadeContext,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.ElemPrepared,
    sink: anytype,
) void {
    inline for (0..cfg.max_nodal_fields) |ff| {
        if (ff >= @as(usize, ctx_shade.actual_fields)) break;

        const v_final: VecSF = @splat(
            shader_buf.data[ff] * shader.scale_mul + shader.scale_add,
        );
        sink.store(ff, ctx_shade.v_mask_active.?, v_final);
    }
}

// --------------------------------------------------------------------------------------
// Texture Shader
// --------------------------------------------------------------------------------------

fn texSimdInterpMode(
    comptime C: comptime_int,
    comptime samp_cfg: luca.TexSampConfig,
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
    comptime samp_cfg: luca.TexSampConfig,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.TexPrepared(T, C),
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
        .inner => luca.textureops.sampLanes(
            C,
            samp_cfg,
            v_mask_active,
            shader.tex,
            v_tex_u,
            v_tex_v,
        ),
        .over_pixels => luca.textureops.sampWideMasked(
            C,
            samp_cfg,
            v_mask_active,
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
    comptime samp_cfg: luca.TexSampConfig,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.TexPrepared(T, C),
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
            luca.textureops.sampLanesTri3(
                C,
                samp_cfg,
                v_mask_active,
                shader.tex,
                v_tex_u,
                v_tex_v,
            )
        else
            luca.textureops.sampLanes(
                C,
                samp_cfg,
                v_mask_active,
                shader.tex,
                v_tex_u,
                v_tex_v,
            ),
        .over_pixels => luca.textureops.sampWideMasked(
            C,
            samp_cfg,
            v_mask_active,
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

fn calcNormalLaneVecs(
    comptime N: usize,
    has_normals: bool,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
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
    buf: *const luca.shadertypes.LocalShaderBuff(N),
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
    buf: *const luca.shadertypes.LocalShaderBuff(N),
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
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_xi: VecSF,
    v_eta: VecSF,
    hit: meshhit.MeshHitGeomSIMD,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.FuncPrepared,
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

    const coord = luca.shaderfunc.FuncCoordSIMD{
        .coord_0 = v_coord_0,
        .coord_1 = v_coord_1,
        .normal_x = normal_vecs[0],
        .normal_y = normal_vecs[1],
        .normal_z = normal_vecs[2],
    };
    const params = shader.params;

    if (comptime C == 0) {
        for (shader.channels, 0..) |channel, ch| {
            const v_eval = luca.shaderfunc.evalFuncShaderGreyNormSIMD(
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
        const v_eval = luca.shaderfunc.evalFuncShaderGreyNormSIMD(shader.builtin, coord, params);
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_eval * v_mul + v_add;

        sink.store(0, v_mask_active, v_final);
        return;
    }

    const v_vals = luca.shaderfunc.evalFuncShaderRGBNormSIMD(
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
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_xi: VecSF,
    v_eta: VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    hit: meshhit.MeshHitGeomSIMD,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.FuncPrepared,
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

    const coord = luca.shaderfunc.FuncCoordSIMD{
        .coord_0 = v_coord_0,
        .coord_1 = v_coord_1,
        .normal_x = normal_vecs[0],
        .normal_y = normal_vecs[1],
        .normal_z = normal_vecs[2],
    };
    const params = shader.params;

    if (comptime C == 0) {
        for (shader.channels, 0..) |channel, ch| {
            const v_eval = luca.shaderfunc.evalFuncShaderGreyNormSIMD(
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
        const v_eval = luca.shaderfunc.evalFuncShaderGreyNormSIMD(shader.builtin, coord, params);
        const v_mul = @as(VecSF, @splat(shader.scale_mul));
        const v_add = @as(VecSF, @splat(shader.scale_add));
        const v_final = v_eval * v_mul + v_add;

        sink.store(0, v_mask_active, v_final);
        return;
    }

    const v_vals = luca.shaderfunc.evalFuncShaderRGBNormSIMD(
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
    buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.SpecklePrepared,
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

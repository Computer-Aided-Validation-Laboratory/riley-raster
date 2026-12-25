// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const luca = @import("luca");
const lm = @import("luca").lagomath;

const geometrykernels = @import("geometrykernels.zig");

const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const max_channels = buildconfig.config.max_image_channels;
const eval_branch_quota = buildconfig.comptime_eval_branch_quota;
const S = buildconfig.SimdWidth;
const VecSB = buildconfig.VecSB;
const VecSF = buildconfig.VecSF;

const shaderkernels_common = @import("shaderkernels_common.zig");
const shaderfill = @import("shaderfill.zig");
const meshhit = @import("meshhit.zig");
const shaderfill_simd = @import("shaderfill_simd.zig");

// --------------------------------------------------------------------------------------
// Nodal Interp Shader
// --------------------------------------------------------------------------------------

pub fn NodalKernel(comptime N: usize) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.RasterHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            interp: meshhit.RasterHit(N),
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.NodalPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            shaderkernels_common.shadeNodalScalComm(
                N,
                coord_space,
                ctx_shade,
                interp,
                shader_buf,
                shader,
                spx_image_scratch,
            );
        }

        pub inline fn shadeSIMDTo(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.NodalPrepared,
            sink: anytype,
        ) void {
            _ = v_xi;
            _ = v_eta;
            _ = v_mask_active;

            if (comptime coord_space == geometrykernels.CoordSpace.raster) {
                shaderfill.fillNodalPerspSIMD(
                    N,
                    ctx_shade,
                    shader_buf,
                    v_weights,
                    v_nodes_inv_z,
                    v_subpx_z,
                    shader,
                    sink,
                );
            } else if (comptime coord_space == geometrykernels.CoordSpace.clip_px_leng) {
                shaderfill.fillNodalClipSIMD(
                    N,
                    ctx_shade,
                    shader_buf,
                    v_weights,
                    shader,
                    sink,
                );
            } else {
                @panic("shadeSIMD not implemented for this coord_space");
            }
        }

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.NodalPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            var sink = shaderfill.ImageSink{ .ctx = ctx_shade, .scratch = spx_image_scratch };

            shadeSIMDTo(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &sink,
            );
        }
    };
}

// --------------------------------------------------------------------------------------
// Per-Element Constant Shader
// --------------------------------------------------------------------------------------

pub fn ElemKernel(comptime N: usize) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.RasterHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            interp: meshhit.RasterHit(N),
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.ElemPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            _ = coord_space;
            _ = interp;
            shaderkernels_common.shadeElemScalComm(
                N,
                ctx_shade,
                shader_buf,
                shader,
                spx_image_scratch,
            );
        }

        pub inline fn shadeSIMDTo(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.ElemPrepared,
            sink: anytype,
        ) void {
            _ = coord_space;
            _ = v_mask_active;
            _ = v_weights;
            _ = v_xi;
            _ = v_eta;
            _ = v_nodes_inv_z;
            _ = v_subpx_z;

            shaderfill.fillElemSIMD(
                N,
                ctx_shade,
                shader_buf,
                shader,
                sink,
            );
        }

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.ElemPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            var sink = shaderfill.ImageSink{
                .ctx = ctx_shade,
                .scratch = spx_image_scratch,
            };

            shadeSIMDTo(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &sink,
            );
        }
    };
}

// --------------------------------------------------------------------------------------
// Texture Shader
// --------------------------------------------------------------------------------------

pub fn TexKernel(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.RasterHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            interp: meshhit.RasterHit(N),
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexPrepared(T, C),
            spx_img_scratch: *lm.MatSlice(F),
        ) void {
            shaderkernels_common.shadeTexScalComm(
                N,
                T,
                C,
                coord_space,
                ctx_shade,
                interp,
                shader_buf,
                shader,
                spx_img_scratch,
            );
        }

        pub inline fn shadeSIMDTo(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexPrepared(T, C),
            sink: anytype,
        ) void {
            shadeTexSIMD(
                N,
                T,
                C,
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                sink,
            );
        }

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexPrepared(T, C),
            spx_img_scratch: *lm.MatSlice(F),
        ) void {
            var sink = shaderfill.ImageSink{ .ctx = ctx_shade, .scratch = spx_img_scratch };
            shadeSIMDTo(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &sink,
            );
        }
    };
}

pub fn TexMultiKernel(comptime N: usize, comptime T: type) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.RasterHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            interp: meshhit.RasterHit(N),
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexMultiPrepared(T),
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            inline for (1..max_channels + 1) |C| {
                if (shader.tex.array.dims[0] == C) {
                    const concrete = luca.shadertypes.concreteTexture(T, C, shader);
                    TexKernel(N, T, C).shade(
                        coord_space,
                        ctx_shade,
                        interp,
                        shader_buf,
                        &concrete,
                        spx_image_scratch,
                    );
                    return;
                }
            }
            // Preparation validates the runtime channel count against max_channels.
            unreachable;
        }

        pub inline fn shadeSIMDTo(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexMultiPrepared(T),
            sink: anytype,
        ) void {
            inline for (1..max_channels + 1) |C| {
                if (shader.tex.array.dims[0] == C) {
                    const concrete = luca.shadertypes.concreteTexture(T, C, shader);
                    TexKernel(N, T, C).shadeSIMDTo(
                        coord_space,
                        ctx_shade,
                        v_mask_active,
                        v_weights,
                        v_xi,
                        v_eta,
                        v_nodes_inv_z,
                        v_subpx_z,
                        shader_buf,
                        &concrete,
                        sink,
                    );
                    return;
                }
            }
            // Preparation validates the runtime channel count against max_channels.
            unreachable;
        }

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.TexMultiPrepared(T),
            spx_img_scratch: *lm.MatSlice(F),
        ) void {
            var sink = shaderfill.ImageSink{ .ctx = ctx_shade, .scratch = spx_img_scratch };
            shadeSIMDTo(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &sink,
            );
        }
    };
}

fn shadeTexSIMD(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
    comptime coord_space: geometrykernels.CoordSpace,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_xi: VecSF,
    v_eta: VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.TexPrepared(T, C),
    sink: anytype,
) void {
    _ = v_xi;
    _ = v_eta;

    shadeTexSIMDDispatchSample(
        N,
        T,
        C,
        coord_space,
        shader.samp_cfg,
        ctx_shade,
        v_mask_active,
        v_weights,
        v_nodes_inv_z,
        v_subpx_z,
        shader_buf,
        shader,
        sink,
    );
}

inline fn shadeTexSIMDDispatchSample(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
    comptime coord_space: geometrykernels.CoordSpace,
    samp_cfg: luca.TexSampConfig,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.TexPrepared(T, C),
    sink: anytype,
) void {
    @setEvalBranchQuota(eval_branch_quota);
    switch (samp_cfg.sample) {
        inline else => |samp_type| shadeTexSIMDDispatchMode(
            N,
            T,
            C,
            coord_space,
            samp_type,
            samp_cfg.mode,
            ctx_shade,
            v_mask_active,
            v_weights,
            v_nodes_inv_z,
            v_subpx_z,
            shader_buf,
            shader,
            sink,
        ),
    }
}

inline fn shadeTexSIMDDispatchMode(
    comptime N: usize,
    comptime T: type,
    comptime C: usize,
    comptime coord_space: geometrykernels.CoordSpace,
    comptime samp_type: luca.TexSamp,
    mode: luca.TexSampMode,
    ctx_shade: luca.shadertypes.ShadeContext,
    v_mask_active: VecSB,
    v_weights: [N]VecSF,
    v_nodes_inv_z: [N]VecSF,
    v_subpx_z: VecSF,
    shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
    shader: *const luca.shadertypes.TexPrepared(T, C),
    sink: anytype,
) void {
    switch (mode) {
        inline else => |mode_type| {
            const samp_cfg = comptime (luca.TexSampConfig{
                .sample = samp_type,
                .mode = mode_type,
            }).sanitise();

            if (comptime coord_space == geometrykernels.CoordSpace.raster) {
                shaderfill.fillTexPerspSIMD(
                    N,
                    T,
                    C,
                    samp_cfg,
                    ctx_shade,
                    v_mask_active,
                    v_weights,
                    v_nodes_inv_z,
                    v_subpx_z,
                    shader_buf,
                    shader,
                    sink,
                );
            } else if (comptime coord_space == geometrykernels.CoordSpace.clip_px_leng) {
                shaderfill.fillTexClipSIMD(
                    N,
                    T,
                    C,
                    samp_cfg,
                    ctx_shade,
                    v_mask_active,
                    v_weights,
                    shader_buf,
                    shader,
                    sink,
                );
            } else {
                @panic("shadeSIMD not implemented for this coord_space");
            }
        },
    }
}

// --------------------------------------------------------------------------------------
// Function Shader
// --------------------------------------------------------------------------------------

pub fn FuncKernel(
    comptime N: usize,
    comptime C: usize,
) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.MeshHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            interp: meshhit.MeshHit(N),
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.FuncPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            const hit = shaderkernels_common.completeFuncHit(N, coord_space, interp, shader_buf, shader);
            shaderkernels_common.shadeFuncScalComm(
                N,
                C,
                coord_space,
                ctx_shade,
                hit,
                shader_buf,
                shader,
                spx_image_scratch,
            );
        }

        pub inline fn shadeSIMDTo(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.FuncPrepared,
            sink: anytype,
        ) void {
            const hit = shaderkernels_common.completeFuncHitSIMD(
                N,
                coord_space,
                v_mask_active,
                v_weights,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
            );
            shadeSIMDToHit(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                hit,
                shader_buf,
                shader,
                sink,
            );
        }

        pub inline fn shadeSIMDToHit(
            comptime coord_space: geometrykernels.CoordSpace,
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
            if (comptime coord_space == geometrykernels.CoordSpace.raster) {
                shaderfill.fillFuncPerspSIMD(
                    N,
                    C,
                    ctx_shade,
                    v_mask_active,
                    v_weights,
                    v_xi,
                    v_eta,
                    v_nodes_inv_z,
                    v_subpx_z,
                    hit,
                    shader_buf,
                    shader,
                    sink,
                );
            } else if (comptime coord_space == geometrykernels.CoordSpace.clip_px_leng) {
                shaderfill.fillFuncClipSIMD(
                    N,
                    C,
                    ctx_shade,
                    v_mask_active,
                    v_weights,
                    v_xi,
                    v_eta,
                    hit,
                    shader_buf,
                    shader,
                    sink,
                );
            } else {
                @panic("shadeSIMD not implemented for this coord_space");
            }
        }

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx_shade: luca.shadertypes.ShadeContext,
            v_mask_active: VecSB,
            v_weights: [N]VecSF,
            v_xi: VecSF,
            v_eta: VecSF,
            v_nodes_inv_z: [N]VecSF,
            v_subpx_z: VecSF,
            shader_buf: *const luca.shadertypes.LocalShaderBuff(N),
            shader: *const luca.shadertypes.FuncPrepared,
            spx_image_scratch: *lm.MatSlice(F),
        ) void {
            var sink = shaderfill.ImageSink{ .ctx = ctx_shade, .scratch = spx_image_scratch };
            shadeSIMDTo(
                coord_space,
                ctx_shade,
                v_mask_active,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &sink,
            );
        }
    };
}

pub fn SpeckleKernel(comptime N: usize, comptime kernel_index: usize) type {
    const Scalar = @import("shaderkernels_scalar.zig").SpeckleKernel(N, kernel_index);
    return struct {
        pub const LocalBuff = Scalar.LocalBuff;
        pub const Hit = Scalar.Hit;
        pub const shade = Scalar.shade;

        pub inline fn shadeSIMD(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx: luca.shadertypes.ShadeContext,
            active: VecSB,
            weights: [N]VecSF,
            _: VecSF,
            _: VecSF,
            nodes_inv_z: [N]VecSF,
            subpx_z: VecSF,
            buf: *const LocalBuff,
            shader: *const luca.shadertypes.SpecklePrepared,
            scratch: *lm.MatSlice(F),
        ) void {
            const value = shaderfill_simd.evalSpeckleSIMD(
                N,
                coord_space,
                active,
                weights,
                nodes_inv_z,
                subpx_z,
                buf,
                shader,
                luca.speckleops.Kernel(kernel_index).sampleSIMD,
            );
            var sink = shaderfill.ImageSink{ .ctx = ctx, .scratch = scratch };
            sink.store(0, active, value);
        }
    };
}

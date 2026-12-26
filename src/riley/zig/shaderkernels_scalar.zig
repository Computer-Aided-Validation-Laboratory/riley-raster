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
const shaderkernels_common = @import("shaderkernels_common.zig");
const meshhit = @import("meshhit.zig");
const shaderfill_scalar = @import("shaderfill_scalar.zig");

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
            spx_image_scratch: *lm.MatSlice(F),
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
                spx_image_scratch,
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
    };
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
    };
}

pub fn SpeckleKernel(comptime N: usize, comptime kernel_index: usize) type {
    return struct {
        pub const LocalBuff = luca.shadertypes.LocalShaderBuff(N);
        pub const Hit = meshhit.RasterHit(N);

        pub inline fn shade(
            comptime coord_space: geometrykernels.CoordSpace,
            ctx: luca.shadertypes.ShadeContext,
            interp: Hit,
            buf: *const LocalBuff,
            shader: *const luca.shadertypes.SpecklePrepared,
            scratch: *lm.MatSlice(F),
        ) void {
            scratch.slice[ctx.scratch_idx] = shaderfill_scalar.evalSpeckleScal(
                N,
                coord_space,
                interp,
                buf,
                shader,
                luca.speckleops.Kernel(kernel_index).sampleScal,
            );
        }
    };
}

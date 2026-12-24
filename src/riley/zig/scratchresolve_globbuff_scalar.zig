// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const cameraprojops = @import("luca").cameraprojops;
const ndarray = @import("luca").lagomath.ndarraytype;
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const scratchresolve_globbuff_common = @import("scratchresolve_globbuff_common.zig");
const subpxframe_globbuff = @import("subpxframe_globbuff.zig");

pub fn resolveGlobBuff(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    target: *const subpxframe_globbuff.SubpxTarget,
    camera: *const cameraprojops.CameraPrepared,
    background_value: F,
    image_out_arr: *ndarray.NDArray(F),
    requested_workers: u16,
) !usize {
    return scratchresolve_globbuff_common.resolveParallelGlobBuff(
        false,
        outer_alloc,
        io,
        target,
        camera,
        background_value,
        image_out_arr,
        0,
        target.domain.image_h_subpx / @as(usize, camera.sub_sample),
        requested_workers,
    );
}

pub fn resolveRowsGlobBuff(
    outer_alloc: std.mem.Allocator,
    io: std.Io,
    target: *const subpxframe_globbuff.SubpxTarget,
    camera: *const cameraprojops.CameraPrepared,
    background_value: F,
    image_out_arr: *ndarray.NDArray(F),
    image_y_min: usize,
    image_y_max: usize,
    requested_workers: u16,
) !usize {
    return scratchresolve_globbuff_common.resolveParallelGlobBuff(
        false,
        outer_alloc,
        io,
        target,
        camera,
        background_value,
        image_out_arr,
        image_y_min,
        image_y_max,
        requested_workers,
    );
}
const std = @import("std");

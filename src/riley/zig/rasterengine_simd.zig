// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const patchcertificate = @import("patchcertificate.zig");
const hullmultiroot = @import("hullmultiroot.zig");
const hulladaptive = @import("hulladaptive.zig");
const meshtypes = @import("meshtypes.zig");
const std = @import("std");
const luca = @import("luca");
const lm = @import("luca").lagomath;
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const cfg = buildconfig.config;
const S = buildconfig.SimdWidth;
const VecSB = buildconfig.VecSB;
const VecSF = buildconfig.VecSF;
const VecSU = buildconfig.VecSU;
const VecSU8 = buildconfig.VecSU8;

const rasterconfig = @import("rasterconfig.zig");
const tol = cfg.tol;
const rasterfrontend = @import("rasterfrontend.zig");
const elemtilebinning = @import("elemtilebinning.zig");
const report = @import("report.zig");
const rasterengine_common = @import("rasterengine_common.zig");

const geometrykernels = @import("geometrykernels.zig");
const newton = @import("newton.zig");

// --------------------------------------------------------------------------------------
// Public Constants & Public Types
// --------------------------------------------------------------------------------------
pub const SubpxScratchBuffs = struct {
    pub const simd_full_vector_store_safe = true;

    stride_subpx: usize,
    inv_z: []align(64) F,
    image: lm.MatSlice(F),
    filter_tmp: lm.MatSlice(F),
    simd_chunks: []SubpxSimdChunk,
    multi_root_candidate_indices: []u32,
    multi_root_remaining: []u8,
    multi_root_inv_z: []F,
    mask: []align(64) bool,
    xi: []align(64) F,
    eta: []align(64) F,
    touched_min_x: []usize,
    touched_max_x: []usize,
    ideal_pix_cent: []align(64) F,

    // Polymorphic interface matching global-buffer scratch buffers. In tile-local
    // mode, image storage is tile-local, so local_idx is returned directly.
    pub inline fn resolveImageIdx(
        _: *const SubpxScratchBuffs,
        local_subx: usize,
        local_suby: usize,
        local_idx: usize,
    ) usize {
        _ = local_subx;
        _ = local_suby;
        return local_idx;
    }
};

pub const SubpxSimdChunk = struct {
    scratch_x_u: [S]usize,
    scratch_y_u: [S]usize,
    px_f: [S]F,
    py_f: [S]F,
    seed_xi: [S]F,
    seed_eta: [S]F,
    count: usize,
};

const MultiRootSimdChunk = struct {
    scratch_idx: [S]u32,
    px_f: [S]F,
    py_f: [S]F,
    count: usize,
};

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

pub fn initSubpxScratch(
    arena_alloc: std.mem.Allocator,
    fields_num: u8,
    subpx_tile_size: usize,
    use_multiroot: bool,
    child_scratch: bool,
    needs_gather_fallback: bool,
) !SubpxScratchBuffs {
    const subpx_tile_total = subpx_tile_size * subpx_tile_size;
    // Rounds up to the nearest multiple of S for align
    const subpx_tile_total_padded = std.mem.alignForward(usize, subpx_tile_total, S);
    const mem_align = std.mem.Alignment.@"64";

    const alloc_chunks = (comptime buildconfig.NewtonSimdStrat == .gather) or
        needs_gather_fallback;
    const alloc_deferred_winners = (comptime buildconfig.NewtonSimdStrat == .gather) or
        use_multiroot or needs_gather_fallback;
    const deferred_len = if (alloc_deferred_winners) subpx_tile_total_padded + S else 0;

    const subpx_inv_z_scratch = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        subpx_tile_total_padded + S,
    );

    const subpx_mask_scratch = try arena_alloc.alignedAlloc(
        bool,
        mem_align,
        deferred_len,
    );

    const subpx_xi_scratch = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        deferred_len,
    );

    const subpx_eta_scratch = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        deferred_len,
    );

    const subpx_img_mem = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        (subpx_tile_total_padded + S) * @as(usize, fields_num),
    );
    const subpx_image_scratch = lm.MatSlice(F).init(
        subpx_img_mem,
        @as(usize, fields_num),
        subpx_tile_total_padded + S,
    );
    const filter_tmp_mem = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        (subpx_tile_total_padded + S) * @as(usize, fields_num),
    );
    const filter_tmp = lm.MatSlice(F).init(
        filter_tmp_mem,
        @as(usize, fields_num),
        subpx_tile_total_padded + S,
    );

    const subpx_simd_chunk_count = if (alloc_chunks)
        @divFloor(subpx_tile_total_padded + (S - 1), S) + 1
    else
        0;
    const subpx_simd_chunks = try arena_alloc.alloc(
        SubpxSimdChunk,
        subpx_simd_chunk_count,
    );

    const ideal_pix_cent = try arena_alloc.alignedAlloc(
        F,
        mem_align,
        (subpx_tile_total_padded + S) * 2,
    );

    return .{
        .stride_subpx = subpx_tile_size,
        .inv_z = subpx_inv_z_scratch,
        .image = subpx_image_scratch,
        .filter_tmp = filter_tmp,
        .simd_chunks = subpx_simd_chunks,
        .multi_root_remaining = try arena_alloc.alloc(u8, if (F == f64 and child_scratch) subpx_tile_total_padded else 0),
        .multi_root_inv_z = try arena_alloc.alloc(F, if (use_multiroot) subpx_tile_total_padded else 0),
        .multi_root_candidate_indices = try arena_alloc.alloc(
            u32,
            if (use_multiroot) subpx_tile_total_padded else 0,
        ),
        .mask = subpx_mask_scratch,
        .xi = subpx_xi_scratch,
        .eta = subpx_eta_scratch,
        .touched_min_x = try arena_alloc.alloc(usize, subpx_tile_size),
        .touched_max_x = try arena_alloc.alloc(usize, subpx_tile_size),
        .ideal_pix_cent = ideal_pix_cent,
    };
}

pub fn resetSubpxScratch(
    subpx_scratch: *SubpxScratchBuffs,
    subpx_tile_size: usize,
    background_value: F,
    has_psf: bool,
) void {
    @memset(subpx_scratch.inv_z, -std.math.inf(F));
    @memset(subpx_scratch.image.slice, background_value);
    if (has_psf) {
        @memset(subpx_scratch.filter_tmp.slice, background_value);
    }
    @memset(subpx_scratch.touched_min_x, subpx_tile_size);
    @memset(subpx_scratch.touched_max_x, 0);
}

//------------------------------------------------------------------------------------------
// Raster Engine Builder
//------------------------------------------------------------------------------------------

pub fn RasterEngine(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime root_class: rasterfrontend.ElemRootClass,
) type {
    @setEvalBranchQuota(buildconfig.comptime_eval_branch_quota);
    return struct {
        pub const HullType = if (root_class == .multi_root)
            *const meshtypes.MultiRootHulls
        else
            ?*const lm.NDArray(F);

        pub fn rasterElemInTile(
            comptime report_mode: rasterconfig.ReportMode,
            ctx_rast: rasterfrontend.RasterContext,
            ctx_report: report.ReportContext(report_mode),
            tile: elemtilebinning.ActiveTile,
            overlap: elemtilebinning.OverlapBBox,
            coords: *const lm.NDArray(F),
            hull: HullType,
            shader: *const ShaderData,
            shader_buf: *const ShaderKern.LocalBuff,
            subpx_scratch: *ScratchBuffs,
        ) !u64 {
            @setEvalBranchQuota(buildconfig.comptime_eval_branch_quota);
            const sub_samp_u: usize = @intCast(ctx_rast.camera.sub_sample);
            const sub_samp_f: F = @as(F, @floatFromInt(ctx_rast.camera.sub_sample));

            const offsets = ctx_rast.camera.calcRasterOffsets();
            const subpx_dom = rasterengine_common.SubpxDom{
                .step = 1.0 / sub_samp_f,
                .offset = 1.0 / (2.0 * sub_samp_f),
                .tile_size = subpx_scratch.stride_subpx,
                .x_off = offsets.x_off,
                .y_off = offsets.y_off,
            };

            const overlap_start_x_px = overlap.x_min - tile.scratch_px.x_min;
            const overlap_end_x_px = overlap.x_max - tile.scratch_px.x_min;
            const overlap_start_y_px = overlap.y_min - tile.scratch_px.y_min;
            const overlap_end_y_px = overlap.y_max - tile.scratch_px.y_min;
            const scratch_start_x_u = sub_samp_u * @as(usize, @intCast(overlap_start_x_px));
            const scratch_end_x_u = sub_samp_u * @as(usize, @intCast(overlap_end_x_px));
            const scratch_start_y_u = sub_samp_u * @as(usize, @intCast(overlap_start_y_px));
            const scratch_end_y_u = sub_samp_u * @as(usize, @intCast(overlap_end_y_px));

            const rast_bounds = rasterengine_common.RasterBounds{
                .start_x_u = scratch_start_x_u,
                .end_x_u = scratch_end_x_u,
                .start_y_u = scratch_start_y_u,
                .end_y_u = scratch_end_y_u,
                .x_min_f = @as(F, @floatFromInt(overlap.x_min)),
                .y_min_f = @as(F, @floatFromInt(overlap.y_min)),
            };

            const nodes_coords = try rasterfrontend.loadElemVec3Slices(
                GeomKern.nodes_num,
                F,
                coords,
                overlap.elem_idx,
            );

            const shaded_px = if (comptime GeomKern == geometrykernels.Tri3OptKernel())
                try rasterSteppedSIMD(
                    ScratchBuffs,
                    GeomKern,
                    ShaderKern,
                    ShaderData,
                    report_mode,
                    ctx_rast,
                    ctx_report,
                    tile,
                    overlap,
                    subpx_dom,
                    rast_bounds,
                    nodes_coords,
                    shader,
                    shader_buf,
                    subpx_scratch,
                )
            else if (GeomKern.solver_kind == .hyperb)
                try rasterDirectSIMD(
                    report_mode,
                    ctx_rast,
                    ctx_report,
                    tile,
                    overlap,
                    subpx_dom,
                    rast_bounds,
                    nodes_coords,
                    shader,
                    shader_buf,
                    subpx_scratch,
                )
            else if (GeomKern.solver_kind == .newton)
                try (if (comptime root_class == .multi_root)
                    rasterNewtonMultiSIMD
                else
                    rasterNewtonSIMD)(
                    report_mode,
                    ctx_rast,
                    ctx_report,
                    tile,
                    overlap,
                    hull,
                    subpx_dom,
                    rast_bounds,
                    nodes_coords,
                    shader,
                    shader_buf,
                    subpx_scratch,
                )
            else
                @compileError("Unsupped geometry in rasterengine_simd");

            return shaded_px;
        }

        fn rasterDirectSIMD(
            comptime report_mode: rasterconfig.ReportMode,
            ctx_rast: rasterfrontend.RasterContext,
            ctx_report: report.ReportContext(report_mode),
            tile: elemtilebinning.ActiveTile,
            overlap: elemtilebinning.OverlapBBox,
            subpx_dom: rasterengine_common.SubpxDom,
            rast_bounds: rasterengine_common.RasterBounds,
            nodes_coords: rasterfrontend.Vec3Slices(F),
            shader: *const ShaderData,
            shader_buf: *const ShaderKern.LocalBuff,
            subpx_scratch: *ScratchBuffs,
        ) !u64 {
            return rasterDirectSIMDImpl(
                ScratchBuffs,
                GeomKern,
                ShaderKern,
                ShaderData,
                report_mode,
                ctx_rast,
                ctx_report,
                tile,
                overlap,
                subpx_dom,
                rast_bounds,
                nodes_coords,
                shader,
                shader_buf,
                subpx_scratch,
            );
        }

        /// To use our S wide SIMD effectively for Newton we need to process in
        /// multiple passes to fill the S lanes where possible.
        fn rasterNewtonSIMD(
            comptime report_mode: rasterconfig.ReportMode,
            ctx_rast: rasterfrontend.RasterContext,
            ctx_report: report.ReportContext(report_mode),
            tile: elemtilebinning.ActiveTile,
            overlap: elemtilebinning.OverlapBBox,
            hull_adaptive: ?*const lm.NDArray(F),
            subpx_dom: rasterengine_common.SubpxDom,
            rast_bounds: rasterengine_common.RasterBounds,
            nodes_coords: rasterfrontend.Vec3Slices(F),
            shader: *const ShaderData,
            shader_buf: *const ShaderKern.LocalBuff,
            subpx_scratch: *ScratchBuffs,
        ) !u64 {
            return rasterNewtonSIMDImpl(
                ScratchBuffs,
                GeomKern,
                ShaderKern,
                ShaderData,
                report_mode,
                ctx_rast,
                ctx_report,
                tile,
                overlap,
                hull_adaptive,
                subpx_dom,
                rast_bounds,
                nodes_coords,
                shader,
                shader_buf,
                subpx_scratch,
            );
        }

        fn rasterNewtonMultiSIMD(
            comptime report_mode: rasterconfig.ReportMode,
            ctx_rast: rasterfrontend.RasterContext,
            ctx_report: report.ReportContext(report_mode),
            tile: elemtilebinning.ActiveTile,
            overlap: elemtilebinning.OverlapBBox,
            hull_multiroot: *const meshtypes.MultiRootHulls,
            subpx_dom: rasterengine_common.SubpxDom,
            rast_bounds: rasterengine_common.RasterBounds,
            nodes_coords: rasterfrontend.Vec3Slices(F),
            shader: *const ShaderData,
            shader_buf: *const ShaderKern.LocalBuff,
            subpx_scratch: *ScratchBuffs,
        ) !u64 {
            return rasterNewtonMultiSIMDImpl(
                ScratchBuffs,
                GeomKern,
                ShaderKern,
                ShaderData,
                report_mode,
                ctx_rast,
                ctx_report,
                tile,
                overlap,
                hull_multiroot,
                subpx_dom,
                rast_bounds,
                nodes_coords,
                shader,
                shader_buf,
                subpx_scratch,
            );
        }
    };
}

inline fn loadIdealCenterPacket(
    ideal_x: []const F,
    ideal_y: []const F,
    scratch_idx: usize,
    lanes_num: usize,
) struct { x: VecSF, y: VecSF } {
    if (lanes_num == S) return .{
        .x = luca.simdops.loadVecSF(ideal_x, scratch_idx),
        .y = luca.simdops.loadVecSF(ideal_y, scratch_idx),
    };

    // A partial packet can end at unwritten camera scratch. Duplicate a valid
    // centre for inactive lanes, without loading anything past the valid span.
    var x: [S]F = @splat(ideal_x[scratch_idx]);
    var y: [S]F = @splat(ideal_y[scratch_idx]);
    @memcpy(x[1..lanes_num], ideal_x[scratch_idx + 1 .. scratch_idx + lanes_num]);
    @memcpy(y[1..lanes_num], ideal_y[scratch_idx + 1 .. scratch_idx + lanes_num]);
    return .{ .x = x, .y = y };
}

const Tri3ShadePacket = struct {
    weights: [3]VecSF,
    xi: VecSF,
    eta: VecSF,
    subpx_z: VecSF,
};

inline fn interpolateTri3ShadePacket(
    comptime mode: enum { direct, stepped },
    is_const_depth: bool,
    active: VecSB,
    weights: [3]VecSF,
    inv_z: VecSF,
    nodes_inv_z: [3]VecSF,
) Tri3ShadePacket {
    var v_weights = weights;
    var v_inv_z = inv_z;
    if (!@reduce(.And, active)) {
        // Shaders can evaluate lookups before masking their output. Copy a real hit
        // before division so extrapolated weights and inverse depth never reach them.
        const first = std.simd.firstTrue(active).?;
        const inv_z_lanes: [S]F = inv_z;
        const fill_inv_z: VecSF = @splat(inv_z_lanes[first]);
        v_inv_z = @select(F, active, inv_z, fill_inv_z);
        inline for (0..3) |nn| {
            const weight_lanes: [S]F = weights[nn];
            const fill: VecSF = @splat(weight_lanes[first]);
            v_weights[nn] = @select(F, active, weights[nn], fill);
        }
    }

    const subpx_z = @as(VecSF, @splat(1.0)) / v_inv_z;
    if (mode == .stepped and is_const_depth) return .{
        .weights = v_weights,
        .xi = v_weights[1],
        .eta = v_weights[2],
        .subpx_z = subpx_z,
    };

    const zero: VecSF = @splat(0.0);
    const xi_num = if (mode == .stepped)
        @mulAdd(VecSF, v_weights[1], nodes_inv_z[1], zero)
    else
        v_weights[1] * nodes_inv_z[1];
    const eta_num = if (mode == .stepped)
        @mulAdd(VecSF, v_weights[2], nodes_inv_z[2], zero)
    else
        v_weights[2] * nodes_inv_z[2];
    return .{
        .weights = v_weights,
        .xi = xi_num / v_inv_z,
        .eta = eta_num / v_inv_z,
        .subpx_z = subpx_z,
    };
}

fn rasterDirectSIMDImpl(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) !u64 {
    const N = GeomKern.nodes_num;
    var shaded_px: u64 = 0;
    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    std.debug.assert(subpx_scratch.image.rows_num <= std.math.maxInt(u8));
    const fields_num: u8 = @intCast(subpx_scratch.image.rows_num);

    const inv_area = GeomKern.getInvElemArea(nodes_coords);
    const v_inv_area: VecSF = @splat(inv_area);
    var nodes_inv_z: [N]F = undefined;

    inline for (0..N) |nn| nodes_inv_z[nn] = 1.0 / nodes_coords.z[nn];
    const v_nodes_inv_z = GeomKern.getSIMDInvZ(nodes_coords);

    const v_start_x_u: VecSU = @splat(rast_bounds.start_x_u);
    const v_end_x_u: VecSU = @splat(rast_bounds.end_x_u);
    const ideal_x_plane = luca.cameraprojops.getIdealXPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );
    const ideal_y_plane = luca.cameraprojops.getIdealYPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y_u| {
        const row_offset = scratch_y_u * subpx_dom.tile_size;

        var scratch_x_u = rast_bounds.start_x_u;
        while (scratch_x_u < rast_bounds.end_x_u) : (scratch_x_u += S) {
            const v_lane_idx_u: VecSU = std.simd.iota(usize, S);
            const v_scratch_x_u: VecSU = @splat(scratch_x_u);
            const v_subpx_x_u = v_scratch_x_u + v_lane_idx_u;
            const v_x_mask = (v_subpx_x_u >= v_start_x_u) &
                (v_subpx_x_u < v_end_x_u);

            const scratch_idx = row_offset + scratch_x_u;
            const ideal = loadIdealCenterPacket(
                ideal_x_plane,
                ideal_y_plane,
                scratch_idx,
                @min(S, rast_bounds.end_x_u - scratch_x_u),
            );

            ctx_report.recordSolverCalls(S);
            const res = GeomKern.solveWeightsHyperbSIMD(
                nodes_coords,
                ideal.x,
                ideal.y,
                v_inv_area,
            );
            const v_mask_active = v_x_mask & res.v_mask;

            if (!@reduce(.Or, v_mask_active)) continue;

            const v_inv_z = GeomKern.calcInvZSIMD(
                v_nodes_inv_z,
                res.v_weights,
            );
            const v_old_inv_z = luca.simdops.loadVecSF(
                subpx_scratch.inv_z,
                scratch_idx,
            );

            const v_depth_tol: VecSF =
                @splat(tol.geometry.depth_buff_inv_z_cmp);
            const v_depth_mask =
                v_mask_active & (v_inv_z + v_depth_tol >= v_old_inv_z);

            if (!@reduce(.Or, v_depth_mask)) continue;

            const v_new_inv_z = @select(F, v_depth_mask, v_inv_z, v_old_inv_z);

            luca.simdops.storeVecSF(subpx_scratch.inv_z, scratch_idx, v_new_inv_z);

            const shading = interpolateTri3ShadePacket(
                .direct,
                false,
                v_depth_mask,
                res.v_weights,
                v_inv_z,
                v_nodes_inv_z,
            );

            const v_depth_mask_arr: [S]bool = v_depth_mask;
            inline for (0..S) |ll| {
                if (v_depth_mask_arr[ll]) {
                    const touched_x_u = scratch_x_u + ll;
                    if (touched_x_u < subpx_scratch.touched_min_x[scratch_y_u]) {
                        subpx_scratch.touched_min_x[scratch_y_u] = touched_x_u;
                    }
                    if (touched_x_u > subpx_scratch.touched_max_x[scratch_y_u]) {
                        subpx_scratch.touched_max_x[scratch_y_u] = touched_x_u;
                    }
                }
            }

            const v_hit_one: VecSU8 = @splat(1);
            const v_hit_zero: VecSU8 = @splat(0);
            const v_hit_count = @select(u8, v_depth_mask, v_hit_one, v_hit_zero);
            shaded_px += @intCast(@reduce(.Add, v_hit_count));

            const ctx_shade = luca.shadertypes.ShadeContext{
                .frame_idx = ctx_rast.frame_idx,
                .elem_idx = overlap.elem_idx,
                .fields_num = fields_num,
                .actual_fields = fields_num,
                .scratch_idx = subpx_scratch.resolveImageIdx(
                    scratch_x_u,
                    scratch_y_u,
                    scratch_idx,
                ),
                .global_subx = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.x_min,
                    sub_samp,
                    scratch_x_u,
                ),
                .global_suby = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.y_min,
                    sub_samp,
                    scratch_y_u,
                ),
                .v_mask_active = v_depth_mask,
                .simd_full_vector_store_safe = ScratchBuffs.simd_full_vector_store_safe,
            };

            ShaderKern.shadeSIMD(
                GeomKern.coord_space,
                ctx_shade,
                v_depth_mask,
                shading.weights,
                shading.xi,
                shading.eta,
                v_nodes_inv_z,
                shading.subpx_z,
                shader_buf,
                shader,
                &subpx_scratch.image,
            );
        }
    }
    return shaded_px;
}

fn rasterNewtonMultiSIMDImpl(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    hull_multiroot: *const meshtypes.MultiRootHulls,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) !u64 {
    const N = GeomKern.nodes_num;
    const slot = hull_multiroot.slot_by_visible_elem.get(overlap.elem_idx);
    if (slot == std.math.maxInt(u32)) return error.MissingMultiRootData;

    const edge_fun_mode = ctx_rast.config.advanced.solver.multiroot.edge_fun_mode;
    const leaf_start: usize = @as(usize, slot) * 4;
    const leaves_pre_calc = if (edge_fun_mode == .pre_calc)
        hull_multiroot.leaves_pre_calc[leaf_start..][0..4]
    else
        &.{};
    const leaves_on_the_fly = if (edge_fun_mode == .on_the_fly)
        hull_multiroot.leaves_on_the_fly[leaf_start..][0..4]
    else
        &.{};
    const injective_children = if (edge_fun_mode == .pre_calc)
        patchcertificate.injectiveChildMask(leaves_pre_calc)
    else
        patchcertificate.injectiveChildMask(leaves_on_the_fly);
    const solver_mode = ctx_rast.config.advanced.solver.mode;
    const seeds = @import("hullmultiroot_common.zig").selectSeeds(N, solver_mode);
    const progress = rasterconfig.multirootProgressRule(solver_mode);

    const ideal_x_plane = luca.cameraprojops.getIdealXPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );
    const ideal_y_plane = luca.cameraprojops.getIdealYPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y| {
        const row = scratch_y * subpx_dom.tile_size;
        @memset(
            subpx_scratch.mask[row + rast_bounds.start_x_u .. row + rast_bounds.end_x_u],
            false,
        );
    }

    var chunk = MultiRootSimdChunk{
        .scratch_idx = @splat(0),
        .px_f = @as([S]F, @splat(0)),
        .py_f = @as([S]F, @splat(0)),
        .count = 0,
    };
    var candidates_count: usize = 0;

    const v_lane_idx: VecSU = std.simd.iota(usize, S);
    const v_end_x: VecSU = @splat(rast_bounds.end_x_u);

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y| {
        const row = scratch_y * subpx_dom.tile_size;

        var scratch_x = rast_bounds.start_x_u;
        while (scratch_x < rast_bounds.end_x_u) : (scratch_x += S) {
            const idx = row + scratch_x;
            const valid = @as(VecSU, @splat(scratch_x)) + v_lane_idx < v_end_x;

            const ideal = loadIdealCenterPacket(
                ideal_x_plane,
                ideal_y_plane,
                idx,
                @min(S, rast_bounds.end_x_u - scratch_x),
            );

            const child_masks = if (edge_fun_mode == .pre_calc)
                hullmultiroot.HullMultiRoot.childMaskPreCalcSIMD(
                    leaves_pre_calc,
                    ideal.x,
                    ideal.y,
                    valid,
                )
            else
                hullmultiroot.HullMultiRoot.childMaskOnTheFlySIMD(
                    leaves_on_the_fly,
                    ideal.x,
                    ideal.y,
                    valid,
                );

            const valid_arr: [S]bool = valid;

            for (0..S) |lane| {
                if (!valid_arr[lane]) continue;

                const sample_idx = idx + lane;
                if (child_masks[lane] != 0) {
                    subpx_scratch.multi_root_candidate_indices[candidates_count] =
                        @intCast(sample_idx);
                    if (injective_children != 0)
                        subpx_scratch.multi_root_remaining[sample_idx] = child_masks[lane];
                    candidates_count += 1;
                    ctx_report.recordTessPasses(1);
                }
                ctx_report.recordTessChecks(1);
            }
        }
    }

    ctx_report.recordMultirootAdmitted(candidates_count);
    const candidates = subpx_scratch.multi_root_candidate_indices;
    for (seeds, 0..) |seed, seed_idx| {
        const injective: u8 = if (seed_idx + 1 < seeds.len) injective_children else 0;
        for (candidates[0..candidates_count]) |idx| {
            const ll = chunk.count;
            chunk.scratch_idx[ll] = idx;
            chunk.px_f[ll] = ideal_x_plane[idx];
            chunk.py_f[ll] = ideal_y_plane[idx];
            chunk.count += 1;

            if (chunk.count == S) solveMultiRootChunk(
                ScratchBuffs,
                GeomKern,
                report_mode,
                ctx_report,
                subpx_dom,
                nodes_coords,
                injective,
                progress,
                seed,
                &chunk,
                subpx_scratch,
            );
        }

        solveMultiRootChunk(
            ScratchBuffs,
            GeomKern,
            report_mode,
            ctx_report,
            subpx_dom,
            nodes_coords,
            injective,
            progress,
            seed,
            &chunk,
            subpx_scratch,
        );
        if (injective != 0) {
            var remaining_count: usize = 0;
            for (candidates[0..candidates_count]) |idx| {
                if (subpx_scratch.multi_root_remaining[idx] == 0) continue;
                candidates[remaining_count] = idx;
                remaining_count += 1;
            }
            ctx_report.recordMultirootEarly(seed_idx, candidates_count - remaining_count);
            candidates_count = remaining_count;
            if (candidates_count == 0) break;
        }
    }

    return shadeNewtonWinnersSIMD(
        ScratchBuffs,
        GeomKern,
        ShaderKern,
        ShaderData,
        ctx_rast,
        tile,
        overlap,
        subpx_dom,
        rast_bounds,
        nodes_coords,
        shader,
        shader_buf,
        subpx_scratch,
    );
}

fn solveMultiRootChunk(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_report: report.ReportContext(report_mode),
    subpx_dom: rasterengine_common.SubpxDom,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    injective_children: u8,
    progress: ?rasterconfig.NewtonProgress,
    seed: [2]F,
    chunk: *MultiRootSimdChunk,
    subpx_scratch: *ScratchBuffs,
) void {
    if (chunk.count == 0) return;

    const N = GeomKern.nodes_num;
    const v_px: VecSF = chunk.px_f;
    const v_py: VecSF = chunk.py_f;

    const v_lane_idx: VecSU = std.simd.iota(usize, S);
    const v_full_mask: VecSB = @splat(true);
    const v_chunk_mask: VecSB = if (chunk.count == S)
        v_full_mask
    else
        v_lane_idx < @as(VecSU, @splat(chunk.count));

    const result = GeomKern.solveWeightsNewtonSIMD(
        buildconfig.config.multiroot_newton_iter_max,
        nodes_coords,
        v_px,
        v_py,
        @splat(seed[0]),
        @splat(seed[1]),
        subpx_dom.x_off,
        subpx_dom.y_off,
        progress,
    );

    const v_solver_iters = @select(
        u8,
        v_chunk_mask,
        result.v_iters,
        @as(VecSU8, @splat(0)),
    );
    ctx_report.recordSolverIters(@intCast(@reduce(.Add, @as(@Vector(S, u16), v_solver_iters))));
    ctx_report.recordSolverCalls(chunk.count);
    ctx_report.recordMultirootPacket(chunk.count, S);

    const v_fail_mask = v_chunk_mask & !result.v_mask &
        (result.v_iters > @as(VecSU8, @splat(0)));
    if (@reduce(.Or, v_fail_mask)) {
        const v_fail_one: VecSU8 = @splat(1);
        const v_fail_zero: VecSU8 = @splat(0);
        const v_fail_count = @select(u8, v_fail_mask, v_fail_one, v_fail_zero);
        ctx_report.recordSolverDivergedCount(
            @intCast(@reduce(.Add, v_fail_count)),
        );
    }

    const v_conv_mask = v_chunk_mask & result.v_mask;
    if (!@reduce(.Or, v_conv_mask)) {
        chunk.count = 0;
        return;
    }

    var v_weights: [N]VecSF = undefined;
    luca.shapefun.shapeWeightsSIMD(
        N,
        result.v_xi_out,
        result.v_eta_out,
        &v_weights,
    );

    var v_z: VecSF = @splat(0);
    inline for (0..N) |nn| {
        v_z += v_weights[nn] * @as(VecSF, @splat(nodes_coords.z[nn]));
    }
    const v_inv_z = @as(VecSF, @splat(1)) / v_z;
    const v_active_mask = v_conv_mask &
        (v_inv_z > @as(VecSF, @splat(0))) &
        (v_inv_z < @as(VecSF, @splat(std.math.inf(F))));
    const active_mask_arr: [S]bool = v_active_mask;
    const xi_arr: [S]F = result.v_xi_out;
    const eta_arr: [S]F = result.v_eta_out;
    const inv_z_arr: [S]F = v_inv_z;

    for (0..chunk.count) |ll| {
        if (!active_mask_arr[ll]) continue;

        const xi = xi_arr[ll];
        const eta = eta_arr[ll];

        if (GeomKern.domViolation(xi, eta) > 0) continue;

        const state = newton.evaluateSolveState(
            N,
            chunk.px_f[ll] - subpx_dom.x_off,
            chunk.py_f[ll] - subpx_dom.y_off,
            nodes_coords.x,
            nodes_coords.y,
            nodes_coords.z,
            xi,
            eta,
        );

        if (state.norm_resid_mag > tol.newton.norm_resid) continue;

        const scratch_idx = chunk.scratch_idx[ll];

        if (injective_children != 0) {
            const remaining = &subpx_scratch.multi_root_remaining[scratch_idx];
            remaining.* = patchcertificate.resolve(N, remaining.*, injective_children, xi, eta, state.norm_resid_mag);
        }

        if (subpx_scratch.mask[scratch_idx] and
            inv_z_arr[ll] <= subpx_scratch.multi_root_inv_z[scratch_idx])
        {
            continue;
        }

        subpx_scratch.multi_root_inv_z[scratch_idx] = inv_z_arr[ll];
        subpx_scratch.mask[scratch_idx] = true;
        subpx_scratch.xi[scratch_idx] = xi_arr[ll];
        subpx_scratch.eta[scratch_idx] = eta_arr[ll];
    }
    chunk.count = 0;
}

fn rasterNewtonSIMDImpl(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    hull_adaptive: ?*const lm.NDArray(F),
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) !u64 {
    const N = GeomKern.nodes_num;

    const maybe_hull_adaptive = hull_adaptive;
    var elem_tess: hulladaptive.HullAdaptive.Tessellation(GeomKern.tess_triangles_num) = undefined;
    if (maybe_hull_adaptive) |rh| {
        const hx = rh.getSlice(&[_]usize{ overlap.elem_idx, 0, 0 }, 1);
        const hy = rh.getSlice(&[_]usize{ overlap.elem_idx, 1, 0 }, 1);
        elem_tess = hulladaptive.HullAdaptive.makeTessellation(
            N,
            GeomKern.hull_nodes_num,
            GeomKern.tess_triangles_num,
            hx,
            hy,
        );
        if (ctx_rast.config.advanced.solver.oneroot.edge_fun_mode == .pre_calc)
            elem_tess.prepareEdges();
    }
    const seed_mode = ctx_rast.config.advanced.solver.oneroot.newton_seed_mode;
    const seed_reuse = ctx_rast.config.advanced.solver.oneroot.newton_seed_reuse;
    const can_stream_dense = (seed_mode != .hull) and (seed_reuse == .off);

    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    std.debug.assert(subpx_scratch.image.rows_num <= std.math.maxInt(u8));
    const fields_num: u8 = @intCast(subpx_scratch.image.rows_num);

    var nodes_inv_z: [N]F = undefined;
    var v_nodes_z: [N]VecSF = undefined;
    var v_nodes_inv_z: [N]VecSF = undefined;
    inline for (0..N) |nn| {
        nodes_inv_z[nn] = 1.0 / nodes_coords.z[nn];
        v_nodes_z[nn] = @splat(nodes_coords.z[nn]);
        v_nodes_inv_z[nn] = @splat(nodes_inv_z[nn]);
    }
    const v_depth_tol: VecSF = @splat(tol.geometry.depth_buff_inv_z_cmp);

    var mask_cleared = false;
    var streamed_shaded_px: u64 = 0;
    var subpx_tess_pass_count: usize = 0;
    const v_lane_idx: VecSU = std.simd.iota(usize, S);
    const v_start_x_u: VecSU = @splat(rast_bounds.start_x_u);
    const v_bounds_end_x_u: VecSU = @splat(rast_bounds.end_x_u);

    const ideal_x_plane = luca.cameraprojops.getIdealXPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );
    const ideal_y_plane = luca.cameraprojops.getIdealYPlaneScratch(
        subpx_scratch.ideal_pix_cent,
    );

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y_u| {
        const row_offset = scratch_y_u * subpx_dom.tile_size;

        var scratch_x_u: usize = rast_bounds.start_x_u;
        while (scratch_x_u < rast_bounds.end_x_u) : (scratch_x_u += S) {
            const v_scratch_x_u: VecSU = @splat(scratch_x_u);
            const v_subpx_x_u = v_scratch_x_u + v_lane_idx;
            const v_x_mask = (v_subpx_x_u >= v_start_x_u) &
                (v_subpx_x_u < v_bounds_end_x_u);

            const scratch_idx = row_offset + scratch_x_u;
            const ideal = loadIdealCenterPacket(
                ideal_x_plane,
                ideal_y_plane,
                scratch_idx,
                @min(S, rast_bounds.end_x_u - scratch_x_u),
            );

            var v_mask_active = v_x_mask;
            var xi_arr: [S]F = @splat(0.0);
            var eta_arr: [S]F = @splat(0.0);

            if (maybe_hull_adaptive != null) {
                const edge_mode = ctx_rast.config.advanced.solver.oneroot.edge_fun_mode;
                const v_hull_in = if (seed_mode == .hull) blk: {
                    const v_hull_res: hulladaptive.HullAdaptive.CandidateSeedSIMD = elem_tess.isInSIMD(
                        ideal.x,
                        ideal.y,
                        edge_mode,
                    );
                    xi_arr = v_hull_res.v_seed_xi;
                    eta_arr = v_hull_res.v_seed_eta;
                    break :blk v_hull_res.v_is_in;
                } else blk: {
                    const init_seed = GeomKern.initSeedSIMD(seed_mode, null);
                    xi_arr = init_seed.v_xi;
                    eta_arr = init_seed.v_eta;
                    break :blk elem_tess.containsSIMD(
                        ideal.x,
                        ideal.y,
                        edge_mode,
                    );
                };

                const v_mask_one_u8: VecSU8 = @splat(1);
                const v_mask_zero_u8: VecSU8 = @splat(0);
                const v_tess_check_u8 = @select(
                    u8,
                    v_x_mask,
                    v_mask_one_u8,
                    v_mask_zero_u8,
                );
                ctx_report.recordTessChecks(@intCast(@reduce(.Add, v_tess_check_u8)));

                v_mask_active = v_x_mask & v_hull_in;
                const v_tess_pass_u8 = @select(
                    u8,
                    v_mask_active,
                    v_mask_one_u8,
                    v_mask_zero_u8,
                );
                ctx_report.recordTessPasses(@intCast(@reduce(.Add, v_tess_pass_u8)));
            } else {
                const init_seed = GeomKern.initSeed(
                    ctx_rast.config.advanced.solver.oneroot.newton_seed_mode,
                    null,
                );
                @memset(&xi_arr, init_seed.xi);
                @memset(&eta_arr, init_seed.eta);
            }

            if (!@reduce(.Or, v_mask_active)) continue;

            const is_full_active = @reduce(.And, v_mask_active);
            const stream_packet = can_stream_dense and
                (is_full_active or (comptime buildconfig.NewtonSimdStrat == .flush));

            if (stream_packet) {
                const v_xi_seed: VecSF = xi_arr;
                const v_eta_seed: VecSF = eta_arr;
                const result = if (is_full_active) blk: {
                    ctx_report.recordSolverCalls(S);
                    break :blk GeomKern.solveWeightsNewtonSIMD(
                        buildconfig.config.raster_newton_iter_max,
                        nodes_coords,
                        ideal.x,
                        ideal.y,
                        v_xi_seed,
                        v_eta_seed,
                        subpx_dom.x_off,
                        subpx_dom.y_off,
                        null,
                    );
                } else blk: {
                    const first_active = std.simd.firstTrue(v_mask_active).?;
                    const ix_arr: [S]F = ideal.x;
                    const iy_arr: [S]F = ideal.y;
                    const v_x_safe = @select(
                        F,
                        v_mask_active,
                        ideal.x,
                        @as(VecSF, @splat(ix_arr[first_active])),
                    );
                    const v_y_safe = @select(
                        F,
                        v_mask_active,
                        ideal.y,
                        @as(VecSF, @splat(iy_arr[first_active])),
                    );
                    const v_xi_safe = @select(
                        F,
                        v_mask_active,
                        v_xi_seed,
                        @as(VecSF, @splat(xi_arr[first_active])),
                    );
                    const v_eta_safe = @select(
                        F,
                        v_mask_active,
                        v_eta_seed,
                        @as(VecSF, @splat(eta_arr[first_active])),
                    );
                    const v_act_one: VecSU8 = @splat(1);
                    const v_act_zero: VecSU8 = @splat(0);
                    const v_act_cnt = @select(u8, v_mask_active, v_act_one, v_act_zero);
                    ctx_report.recordSolverCalls(@intCast(@reduce(.Add, v_act_cnt)));
                    break :blk GeomKern.solveWeightsNewtonSIMD(
                        buildconfig.config.raster_newton_iter_max,
                        nodes_coords,
                        v_x_safe,
                        v_y_safe,
                        v_xi_safe,
                        v_eta_safe,
                        subpx_dom.x_off,
                        subpx_dom.y_off,
                        null,
                    );
                };

                ctx_report.recordSolverIters(@intCast(@reduce(.Add, result.v_iters)));

                const v_converged_mask = if (is_full_active)
                    result.v_mask
                else
                    v_mask_active & result.v_mask;
                const v_fail_mask = if (is_full_active)
                    !result.v_mask
                else
                    v_mask_active & !result.v_mask;
                if (@reduce(.Or, v_fail_mask)) {
                    const v_fail_one: VecSU8 = @splat(1);
                    const v_fail_zero: VecSU8 = @splat(0);
                    const v_fail_count = @select(
                        u8,
                        v_fail_mask,
                        v_fail_one,
                        v_fail_zero,
                    );
                    ctx_report.recordSolverDivergedCount(
                        @intCast(@reduce(.Add, v_fail_count)),
                    );
                }

                if (@reduce(.Or, v_converged_mask)) {
                    var v_xi_valid = result.v_xi_out;
                    var v_eta_valid = result.v_eta_out;
                    if (!@reduce(.And, v_converged_mask)) {
                        const first = std.simd.firstTrue(v_converged_mask).?;
                        const xi_out_arr: [S]F = v_xi_valid;
                        const eta_out_arr: [S]F = v_eta_valid;
                        const v_first_xi: VecSF = @splat(xi_out_arr[first]);
                        const v_first_eta: VecSF = @splat(eta_out_arr[first]);
                        v_xi_valid = @select(F, v_converged_mask, v_xi_valid, v_first_xi);
                        v_eta_valid = @select(F, v_converged_mask, v_eta_valid, v_first_eta);
                    }

                    var v_weights: [N]VecSF = undefined;
                    luca.shapefun.shapeWeightsSIMD(
                        N,
                        v_xi_valid,
                        v_eta_valid,
                        &v_weights,
                    );

                    var v_sum_z: VecSF = @splat(0.0);
                    inline for (0..N) |nn| {
                        v_sum_z = @mulAdd(VecSF, v_weights[nn], v_nodes_z[nn], v_sum_z);
                    }
                    const v_inv_z: VecSF = @as(VecSF, @splat(1.0)) / v_sum_z;

                    const v_old_inv_z = luca.simdops.loadVecSF(
                        subpx_scratch.inv_z,
                        scratch_idx,
                    );
                    const v_depth_mask = v_converged_mask &
                        (v_inv_z + v_depth_tol >= v_old_inv_z);

                    if (@reduce(.Or, v_depth_mask)) {
                        const v_new_inv_z = @select(
                            F,
                            v_depth_mask,
                            v_inv_z,
                            v_old_inv_z,
                        );
                        luca.simdops.storeVecSF(
                            subpx_scratch.inv_z,
                            scratch_idx,
                            v_new_inv_z,
                        );

                        const first_hit = std.simd.firstTrue(v_depth_mask).?;
                        const last_hit = std.simd.lastTrue(v_depth_mask).?;
                        const min_x_hit = scratch_x_u + first_hit;
                        const max_x_hit = scratch_x_u + last_hit;
                        if (min_x_hit < subpx_scratch.touched_min_x[scratch_y_u]) {
                            subpx_scratch.touched_min_x[scratch_y_u] = min_x_hit;
                        }
                        if (max_x_hit > subpx_scratch.touched_max_x[scratch_y_u]) {
                            subpx_scratch.touched_max_x[scratch_y_u] = max_x_hit;
                        }

                        const v_hit_one: VecSU8 = @splat(1);
                        const v_hit_zero: VecSU8 = @splat(0);
                        const v_hit_count = @select(
                            u8,
                            v_depth_mask,
                            v_hit_one,
                            v_hit_zero,
                        );
                        streamed_shaded_px += @intCast(@reduce(.Add, v_hit_count));

                        const ctx_shade = luca.shadertypes.ShadeContext{
                            .frame_idx = ctx_rast.frame_idx,
                            .elem_idx = overlap.elem_idx,
                            .fields_num = fields_num,
                            .actual_fields = fields_num,
                            .scratch_idx = subpx_scratch.resolveImageIdx(
                                scratch_x_u,
                                scratch_y_u,
                                scratch_idx,
                            ),
                            .global_subx = rasterengine_common.globalSubpxForReport(
                                tile.scratch_px.x_min,
                                sub_samp,
                                scratch_x_u,
                            ),
                            .global_suby = rasterengine_common.globalSubpxForReport(
                                tile.scratch_px.y_min,
                                sub_samp,
                                scratch_y_u,
                            ),
                            .v_mask_active = v_depth_mask,
                            .simd_full_vector_store_safe = ScratchBuffs.simd_full_vector_store_safe,
                        };

                        ShaderKern.shadeSIMD(
                            GeomKern.coord_space,
                            ctx_shade,
                            v_depth_mask,
                            v_weights,
                            v_xi_valid,
                            v_eta_valid,
                            v_nodes_inv_z,
                            v_sum_z,
                            shader_buf,
                            shader,
                            &subpx_scratch.image,
                        );
                    }
                }
                continue;
            }

            if (!mask_cleared) {
                for (rast_bounds.start_y_u..rast_bounds.end_y_u) |clear_y_u| {
                    const clear_row = clear_y_u * subpx_dom.tile_size;
                    const mask_start = clear_row + rast_bounds.start_x_u;
                    const mask_end = clear_row + rast_bounds.end_x_u;
                    @memset(subpx_scratch.mask[mask_start..mask_end], false);
                }
                mask_cleared = true;
            }

            const mask_arr: [S]bool = v_mask_active;
            const x_arr_f: [S]F = ideal.x;
            const y_arr_f: [S]F = ideal.y;

            for (0..S) |ss| {
                if (!mask_arr[ss]) continue;

                var seed_xi = xi_arr[ss];
                var seed_eta = eta_arr[ss];
                if (ctx_rast.config.advanced.solver.oneroot.newton_seed_mode == .hull) {
                    const hull_seed = newton.NewtonSeed{ .xi = seed_xi, .eta = seed_eta };
                    const seed_quality = newton.evaluateSeedQuality(
                        GeomKern.nodes_num,
                        GeomKern.domViolation,
                        x_arr_f[ss] - subpx_dom.x_off,
                        y_arr_f[ss] - subpx_dom.y_off,
                        nodes_coords.x,
                        nodes_coords.y,
                        nodes_coords.z,
                        hull_seed,
                    );
                    if (!seed_quality.is_usable) {
                        const centroid_seed = GeomKern.initSeed(
                            ctx_rast.config.advanced.solver.oneroot.newton_seed_mode,
                            null,
                        );
                        seed_xi = centroid_seed.xi;
                        seed_eta = centroid_seed.eta;
                    }
                }

                const chunk_idx = subpx_tess_pass_count / S;
                const lane_idx = subpx_tess_pass_count % S;
                if (lane_idx == 0) {
                    subpx_scratch.simd_chunks[chunk_idx] = .{
                        .scratch_x_u = @as([S]usize, @splat(0)),
                        .scratch_y_u = @as([S]usize, @splat(0)),
                        .px_f = @as([S]F, @splat(0.0)),
                        .py_f = @as([S]F, @splat(0.0)),
                        .seed_xi = @as([S]F, @splat(0.0)),
                        .seed_eta = @as([S]F, @splat(0.0)),
                        .count = 0,
                    };
                }

                subpx_scratch.simd_chunks[chunk_idx].scratch_x_u[lane_idx] =
                    scratch_x_u + ss;
                subpx_scratch.simd_chunks[chunk_idx].scratch_y_u[lane_idx] =
                    scratch_y_u;
                subpx_scratch.simd_chunks[chunk_idx].px_f[lane_idx] =
                    x_arr_f[ss];
                subpx_scratch.simd_chunks[chunk_idx].py_f[lane_idx] =
                    y_arr_f[ss];
                subpx_scratch.simd_chunks[chunk_idx].seed_xi[lane_idx] =
                    seed_xi;
                subpx_scratch.simd_chunks[chunk_idx].seed_eta[lane_idx] =
                    seed_eta;
                subpx_scratch.simd_chunks[chunk_idx].count = lane_idx + 1;
                subpx_tess_pass_count += 1;
            }
        }
    }

    if (subpx_tess_pass_count == 0) {
        return streamed_shaded_px;
    }

    const subpx_simd_chunk_count = @divFloor(subpx_tess_pass_count + (S - 1), S);
    var seed_state = newton.NewtonSeedState{};
    const v_full_mask: VecSB = @splat(true);

    for (0..subpx_simd_chunk_count) |chunk_idx| {
        var subpx_simd_chunk = subpx_scratch.simd_chunks[chunk_idx];
        if (ctx_rast.config.advanced.solver.oneroot.newton_seed_reuse == .last_conv) {
            newton.applySeedReuseInPlace(
                subpx_simd_chunk.count,
                seed_state,
                subpx_simd_chunk.seed_xi[0..subpx_simd_chunk.count],
                subpx_simd_chunk.seed_eta[0..subpx_simd_chunk.count],
            );
        }

        const v_targ_x_f: VecSF = subpx_simd_chunk.px_f;
        const v_targ_y_f: VecSF = subpx_simd_chunk.py_f;
        const v_xi_seed: VecSF = subpx_simd_chunk.seed_xi;
        const v_eta_seed: VecSF = subpx_simd_chunk.seed_eta;
        const v_chunk_mask: VecSB = if (subpx_simd_chunk.count == S)
            v_full_mask
        else
            v_lane_idx < @as(VecSU, @splat(subpx_simd_chunk.count));

        const result = GeomKern.solveWeightsNewtonSIMD(
            buildconfig.config.raster_newton_iter_max,
            nodes_coords,
            v_targ_x_f,
            v_targ_y_f,
            v_xi_seed,
            v_eta_seed,
            subpx_dom.x_off,
            subpx_dom.y_off,
            null,
        );

        const v_solver_iters = @select(
            u8,
            v_chunk_mask,
            result.v_iters,
            @as(VecSU8, @splat(0)),
        );
        ctx_report.recordSolverIters(@intCast(@reduce(.Add, v_solver_iters)));
        ctx_report.recordSolverCalls(subpx_simd_chunk.count);

        const v_fail_mask = v_chunk_mask & !result.v_mask;
        if (@reduce(.Or, v_fail_mask)) {
            const v_fail_one: VecSU8 = @splat(1);
            const v_fail_zero: VecSU8 = @splat(0);
            const v_fail_count = @select(u8, v_fail_mask, v_fail_one, v_fail_zero);
            ctx_report.recordSolverDivergedCount(@intCast(@reduce(.Add, v_fail_count)));
        }

        const v_conv_mask = v_chunk_mask & result.v_mask;
        if (!@reduce(.Or, v_conv_mask)) continue;

        const v_scratch_idx =
            @as(VecSU, subpx_simd_chunk.scratch_y_u) *
            @as(VecSU, @splat(subpx_dom.tile_size)) +
            @as(VecSU, subpx_simd_chunk.scratch_x_u);
        const write_mask_arr: [S]bool = v_conv_mask;
        const write_xi_arr: [S]F = result.v_xi_out;
        const write_eta_arr: [S]F = result.v_eta_out;
        const scratch_idx_arr: [S]usize = v_scratch_idx;
        for (0..S) |jj| {
            if (!write_mask_arr[jj]) continue;
            const scratch_idx = scratch_idx_arr[jj];
            subpx_scratch.xi[scratch_idx] = write_xi_arr[jj];
            subpx_scratch.eta[scratch_idx] = write_eta_arr[jj];
            subpx_scratch.mask[scratch_idx] = true;
        }

        if (ctx_rast.config.advanced.solver.oneroot.newton_seed_reuse == .last_conv) {
            newton.updateSeedStateFromSIMDResult(
                &seed_state,
                v_chunk_mask,
                result.v_mask,
                result.v_xi_out,
                result.v_eta_out,
                result.v_resid_x,
                result.v_resid_y,
            );
        }
    }

    return streamed_shaded_px + shadeNewtonWinnersSIMD(
        ScratchBuffs,
        GeomKern,
        ShaderKern,
        ShaderData,
        ctx_rast,
        tile,
        overlap,
        subpx_dom,
        rast_bounds,
        nodes_coords,
        shader,
        shader_buf,
        subpx_scratch,
    );
}

const NewtonWinnerPacket = struct {
    active: VecSB,
    xi: VecSF,
    eta: VecSF,
};

inline fn loadNewtonWinnerPacket(
    mask: []const bool,
    xi: []const F,
    eta: []const F,
) ?NewtonWinnerPacket {
    const active: VecSB = if (mask.len == S) mask[0..S].* else blk: {
        var lanes: [S]bool = @splat(false);
        @memcpy(lanes[0..mask.len], mask);
        break :blk lanes;
    };
    if (@reduce(.And, active)) return .{
        .active = active,
        .xi = luca.simdops.loadVecSF(xi, 0),
        .eta = luca.simdops.loadVecSF(eta, 0),
    };

    const first = std.simd.firstTrue(active) orelse return null;
    // Only winners have written scratch coordinates. Fill inactive lanes from a real
    // root so shape functions and unmasked shader lookups receive valid inputs.
    var xi_lanes: [S]F = @splat(xi[first]);
    var eta_lanes: [S]F = @splat(eta[first]);
    inline for (0..S) |lane| {
        if (active[lane]) {
            xi_lanes[lane] = xi[lane];
            eta_lanes[lane] = eta[lane];
        }
    }
    return .{ .active = active, .xi = xi_lanes, .eta = eta_lanes };
}

inline fn shadeNewtonWinnersSIMD(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    ctx_rast: rasterfrontend.RasterContext,
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) u64 {
    const N = GeomKern.nodes_num;
    var shaded_px: u64 = 0;
    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    std.debug.assert(subpx_scratch.image.rows_num <= std.math.maxInt(u8));
    const fields_num: u8 = @intCast(subpx_scratch.image.rows_num);

    var nodes_inv_z: [N]F = undefined;
    var v_nodes_z: [N]VecSF = undefined;
    var v_nodes_inv_z: [N]VecSF = undefined;
    inline for (0..N) |nn| {
        nodes_inv_z[nn] = 1.0 / nodes_coords.z[nn];
        v_nodes_z[nn] = @splat(nodes_coords.z[nn]);
        v_nodes_inv_z[nn] = @splat(nodes_inv_z[nn]);
    }

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y_u| {
        const row_offset = scratch_y_u * subpx_dom.tile_size;

        var scratch_x_u = rast_bounds.start_x_u;
        while (scratch_x_u < rast_bounds.end_x_u) : (scratch_x_u += S) {
            const scratch_idx = row_offset + scratch_x_u;
            const lanes_num = @min(S, rast_bounds.end_x_u - scratch_x_u);
            const winners = loadNewtonWinnerPacket(
                subpx_scratch.mask[scratch_idx..][0..lanes_num],
                subpx_scratch.xi[scratch_idx..],
                subpx_scratch.eta[scratch_idx..],
            ) orelse continue;
            const v_xi = winners.xi;
            const v_eta = winners.eta;

            var v_weights: [N]VecSF = undefined;
            luca.shapefun.shapeWeightsSIMD(N, v_xi, v_eta, &v_weights);

            var v_sum_z: VecSF = @splat(0.0);
            inline for (0..N) |nn| v_sum_z += v_weights[nn] * v_nodes_z[nn];
            const v_inv_z: VecSF = @as(VecSF, @splat(1.0)) / v_sum_z;

            const v_old_inv_z = luca.simdops.loadVecSF(
                subpx_scratch.inv_z,
                scratch_idx,
            );
            const v_depth_tol: VecSF = @splat(tol.geometry.depth_buff_inv_z_cmp);
            const v_depth_mask = winners.active & (v_inv_z + v_depth_tol >= v_old_inv_z);

            if (!@reduce(.Or, v_depth_mask)) continue;

            const v_new_inv_z = @select(F, v_depth_mask, v_inv_z, v_old_inv_z);

            luca.simdops.storeVecSF(subpx_scratch.inv_z, scratch_idx, v_new_inv_z);
            const v_subpx_z: VecSF = v_sum_z;

            const lane_depth_mask: [S]bool = v_depth_mask;
            inline for (0..S) |ll| {
                if (lane_depth_mask[ll]) {
                    const touched_x_u = scratch_x_u + ll;
                    if (touched_x_u < subpx_scratch.touched_min_x[scratch_y_u]) {
                        subpx_scratch.touched_min_x[scratch_y_u] = touched_x_u;
                    }
                    if (touched_x_u > subpx_scratch.touched_max_x[scratch_y_u]) {
                        subpx_scratch.touched_max_x[scratch_y_u] = touched_x_u;
                    }
                }
            }

            const v_hit_one: VecSU8 = @splat(1);
            const v_hit_zero: VecSU8 = @splat(0);
            const v_hit_count = @select(u8, v_depth_mask, v_hit_one, v_hit_zero);
            shaded_px += @intCast(@reduce(.Add, v_hit_count));

            const ctx_shade = luca.shadertypes.ShadeContext{
                .frame_idx = ctx_rast.frame_idx,
                .elem_idx = overlap.elem_idx,
                .fields_num = fields_num,
                .actual_fields = fields_num,
                .scratch_idx = subpx_scratch.resolveImageIdx(
                    scratch_x_u,
                    scratch_y_u,
                    scratch_idx,
                ),
                .global_subx = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.x_min,
                    sub_samp,
                    scratch_x_u,
                ),
                .global_suby = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.y_min,
                    sub_samp,
                    scratch_y_u,
                ),
                .v_mask_active = v_depth_mask,
                .simd_full_vector_store_safe = ScratchBuffs.simd_full_vector_store_safe,
            };

            ShaderKern.shadeSIMD(
                GeomKern.coord_space,
                ctx_shade,
                v_depth_mask,
                v_weights,
                v_xi,
                v_eta,
                v_nodes_inv_z,
                v_subpx_z,
                shader_buf,
                shader,
                &subpx_scratch.image,
            );
        }
    }

    return shaded_px;
}

fn rasterSteppedSIMD(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) !u64 {
    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    const tile_subpx_x = @as(isize, tile.scratch_px.x_min) *
        @as(isize, @intCast(sub_samp));
    const tile_subpx_y = @as(isize, tile.scratch_px.y_min) *
        @as(isize, @intCast(sub_samp));
    const start_subx_global = tile_subpx_x + @as(isize, @intCast(rast_bounds.start_x_u));
    const start_suby_global = tile_subpx_y + @as(isize, @intCast(rast_bounds.start_y_u));
    const width = rast_bounds.end_x_u - rast_bounds.start_x_u;
    const height = rast_bounds.end_y_u - rast_bounds.start_y_u;
    const aligned_width = std.mem.alignForward(usize, width, S);
    const max_x_steps = if (aligned_width > 0) aligned_width - 1 else 0;
    const max_y_steps = if (height > 0) height - 1 else 0;

    if (rasterengine_common.Tri3FixedEdges.init(
        nodes_coords,
        sub_samp,
        start_subx_global,
        start_suby_global,
        max_x_steps,
        max_y_steps,
    )) |fixed| {
        return rasterSteppedSIMDFixP(
            ScratchBuffs,
            GeomKern,
            ShaderKern,
            ShaderData,
            report_mode,
            ctx_rast,
            ctx_report,
            tile,
            overlap,
            subpx_dom,
            rast_bounds,
            nodes_coords,
            shader,
            shader_buf,
            subpx_scratch,
            fixed,
        );
    }

    return rasterSteppedSIMDFloat(
        ScratchBuffs,
        GeomKern,
        ShaderKern,
        ShaderData,
        report_mode,
        ctx_rast,
        ctx_report,
        tile,
        overlap,
        subpx_dom,
        rast_bounds,
        nodes_coords,
        shader,
        shader_buf,
        subpx_scratch,
    );
}

fn rasterSteppedSIMDFixP(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
    fixed: rasterengine_common.Tri3FixedEdges,
) !u64 {
    var shaded_px: u64 = 0;
    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    std.debug.assert(subpx_scratch.image.rows_num <= std.math.maxInt(u8));
    const fields_num: u8 = @intCast(subpx_scratch.image.rows_num);

    var x: [3]F = undefined;
    var y: [3]F = undefined;
    var z: [3]F = undefined;
    var inv_z_node: [3]F = undefined;
    inline for (0..3) |nn| {
        x[nn] = nodes_coords.x[nn];
        y[nn] = nodes_coords.y[nn];
        z[nn] = nodes_coords.z[nn];
        inv_z_node[nn] = 1.0 / z[nn];
    }

    const is_const_depth = z[0] == z[1] and z[1] == z[2];
    const v_nodes_inv_z = GeomKern.getSIMDInvZ(nodes_coords);

    const v_start_x_u: VecSU = @splat(rast_bounds.start_x_u);
    const v_end_x_u: VecSU = @splat(rast_bounds.end_x_u);

    var v_lane_i: buildconfig.VecSTri3FixedEdge = undefined;
    inline for (0..S) |ii| {
        v_lane_i[ii] = @intCast(ii);
    }
    const step_group: buildconfig.Tri3FixedEdge = @intCast(S);
    var v_step_x_s: [3]buildconfig.VecSTri3FixedEdge = undefined;
    inline for (0..3) |nn| {
        v_step_x_s[nn] = @splat(fixed.step_x[nn] * step_group);
    }
    const v_fixed_inv_area: VecSF = @splat(fixed.inv_area);
    const v_edge_min: buildconfig.VecSTri3FixedEdge =
        @splat(-fixed.edge_tol);

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y_u| {
        const row_offset = scratch_y_u * subpx_dom.tile_size;
        const y_steps: buildconfig.Tri3FixedEdge = @intCast(
            scratch_y_u - rast_bounds.start_y_u,
        );

        var edge_row: [3]buildconfig.Tri3FixedEdge = undefined;
        var v_edge: [3]buildconfig.VecSTri3FixedEdge = undefined;
        inline for (0..3) |nn| {
            edge_row[nn] = fixed.start[nn] + y_steps * fixed.step_y[nn];
            v_edge[nn] =
                @as(buildconfig.VecSTri3FixedEdge, @splat(edge_row[nn])) +
                v_lane_i * @as(
                    buildconfig.VecSTri3FixedEdge,
                    @splat(fixed.step_x[nn]),
                );
        }

        var scratch_x_u = rast_bounds.start_x_u;
        while (scratch_x_u < rast_bounds.end_x_u) : ({
            scratch_x_u += S;
            inline for (0..3) |nn| {
                v_edge[nn] += v_step_x_s[nn];
            }
        }) {
            const v_lane_idx_u: VecSU = std.simd.iota(usize, S);
            const v_scratch_x_u: VecSU = @splat(scratch_x_u);
            const v_subpx_x_u = v_scratch_x_u + v_lane_idx_u;
            const v_x_mask = (v_subpx_x_u >= v_start_x_u) & (v_subpx_x_u < v_end_x_u);
            const v_in_tri = (v_edge[0] >= v_edge_min) &
                (v_edge[1] >= v_edge_min) &
                (v_edge[2] >= v_edge_min);
            const v_mask_active = v_x_mask & v_in_tri;

            const scratch_idx = row_offset + scratch_x_u;

            ctx_report.recordSolverCalls(S);
            var v_w0: VecSF = undefined;
            var v_w1: VecSF = undefined;
            var v_w2: VecSF = undefined;
            var v_inv_z: VecSF = undefined;

            if (!@reduce(.Or, v_mask_active)) continue;

            {
                v_w1 = @as(VecSF, @floatFromInt(v_edge[1])) * v_fixed_inv_area;
                v_w2 = @as(VecSF, @floatFromInt(v_edge[2])) * v_fixed_inv_area;
                v_w0 = @as(VecSF, @splat(1.0)) - v_w1 - v_w2;
                const v_inv_z_tail = @mulAdd(
                    VecSF,
                    v_w1,
                    @as(VecSF, @splat(inv_z_node[1])),
                    v_w2 * @as(VecSF, @splat(inv_z_node[2])),
                );
                v_inv_z = if (is_const_depth)
                    @as(VecSF, @splat(inv_z_node[0]))
                else
                    @mulAdd(
                        VecSF,
                        v_w0,
                        @as(VecSF, @splat(inv_z_node[0])),
                        v_inv_z_tail,
                    );
            }

            const v_old_inv_z = luca.simdops.loadVecSF(subpx_scratch.inv_z, scratch_idx);
            const v_depth_tol: VecSF = @splat(tol.geometry.depth_buff_inv_z_cmp);
            const v_depth_mask = v_mask_active & (v_inv_z + v_depth_tol >= v_old_inv_z);
            if (!@reduce(.Or, v_depth_mask)) continue;

            const v_new_inv_z = @select(F, v_depth_mask, v_inv_z, v_old_inv_z);
            luca.simdops.storeVecSF(subpx_scratch.inv_z, scratch_idx, v_new_inv_z);

            const shading = interpolateTri3ShadePacket(
                .stepped,
                is_const_depth,
                v_depth_mask,
                .{ v_w0, v_w1, v_w2 },
                v_inv_z,
                v_nodes_inv_z,
            );

            const v_depth_mask_arr: [S]bool = v_depth_mask;
            inline for (0..S) |ll| {
                if (v_depth_mask_arr[ll]) {
                    const touched_x_u = scratch_x_u + ll;
                    if (touched_x_u < subpx_scratch.touched_min_x[scratch_y_u]) {
                        subpx_scratch.touched_min_x[scratch_y_u] = touched_x_u;
                    }
                    if (touched_x_u > subpx_scratch.touched_max_x[scratch_y_u]) {
                        subpx_scratch.touched_max_x[scratch_y_u] = touched_x_u;
                    }
                }
            }

            const v_hit_one: VecSU8 = @splat(1);
            const v_hit_zero: VecSU8 = @splat(0);
            const v_hit_count = @select(u8, v_depth_mask, v_hit_one, v_hit_zero);
            shaded_px += @intCast(@reduce(.Add, v_hit_count));

            const ctx_shade = luca.shadertypes.ShadeContext{
                .frame_idx = ctx_rast.frame_idx,
                .elem_idx = overlap.elem_idx,
                .fields_num = fields_num,
                .actual_fields = fields_num,
                .scratch_idx = subpx_scratch.resolveImageIdx(
                    scratch_x_u,
                    scratch_y_u,
                    scratch_idx,
                ),
                .global_subx = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.x_min,
                    sub_samp,
                    scratch_x_u,
                ),
                .global_suby = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.y_min,
                    sub_samp,
                    scratch_y_u,
                ),
                .v_mask_active = v_depth_mask,
                .simd_full_vector_store_safe = ScratchBuffs.simd_full_vector_store_safe,
            };

            ShaderKern.shadeSIMD(
                GeomKern.coord_space,
                ctx_shade,
                v_depth_mask,
                shading.weights,
                shading.xi,
                shading.eta,
                v_nodes_inv_z,
                shading.subpx_z,
                shader_buf,
                shader,
                &subpx_scratch.image,
            );
        }
    }

    return shaded_px;
}

fn rasterSteppedSIMDFloat(
    comptime ScratchBuffs: type,
    comptime GeomKern: type,
    comptime ShaderKern: type,
    comptime ShaderData: type,
    comptime report_mode: rasterconfig.ReportMode,
    ctx_rast: rasterfrontend.RasterContext,
    ctx_report: report.ReportContext(report_mode),
    tile: elemtilebinning.ActiveTile,
    overlap: elemtilebinning.OverlapBBox,
    subpx_dom: rasterengine_common.SubpxDom,
    rast_bounds: rasterengine_common.RasterBounds,
    nodes_coords: rasterfrontend.Vec3Slices(F),
    shader: *const ShaderData,
    shader_buf: *const ShaderKern.LocalBuff,
    subpx_scratch: *ScratchBuffs,
) !u64 {
    var shaded_px: u64 = 0;
    const sub_samp: usize = @intCast(ctx_rast.camera.sub_sample);
    std.debug.assert(subpx_scratch.image.rows_num <= std.math.maxInt(u8));
    const fields_num: u8 = @intCast(subpx_scratch.image.rows_num);

    var x: [3]F = undefined;
    var y: [3]F = undefined;
    var z: [3]F = undefined;
    var inv_z_node: [3]F = undefined;
    inline for (0..3) |nn| {
        x[nn] = nodes_coords.x[nn];
        y[nn] = nodes_coords.y[nn];
        z[nn] = nodes_coords.z[nn];
        inv_z_node[nn] = 1.0 / z[nn];
    }

    const dx: [2]F = .{ x[2] - x[0], x[1] - x[0] };
    const dy: [2]F = .{ y[1] - y[0], y[2] - y[0] };
    const area = @mulAdd(F, dx[0], dy[0], -(dy[1] * dx[1]));
    const inv_area = 1.0 / area;

    var a: [3]F = undefined;
    var b: [3]F = undefined;
    var c: [3]F = undefined;
    a[0] = (y[2] - y[1]) * inv_area;
    a[1] = (y[0] - y[2]) * inv_area;
    a[2] = (y[1] - y[0]) * inv_area;
    b[0] = (x[1] - x[2]) * inv_area;
    b[1] = (x[2] - x[0]) * inv_area;
    b[2] = (x[0] - x[1]) * inv_area;
    c[0] = @mulAdd(F, x[2], y[1], -(x[1] * y[2])) * inv_area;
    c[1] = @mulAdd(F, x[0], y[2], -(x[2] * y[0])) * inv_area;
    c[2] = @mulAdd(F, x[1], y[0], -(x[0] * y[1])) * inv_area;

    const step = subpx_dom.step;
    const offset = subpx_dom.offset;

    var dw_dx: [3]F = undefined;
    var dw_dy: [3]F = undefined;
    inline for (0..3) |nn| {
        dw_dx[nn] = a[nn] * step;
        dw_dy[nn] = b[nn] * step;
    }

    const tile_subx_off = @as(isize, tile.scratch_px.x_min) *
        @as(isize, @intCast(sub_samp));
    const tile_suby_off = @as(isize, tile.scratch_px.y_min) *
        @as(isize, @intCast(sub_samp));

    const is_const_depth = z[0] == z[1] and z[1] == z[2];
    const v_nodes_inv_z = GeomKern.getSIMDInvZ(nodes_coords);

    const edge_tol = tol.edge.tri_weight_inclusion;

    const start_subx_global = tile_subx_off +
        @as(isize, @intCast(rast_bounds.start_x_u));
    const start_suby_global = tile_suby_off +
        @as(isize, @intCast(rast_bounds.start_y_u));

    const start_subx_f = @as(F, @floatFromInt(start_subx_global));
    const start_suby_f = @as(F, @floatFromInt(start_suby_global));
    const x_start_pix = @mulAdd(F, start_subx_f, step, offset);
    const y_start_pix = @mulAdd(F, start_suby_f, step, offset);

    var w_start_y: [3]F = undefined;
    var w_start: [3]F = undefined;
    inline for (0..3) |nn| {
        w_start_y[nn] = @mulAdd(F, b[nn], y_start_pix, c[nn]);
        w_start[nn] = @mulAdd(F, a[nn], x_start_pix, w_start_y[nn]);
    }

    const v_start_x_u: VecSU = @splat(rast_bounds.start_x_u);
    const v_end_x_u: VecSU = @splat(rast_bounds.end_x_u);

    var v_lane_f: VecSF = undefined;
    inline for (0..S) |ii| {
        v_lane_f[ii] = @as(F, @floatFromInt(ii));
    }

    var v_dw_dx_s: [3]VecSF = undefined;
    inline for (0..3) |nn| {
        v_dw_dx_s[nn] = @as(VecSF, @splat(dw_dx[nn] * @as(F, @floatFromInt(S))));
    }

    for (rast_bounds.start_y_u..rast_bounds.end_y_u) |scratch_y_u| {
        const row_offset = scratch_y_u * subpx_dom.tile_size;
        const y_steps = @as(F, @floatFromInt(scratch_y_u - rast_bounds.start_y_u));

        var w_row: [3]F = undefined;
        inline for (0..3) |nn| {
            w_row[nn] = @mulAdd(F, y_steps, dw_dy[nn], w_start[nn]);
        }

        var v_w: [3]VecSF = undefined;
        inline for (0..3) |nn| {
            v_w[nn] = @mulAdd(
                VecSF,
                @as(VecSF, @splat(dw_dx[nn])),
                v_lane_f,
                @as(VecSF, @splat(w_row[nn])),
            );
        }

        var scratch_x_u = rast_bounds.start_x_u;
        while (scratch_x_u < rast_bounds.end_x_u) : ({
            scratch_x_u += S;
            inline for (0..3) |nn| {
                v_w[nn] += v_dw_dx_s[nn];
            }
        }) {
            const v_lane_idx_u: VecSU = std.simd.iota(usize, S);
            const v_scratch_x_u: VecSU = @splat(scratch_x_u);
            const v_subpx_x_u = v_scratch_x_u + v_lane_idx_u;
            const v_x_mask = (v_subpx_x_u >= v_start_x_u) &
                (v_subpx_x_u < v_end_x_u);

            const v_edge_tol: VecSF = @splat(-edge_tol);
            const v_in_tri = (v_w[0] >= v_edge_tol) &
                (v_w[1] >= v_edge_tol) &
                (v_w[2] >= v_edge_tol);
            const v_mask_active = v_x_mask & v_in_tri;

            const scratch_idx = row_offset + scratch_x_u;

            ctx_report.recordSolverCalls(S);

            const v_inv_z_tail = @mulAdd(
                VecSF,
                v_w[1],
                @as(VecSF, @splat(inv_z_node[1])),
                v_w[2] * @as(VecSF, @splat(inv_z_node[2])),
            );

            const v_inv_z = if (is_const_depth)
                @as(VecSF, @splat(inv_z_node[0]))
            else
                @mulAdd(
                    VecSF,
                    v_w[0],
                    @as(VecSF, @splat(inv_z_node[0])),
                    v_inv_z_tail,
                );

            if (!@reduce(.Or, v_mask_active)) continue;

            const v_old_inv_z = luca.simdops.loadVecSF(subpx_scratch.inv_z, scratch_idx);
            const v_depth_tol: VecSF = @splat(tol.geometry.depth_buff_inv_z_cmp);
            const v_depth_mask = v_mask_active & (v_inv_z + v_depth_tol >= v_old_inv_z);

            if (!@reduce(.Or, v_depth_mask)) continue;

            const v_new_inv_z = @select(F, v_depth_mask, v_inv_z, v_old_inv_z);
            luca.simdops.storeVecSF(subpx_scratch.inv_z, scratch_idx, v_new_inv_z);

            const shading = interpolateTri3ShadePacket(
                .stepped,
                is_const_depth,
                v_depth_mask,
                v_w,
                v_inv_z,
                v_nodes_inv_z,
            );

            const v_depth_mask_arr: [S]bool = v_depth_mask;
            inline for (0..S) |ll| {
                if (v_depth_mask_arr[ll]) {
                    const touched_x_u = scratch_x_u + ll;
                    if (touched_x_u < subpx_scratch.touched_min_x[scratch_y_u]) {
                        subpx_scratch.touched_min_x[scratch_y_u] = touched_x_u;
                    }
                    if (touched_x_u > subpx_scratch.touched_max_x[scratch_y_u]) {
                        subpx_scratch.touched_max_x[scratch_y_u] = touched_x_u;
                    }
                }
            }

            const v_hit_one: VecSU8 = @splat(1);
            const v_hit_zero: VecSU8 = @splat(0);
            const v_hit_count = @select(u8, v_depth_mask, v_hit_one, v_hit_zero);
            shaded_px += @intCast(@reduce(.Add, v_hit_count));

            const ctx_shade = luca.shadertypes.ShadeContext{
                .frame_idx = ctx_rast.frame_idx,
                .elem_idx = overlap.elem_idx,
                .fields_num = fields_num,
                .actual_fields = fields_num,
                .scratch_idx = subpx_scratch.resolveImageIdx(
                    scratch_x_u,
                    scratch_y_u,
                    scratch_idx,
                ),
                .global_subx = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.x_min,
                    sub_samp,
                    scratch_x_u,
                ),
                .global_suby = rasterengine_common.globalSubpxForReport(
                    tile.scratch_px.y_min,
                    sub_samp,
                    scratch_y_u,
                ),
                .v_mask_active = v_depth_mask,
                .simd_full_vector_store_safe = ScratchBuffs.simd_full_vector_store_safe,
            };

            ShaderKern.shadeSIMD(
                GeomKern.coord_space,
                ctx_shade,
                v_depth_mask,
                shading.weights,
                shading.xi,
                shading.eta,
                v_nodes_inv_z,
                shading.subpx_z,
                shader_buf,
                shader,
                &subpx_scratch.image,
            );
        }
    }

    return shaded_px;
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

test "ideal centre packets do not load past the valid span" {
    var x: [S + 1]F = undefined;
    var y: [S + 1]F = undefined;
    for (&x, &y, 0..) |*xx, *yy, ii| {
        xx.* = @floatFromInt(ii + 1);
        yy.* = -xx.*;
    }

    // End the input slice at the last valid centre, with no readable padding.
    for (1..S + 1) |lanes_num| {
        const end = 1 + lanes_num;
        const packet = loadIdealCenterPacket(x[0..end], y[0..end], 1, lanes_num);
        inline for (0..S) |lane| {
            const src = if (lane < lanes_num) 1 + lane else 1;
            try std.testing.expectEqual(x[src], packet.x[lane]);
            try std.testing.expectEqual(y[src], packet.y[lane]);
        }
    }
}

test "triangle shading packets interpolate inactive lanes from a depth winner" {
    if (S < 2) return;
    const all: VecSB = @splat(true);
    var valid_weights: [3]VecSF = .{ @splat(0.5), @splat(0.25), @splat(0.25) };
    // Lane 1 is the first winner, with different weights from later winners.
    valid_weights[0][1] = 0.25;
    valid_weights[1][1] = 0.5;
    const nodes_inv_z: [3]VecSF = .{ @splat(1.0), @splat(0.5), @splat(0.25) };
    const inv_z = valid_weights[0] * nodes_inv_z[0] + valid_weights[1] * nodes_inv_z[1] +
        valid_weights[2] * nodes_inv_z[2];
    var active = all;
    active[0] = false;
    var mixed_weights = valid_weights;
    mixed_weights[0][0] = -1.0;
    mixed_weights[1][0] = 2.0;
    mixed_weights[2][0] = 0.0;
    var mixed_inv_z = inv_z;
    mixed_inv_z[0] = 0.0;

    inline for (.{ .direct, .stepped }) |mode| {
        const full = interpolateTri3ShadePacket(mode, false, all, valid_weights, inv_z, nodes_inv_z);
        const mixed = interpolateTri3ShadePacket(mode, false, active, mixed_weights, mixed_inv_z, nodes_inv_z);
        inline for (0..S) |lane| {
            const src = if (lane == 0) 1 else lane;
            for (0..3) |nn| try std.testing.expectEqual(valid_weights[nn][src], mixed.weights[nn][lane]);
            try std.testing.expectEqual(full.xi[src], mixed.xi[lane]);
            try std.testing.expectEqual(full.eta[src], mixed.eta[lane]);
            try std.testing.expectEqual(full.subpx_z[src], mixed.subpx_z[lane]);
        }
        try std.testing.expectEqual(@as(F, 4.0 / 9.0), mixed.xi[0]);
        try std.testing.expectEqual(@as(F, 1.0 / 9.0), mixed.eta[0]);
        try std.testing.expectEqual(@as(F, 16.0 / 9.0), mixed.subpx_z[0]);
    }

    const flat_inv_z: VecSF = @splat(0.5);
    const flat = interpolateTri3ShadePacket(.stepped, true, active, mixed_weights, flat_inv_z, .{ flat_inv_z, flat_inv_z, flat_inv_z });
    try std.testing.expectEqual(@as(F, 0.5), flat.xi[0]);
    try std.testing.expectEqual(@as(F, 0.25), flat.eta[0]);
    try std.testing.expectEqual(@as(F, 2.0), flat.subpx_z[0]);
}

test "Newton winner packets exclude poisoned scratch coordinates" {
    const none: [S]bool = @splat(false);
    const poison: [S]F = @splat(std.math.nan(F));
    try std.testing.expect(loadNewtonWinnerPacket(&none, &poison, &poison) == null);

    var xi: [S]F = undefined;
    var eta: [S]F = undefined;
    for (0..S) |lane| {
        xi[lane] = @as(F, @floatFromInt(lane + 1)) / @as(F, @floatFromInt(S));
        eta[lane] = -xi[lane];
    }
    const all: [S]bool = @splat(true);
    const full = loadNewtonWinnerPacket(&all, &xi, &eta).?;
    try std.testing.expectEqual(@as(VecSB, all), full.active);
    try std.testing.expectEqual(@as(VecSF, xi), full.xi);
    try std.testing.expectEqual(@as(VecSF, eta), full.eta);

    if (S < 2) return;
    var mask = all;
    mask[0] = false;
    xi[0] = std.math.nan(F);
    eta[0] = std.math.inf(F);
    const sparse = loadNewtonWinnerPacket(&mask, &xi, &eta).?;
    try std.testing.expectEqual(@as(VecSB, mask), sparse.active);
    try std.testing.expectEqual(xi[1], sparse.xi[0]);
    try std.testing.expectEqual(eta[1], sparse.eta[0]);
    inline for (1..S) |lane| {
        try std.testing.expectEqual(xi[lane], sparse.xi[lane]);
        try std.testing.expectEqual(eta[lane], sparse.eta[lane]);
    }

    // Tail packets must not read any coordinates outside the logical row.
    const tail = loadNewtonWinnerPacket(all[0..1], xi[1..2], eta[1..2]).?;
    inline for (0..S) |lane| {
        try std.testing.expectEqual(lane == 0, tail.active[lane]);
        try std.testing.expectEqual(xi[1], tail.xi[lane]);
        try std.testing.expectEqual(eta[1], tail.eta[lane]);
    }
}

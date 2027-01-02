// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");
const luca = @import("luca");
const lm = @import("luca").lagomath;
const elemtilebinning = @import("elemtilebinning.zig");
const scratchresolve_common = @import("scratchresolve_common.zig");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;

const cfg = buildconfig.config;
const S = buildconfig.SimdWidth;
const VecSF = buildconfig.VecSF;

// --------------------------------------------------------------------------------------
// Public Entry-Point Functions
// --------------------------------------------------------------------------------------

pub fn avgScratchCoreSIMD(
    tile: elemtilebinning.ActiveTile,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    sub_samp: usize,
    spx_stride: usize,
    fields_num: u8,
    spx_image_scratch: *const lm.MatSlice(F),
    touched_min_x: []const usize,
    touched_max_x: []const usize,
    radius_x: usize,
    radius_y: usize,
    image_out_arr: *lm.NDArray(F),
) void {
    const core_x_min: usize = @intCast(tile.core_px.x_min);
    const core_y_min: usize = @intCast(tile.core_px.y_min);
    const cols_num = spx_image_scratch.cols_num;
    const sub_samp_f = @as(F, @floatFromInt(sub_samp));
    const inv_sub_samp_sq = 1.0 / (sub_samp_f * sub_samp_f);

    for (0..scratch_geom.core_h_px) |ii| {
        const image_px_y = core_y_min + ii;
        const spx_start_y = scratch_geom.core_start_y_subpx + sub_samp * ii;

        var min_x = scratch_geom.scratch_w_subpx;
        var max_x: usize = 0;

        const start_y = if (spx_start_y >= radius_y)
            spx_start_y - radius_y
        else
            0;
        const end_y = @min(
            scratch_geom.scratch_h_subpx - 1,
            spx_start_y + sub_samp - 1 + radius_y,
        );

        for (start_y..end_y + 1) |nn| {
            const r_min = touched_min_x[nn];
            const r_max = touched_max_x[nn];
            if (r_min <= r_max) {
                if (r_min < min_x) min_x = r_min;
                if (r_max > max_x) max_x = r_max;
            }
        }

        if (min_x > max_x) {
            continue;
        }

        const active_subpx_min = if (min_x >= radius_x)
            min_x - radius_x
        else
            0;
        const active_subpx_max = max_x + radius_x;

        var tx_start: usize = 0;
        if (active_subpx_min > scratch_geom.core_start_x_subpx) {
            tx_start = (active_subpx_min - scratch_geom.core_start_x_subpx) /
                sub_samp;
        }

        var tx_end: usize = scratch_geom.core_w_px - 1;
        if (active_subpx_max >= scratch_geom.core_start_x_subpx) {
            const calc_end =
                (active_subpx_max - scratch_geom.core_start_x_subpx) / sub_samp;
            if (calc_end < tx_end) {
                tx_end = calc_end;
            }
        } else {
            continue;
        }

        if (tx_start > tx_end) {
            continue;
        }

        var jj: usize = tx_start;
        if (sub_samp == 4 and S == 8) {
            while (jj + 1 <= tx_end) : (jj += 2) {
                const image_px_x0 = core_x_min + jj;
                const image_px_x1 = image_px_x0 + 1;
                const spx_start_x = scratch_geom.core_start_x_subpx + 4 * jj;
                std.debug.assert(spx_start_x + 8 <= scratch_geom.scratch_w_subpx);
                std.debug.assert(spx_start_y + 4 <= scratch_geom.scratch_h_subpx);

                for (0..fields_num) |ff| {
                    var sum_vec: VecSF = @splat(0.0);
                    const field_base = ff * cols_num + spx_start_x;
                    inline for (0..4) |row_idx| {
                        const offset = field_base + (spx_start_y + row_idx) * spx_stride;
                        const ptr = @as(
                            *const [8]F,
                            @ptrCast(&spx_image_scratch.slice[offset]),
                        );
                        sum_vec += ptr.*;
                    }
                    const sum_arr: [8]F = sum_vec;
                    const sum0 = (sum_arr[0] + sum_arr[1]) + (sum_arr[2] + sum_arr[3]);
                    const sum1 = (sum_arr[4] + sum_arr[5]) + (sum_arr[6] + sum_arr[7]);
                    const write_idx0 = image_out_arr.offset3(ff, image_px_y, image_px_x0);
                    const write_idx1 = image_out_arr.offset3(ff, image_px_y, image_px_x1);
                    image_out_arr.slice[write_idx0] = sum0 * inv_sub_samp_sq;
                    image_out_arr.slice[write_idx1] = sum1 * inv_sub_samp_sq;
                }
            }
        }

        while (jj <= tx_end) : (jj += 1) {
            const image_px_x = core_x_min + jj;
            const spx_start_x = scratch_geom.core_start_x_subpx + sub_samp * jj;

            // Direct resolve and averaging only visit core pixel subpx blocks, so the
            // full `sub_samp x sub_samp` region is guaranteed to be inside scratch.
            std.debug.assert(spx_start_x + sub_samp <= scratch_geom.scratch_w_subpx);
            std.debug.assert(spx_start_y + sub_samp <= scratch_geom.scratch_h_subpx);

            for (0..fields_num) |ff| {
                var field_sum: F = 0.0;

                if (sub_samp == 8 and S == 8) {
                    var sum_vec = @as(VecSF, @splat(0.0));

                    for (0..8) |row_idx| {
                        const scratch_row_offset = (spx_start_y + row_idx) * spx_stride;
                        const scratch_flat_idx = scratch_row_offset + spx_start_x;
                        const offset = ff * cols_num + scratch_flat_idx;
                        const ptr = @as(
                            *const [8]F,
                            @ptrCast(&spx_image_scratch.slice[offset]),
                        );
                        sum_vec += ptr.*;
                    }

                    field_sum = @reduce(.Add, sum_vec);
                } else if (sub_samp == 4) {
                    var sum_vec = @as(@Vector(4, F), @splat(0.0));

                    for (0..4) |row_idx| {
                        const scratch_row_offset = (spx_start_y + row_idx) * spx_stride;
                        const scratch_flat_idx = scratch_row_offset + spx_start_x;
                        const offset = ff * cols_num + scratch_flat_idx;
                        const ptr = @as(
                            *const [4]F,
                            @ptrCast(&spx_image_scratch.slice[offset]),
                        );
                        sum_vec += ptr.*;
                    }

                    field_sum = @reduce(.Add, sum_vec);
                } else if (sub_samp == 2) {
                    var sum_vec = @as(@Vector(2, F), @splat(0.0));

                    for (0..2) |row_idx| {
                        const scratch_row_offset = (spx_start_y + row_idx) * spx_stride;
                        const scratch_flat_idx = scratch_row_offset + spx_start_x;
                        const offset = ff * cols_num + scratch_flat_idx;
                        const ptr = @as(
                            *const [2]F,
                            @ptrCast(&spx_image_scratch.slice[offset]),
                        );
                        sum_vec += ptr.*;
                    }

                    field_sum = @reduce(.Add, sum_vec);
                } else {
                    for (0..sub_samp) |row_idx| {
                        const scratch_row_offset = (spx_start_y + row_idx) * spx_stride;
                        var col_idx: usize = 0;

                        while (col_idx < sub_samp) {
                            if (col_idx + S <= sub_samp) {
                                const scratch_flat_idx = scratch_row_offset +
                                    spx_start_x + col_idx;
                                const offset = ff * cols_num + scratch_flat_idx;

                                const val_vec = @as(
                                    VecSF,
                                    @as(
                                        *const [S]F,
                                        @ptrCast(
                                            &spx_image_scratch.slice[offset],
                                        ),
                                    ).*,
                                );

                                field_sum += @reduce(.Add, val_vec);
                                col_idx += S;
                            } else {
                                const scratch_flat_idx = scratch_row_offset +
                                    spx_start_x + col_idx;
                                field_sum += scratchresolve_common.getScratchField(
                                    spx_image_scratch,
                                    scratch_flat_idx,
                                    ff,
                                );
                                col_idx += 1;
                            }
                        }
                    }
                }
                const write_idx = image_out_arr.offset3(ff, image_px_y, image_px_x);
                image_out_arr.slice[write_idx] = field_sum * inv_sub_samp_sq;
            }
        }
    }
}

pub fn filterScratchSeparableSIMD(
    fields_num: u8,
    background_value: F,
    psf: luca.PreparedPSF,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    sub_samp: usize,
    spx_stride: usize,
    src: *const lm.MatSlice(F),
    tmp: *lm.MatSlice(F),
    dst: *lm.MatSlice(F),
    touched_min_x: []const usize,
    touched_max_x: []const usize,
) void {
    const radius_x = psf.radius_x_subpx;
    const radius_y = psf.radius_y_subpx;

    // Horizontal pass
    for (0..scratch_geom.scratch_h_subpx) |yy| {
        const min_x = touched_min_x[yy];
        const max_x = touched_max_x[yy];
        if (min_x > max_x) continue;

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;

        const xx_start = @max(scratch_geom.core_start_x_subpx, active_min);
        const xx_end = @min(
            scratch_geom.core_start_x_subpx +
                scratch_geom.core_w_px * sub_samp - 1,
            active_max,
        );
        if (xx_start > xx_end) continue;

        const interior_start = @max(xx_start, radius_x);
        const interior_limit = if (scratch_geom.scratch_w_subpx >= radius_x)
            @min(xx_end + 1, scratch_geom.scratch_w_subpx - radius_x)
        else
            0;

        for (0..fields_num) |ff| {
            const field_row_base = ff * src.cols_num + yy * spx_stride;
            var xx = xx_start;

            // Left border (guarded)
            while (xx < interior_start and xx + S <= xx_end + 1) : (xx += S) {
                var sum_h_vec = @as(VecSF, @splat(0.0));
                for (0..psf.weights_x.len) |kk| {
                    const x_off = @as(isize, @intCast(kk)) -
                        @as(isize, @intCast(radius_x));
                    const src_row_vec = loadScratchRowSIMD(
                        src,
                        @as(isize, @intCast(xx)) + x_off,
                        @as(isize, @intCast(yy)),
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );
                    sum_h_vec += src_row_vec * @as(VecSF, @splat(psf.weights_x[kk]));
                }
                storeScratchRowSIMD(tmp, xx, yy, spx_stride, ff, sum_h_vec);
            }

            // Unguarded interior (zero per-tap bounds checks)
            while (xx >= interior_start and xx + S <= interior_limit) : (xx += S) {
                var sum_h_vec = @as(VecSF, @splat(0.0));
                const base_col = xx - radius_x;
                for (0..psf.weights_x.len) |kk| {
                    const offset = field_row_base + base_col + kk;
                    const src_row_vec = @as(
                        VecSF,
                        @as(*const [S]F, @ptrCast(&src.slice[offset])).*,
                    );
                    sum_h_vec += src_row_vec * @as(VecSF, @splat(psf.weights_x[kk]));
                }
                storeScratchRowSIMD(tmp, xx, yy, spx_stride, ff, sum_h_vec);
            }

            // Right border (guarded)
            while (xx + S <= xx_end + 1) : (xx += S) {
                var sum_h_vec = @as(VecSF, @splat(0.0));
                for (0..psf.weights_x.len) |kk| {
                    const x_off = @as(isize, @intCast(kk)) -
                        @as(isize, @intCast(radius_x));
                    const src_row_vec = loadScratchRowSIMD(
                        src,
                        @as(isize, @intCast(xx)) + x_off,
                        @as(isize, @intCast(yy)),
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );
                    sum_h_vec += src_row_vec * @as(VecSF, @splat(psf.weights_x[kk]));
                }
                storeScratchRowSIMD(tmp, xx, yy, spx_stride, ff, sum_h_vec);
            }

            while (xx <= xx_end) : (xx += 1) {
                var sum_h: F = 0.0;

                for (0..psf.weights_x.len) |kk| {
                    const x_off = @as(
                        isize,
                        @intCast(kk),
                    ) - @as(isize, @intCast(radius_x));

                    sum_h += psf.weights_x[kk] * scratchresolve_common.sampleScratchOrBackground(
                        src,
                        @as(isize, @intCast(xx)) + x_off,
                        @as(isize, @intCast(yy)),
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );
                }

                scratchresolve_common.setScratchField(
                    tmp,
                    yy * spx_stride + xx,
                    ff,
                    sum_h,
                );
            }
        }
    }

    // Vertical pass
    const core_start_y = scratch_geom.core_start_y_subpx;
    const core_end_y = scratch_geom.core_start_y_subpx +
        scratch_geom.core_h_px * sub_samp - 1;

    for (core_start_y..core_end_y + 1) |yy| {
        var min_x = scratch_geom.scratch_w_subpx;
        var max_x: usize = 0;
        const start_y = if (yy >= radius_y) yy - radius_y else 0;
        const end_y = @min(scratch_geom.scratch_h_subpx - 1, yy + radius_y);

        for (start_y..end_y + 1) |nn| {
            const r_min = touched_min_x[nn];
            const r_max = touched_max_x[nn];
            if (r_min <= r_max) {
                if (r_min < min_x) min_x = r_min;
                if (r_max > max_x) max_x = r_max;
            }
        }

        if (min_x > max_x) continue;

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;

        const xx_start = @max(scratch_geom.core_start_x_subpx, active_min);
        const xx_end = @min(
            scratch_geom.core_start_x_subpx +
                scratch_geom.core_w_px * sub_samp - 1,
            active_max,
        );

        if (xx_start > xx_end) continue;

        const vert_interior = (yy >= radius_y) and
            (yy + radius_y < scratch_geom.scratch_h_subpx);

        for (0..fields_num) |ff| {
            const field_base = ff * tmp.cols_num;
            var xx = xx_start;

            if (vert_interior) {
                const base_row = yy - radius_y;
                while (xx + S <= xx_end + 1) : (xx += S) {
                    var sum_v_vec = @as(VecSF, @splat(0.0));
                    for (0..psf.weights_y.len) |kk| {
                        const offset = field_base + (base_row + kk) * spx_stride + xx;
                        const src_row_vec = @as(
                            VecSF,
                            @as(*const [S]F, @ptrCast(&tmp.slice[offset])).*,
                        );
                        sum_v_vec += src_row_vec * @as(VecSF, @splat(psf.weights_y[kk]));
                    }
                    storeScratchRowSIMD(dst, xx, yy, spx_stride, ff, sum_v_vec);
                }
            } else {
                while (xx + S <= xx_end + 1) : (xx += S) {
                    var sum_v_vec = @as(VecSF, @splat(0.0));
                    for (0..psf.weights_y.len) |kk| {
                        const y_off = @as(isize, @intCast(kk)) -
                            @as(isize, @intCast(radius_y));
                        const src_row_vec = loadScratchRowSIMD(
                            tmp,
                            @as(isize, @intCast(xx)),
                            @as(isize, @intCast(yy)) + y_off,
                            scratch_geom,
                            spx_stride,
                            ff,
                            background_value,
                        );
                        sum_v_vec += src_row_vec * @as(VecSF, @splat(psf.weights_y[kk]));
                    }
                    storeScratchRowSIMD(dst, xx, yy, spx_stride, ff, sum_v_vec);
                }
            }

            while (xx <= xx_end) : (xx += 1) {
                var sum_v: F = 0.0;

                for (0..psf.weights_y.len) |kk| {
                    const y_off = @as(
                        isize,
                        @intCast(kk),
                    ) - @as(isize, @intCast(radius_y));

                    sum_v += psf.weights_y[kk] * scratchresolve_common.sampleScratchOrBackground(
                        tmp,
                        @as(isize, @intCast(xx)),
                        @as(isize, @intCast(yy)) + y_off,
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );
                }

                scratchresolve_common.setScratchField(
                    dst,
                    yy * spx_stride + xx,
                    ff,
                    sum_v,
                );
            }
        }
    }
}

pub fn filterScratchNonSeparableSIMD(
    fields_num: u8,
    background_value: F,
    psf: luca.PreparedPSF,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    sub_samp: usize,
    spx_stride: usize,
    src: *const lm.MatSlice(F),
    dst: *lm.MatSlice(F),
    touched_min_x: []const usize,
    touched_max_x: []const usize,
) void {
    const radius_x = psf.radius_x_subpx;
    const radius_y = psf.radius_y_subpx;
    const kernel_w = 2 * radius_x + 1;

    const core_start_y = scratch_geom.core_start_y_subpx;
    const core_end_y = scratch_geom.core_start_y_subpx +
        scratch_geom.core_h_px * sub_samp - 1;

    for (core_start_y..core_end_y + 1) |yy| {
        var min_x = scratch_geom.scratch_w_subpx;
        var max_x: usize = 0;
        const start_y = if (yy >= radius_y) yy - radius_y else 0;
        const end_y = @min(scratch_geom.scratch_h_subpx - 1, yy + radius_y);

        for (start_y..end_y + 1) |nn| {
            const r_min = touched_min_x[nn];
            const r_max = touched_max_x[nn];
            if (r_min <= r_max) {
                if (r_min < min_x) min_x = r_min;
                if (r_max > max_x) max_x = r_max;
            }
        }

        if (min_x > max_x) continue;

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;

        const xx_start = @max(scratch_geom.core_start_x_subpx, active_min);
        const xx_end = @min(
            scratch_geom.core_start_x_subpx +
                scratch_geom.core_w_px * sub_samp - 1,
            active_max,
        );

        if (xx_start > xx_end) continue;

        for (0..fields_num) |ff| {
            var xx = xx_start;

            while (xx + S <= xx_end + 1) : (xx += S) {
                var sum_vec = @as(VecSF, @splat(0.0));

                for (0..psf.weights_2d.len) |kk| {
                    const ky = kk / kernel_w;
                    const kx = kk % kernel_w;

                    const x_off = @as(
                        isize,
                        @intCast(kx),
                    ) - @as(isize, @intCast(radius_x));

                    const y_off = @as(
                        isize,
                        @intCast(ky),
                    ) - @as(isize, @intCast(radius_y));

                    const src_row_vec = loadScratchRowSIMD(
                        src,
                        @as(isize, @intCast(xx)) + x_off,
                        @as(isize, @intCast(yy)) + y_off,
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );

                    sum_vec += src_row_vec * @as(
                        VecSF,
                        @splat(psf.weights_2d[kk]),
                    );
                }

                storeScratchRowSIMD(
                    dst,
                    xx,
                    yy,
                    spx_stride,
                    ff,
                    sum_vec,
                );
            }
            while (xx <= xx_end) : (xx += 1) {
                var sum: F = 0.0;
                for (0..psf.weights_2d.len) |kk| {
                    const ky = kk / kernel_w;
                    const kx = kk % kernel_w;

                    const x_off = @as(
                        isize,
                        @intCast(kx),
                    ) - @as(isize, @intCast(radius_x));

                    const y_off = @as(
                        isize,
                        @intCast(ky),
                    ) - @as(isize, @intCast(radius_y));

                    sum += psf.weights_2d[kk] * scratchresolve_common.sampleScratchOrBackground(
                        src,
                        @as(isize, @intCast(xx)) + x_off,
                        @as(isize, @intCast(yy)) + y_off,
                        scratch_geom,
                        spx_stride,
                        ff,
                        background_value,
                    );
                }

                scratchresolve_common.setScratchField(
                    dst,
                    yy * spx_stride + xx,
                    ff,
                    sum,
                );
            }
        }
    }
}

// --------------------------------------------------------------------------------------
// Private Helpers
// --------------------------------------------------------------------------------------

inline fn loadScratchRowSIMD(
    src: *const lm.MatSlice(F),
    x: isize,
    y: isize,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    spx_stride: usize,
    field_idx: usize,
    background_value: F,
) VecSF {
    const cols_num = src.cols_num;
    if (y < 0 or y >= @as(isize, @intCast(scratch_geom.scratch_h_subpx))) {
        return @as(VecSF, @splat(background_value));
    }
    const uy = @as(usize, @intCast(y));

    const chunk_in_bounds = (x >= 0 and
        x + @as(isize, @intCast(S)) <=
            @as(isize, @intCast(scratch_geom.scratch_w_subpx)));

    if (chunk_in_bounds) {
        const ux = @as(usize, @intCast(x));
        const flat_idx = uy * spx_stride + ux;
        const offset = field_idx * cols_num + flat_idx;
        return @as(*const [S]F, @ptrCast(&src.slice[offset])).*;
    }

    var result: [S]F = undefined;
    for (0..S) |ii| {
        result[ii] = scratchresolve_common.sampleScratchOrBackground(
            src,
            x + @as(isize, @intCast(ii)),
            y,
            scratch_geom,
            spx_stride,
            field_idx,
            background_value,
        );
    }
    return result;
}

inline fn storeScratchRowSIMD(
    dst: *lm.MatSlice(F),
    x: usize,
    y: usize,
    spx_stride: usize,
    field_idx: usize,
    val_vec: VecSF,
) void {
    const cols_num = dst.cols_num;
    const flat_idx = y * spx_stride + x;
    const offset = field_idx * cols_num + flat_idx;
    @as(*[S]F, @ptrCast(&dst.slice[offset])).* = val_vec;
}

pub fn resolveSeparableIntegratedSIMD(
    tile: elemtilebinning.ActiveTile,
    sub_samp: usize,
    spx_stride: usize,
    fields_num: u8,
    background_value: F,
    psf: luca.PreparedPSF,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    src: *const lm.MatSlice(F),
    tmp: *lm.MatSlice(F),
    touched_min_x: []const usize,
    touched_max_x: []const usize,
    image_out_arr: *lm.NDArray(F),
) void {
    const core_x_min: usize = @intCast(tile.core_px.x_min);
    const core_y_min: usize = @intCast(tile.core_px.y_min);
    const core_w_px = scratch_geom.core_w_px;
    const radius_x = psf.radius_x_subpx;
    const radius_y = psf.radius_y_subpx;
    const int_wx = psf.int_weights_x;
    const int_wy = psf.int_weights_y;
    const int_len_x = int_wx.len;
    const int_len_y = int_wy.len;

    // Horizontal pass: [scratch_h_subpx x core_w_px] per field in tmp
    for (0..scratch_geom.scratch_h_subpx) |yy| {
        const min_x = touched_min_x[yy];
        const max_x = touched_max_x[yy];
        if (min_x > max_x) {
            for (0..fields_num) |ff| {
                const row_off = ff * tmp.cols_num + yy * core_w_px;
                @memset(tmp.slice[row_off .. row_off + core_w_px], background_value);
            }
            continue;
        }

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;
        var tx_start: usize = 0;
        if (active_min > scratch_geom.core_start_x_subpx) {
            tx_start = (active_min - scratch_geom.core_start_x_subpx) / sub_samp;
        }
        var tx_end: usize = core_w_px - 1;
        if (active_max >= scratch_geom.core_start_x_subpx) {
            const calc_end = (active_max - scratch_geom.core_start_x_subpx) / sub_samp;
            if (calc_end < tx_end) tx_end = calc_end;
        } else {
            for (0..fields_num) |ff| {
                const row_off = ff * tmp.cols_num + yy * core_w_px;
                @memset(tmp.slice[row_off .. row_off + core_w_px], background_value);
            }
            continue;
        }
        if (tx_start > tx_end) {
            for (0..fields_num) |ff| {
                const row_off = ff * tmp.cols_num + yy * core_w_px;
                @memset(tmp.slice[row_off .. row_off + core_w_px], background_value);
            }
            continue;
        }

        for (0..fields_num) |ff| {
            const src_row_base = ff * src.cols_num + yy * spx_stride;
            const tmp_row_off = ff * tmp.cols_num + yy * core_w_px;
            if (tx_start > 0) {
                @memset(tmp.slice[tmp_row_off .. tmp_row_off + tx_start], background_value);
            }
            if (tx_end + 1 < core_w_px) {
                @memset(
                    tmp.slice[tmp_row_off + tx_end + 1 .. tmp_row_off + core_w_px],
                    background_value,
                );
            }

            for (tx_start..tx_end + 1) |px| {
                const base_x = scratch_geom.core_start_x_subpx + px * sub_samp;
                if (base_x >= radius_x and
                    base_x - radius_x + int_len_x <= scratch_geom.scratch_w_subpx)
                {
                    const col_base = src_row_base + (base_x - radius_x);
                    var sum_vec: VecSF = @splat(0.0);
                    var mm: usize = 0;
                    while (mm + S <= int_len_x) : (mm += S) {
                        const s_vec: VecSF = @as(*const [S]F, @ptrCast(&src.slice[col_base + mm])).*;
                        const w_vec: VecSF = @as(*const [S]F, @ptrCast(&int_wx[mm])).*;
                        sum_vec += s_vec * w_vec;
                    }
                    var sum_h = @reduce(.Add, sum_vec);
                    while (mm < int_len_x) : (mm += 1) {
                        sum_h += src.slice[col_base + mm] * int_wx[mm];
                    }
                    tmp.slice[tmp_row_off + px] = sum_h;
                } else {
                    var sum_h: F = 0.0;
                    for (int_wx, 0..) |weight, mm| {
                        const x_src = @as(isize, @intCast(base_x + mm)) -
                            @as(isize, @intCast(radius_x));
                        sum_h += weight * scratchresolve_common.sampleScratchOrBackground(
                            src,
                            x_src,
                            @as(isize, @intCast(yy)),
                            scratch_geom,
                            spx_stride,
                            ff,
                            background_value,
                        );
                    }
                    tmp.slice[tmp_row_off + px] = sum_h;
                }
            }
        }
    }

    // Vertical pass: SIMD across output pixels px, directly into image_out_arr
    for (0..scratch_geom.core_h_px) |py| {
        const image_px_y = core_y_min + py;
        const spx_start_y = scratch_geom.core_start_y_subpx + py * sub_samp;

        var min_x = scratch_geom.scratch_w_subpx;
        var max_x: usize = 0;
        const start_y = if (spx_start_y >= radius_y) spx_start_y - radius_y else 0;
        const end_y = @min(
            scratch_geom.scratch_h_subpx - 1,
            spx_start_y + sub_samp - 1 + radius_y,
        );
        for (start_y..end_y + 1) |nn| {
            const r_min = touched_min_x[nn];
            const r_max = touched_max_x[nn];
            if (r_min <= r_max) {
                if (r_min < min_x) min_x = r_min;
                if (r_max > max_x) max_x = r_max;
            }
        }
        if (min_x > max_x) continue;

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;
        var tx_start: usize = 0;
        if (active_min > scratch_geom.core_start_x_subpx) {
            tx_start = (active_min - scratch_geom.core_start_x_subpx) / sub_samp;
        }
        var tx_end: usize = core_w_px - 1;
        if (active_max >= scratch_geom.core_start_x_subpx) {
            const calc_end = (active_max - scratch_geom.core_start_x_subpx) / sub_samp;
            if (calc_end < tx_end) tx_end = calc_end;
        } else {
            continue;
        }
        if (tx_start > tx_end) continue;

        const vert_interior = (spx_start_y >= radius_y) and
            (spx_start_y - radius_y + int_len_y <= scratch_geom.scratch_h_subpx);
        const bg_vec: VecSF = @splat(background_value);

        for (0..fields_num) |ff| {
            const tmp_field_base = ff * tmp.cols_num;
            const out_row_base = image_out_arr.offset3(ff, image_px_y, core_x_min);
            var px = tx_start;

            if (vert_interior) {
                const base_row = spx_start_y - radius_y;
                while (px + S <= tx_end + 1) : (px += S) {
                    var sum_v_vec: VecSF = @splat(0.0);
                    for (int_wy, 0..) |weight, mm| {
                        const offset = tmp_field_base + (base_row + mm) * core_w_px + px;
                        const row_vec: VecSF = @as(*const [S]F, @ptrCast(&tmp.slice[offset])).*;
                        sum_v_vec += row_vec * @as(VecSF, @splat(weight));
                    }
                    @as(*[S]F, @ptrCast(&image_out_arr.slice[out_row_base + px])).* = sum_v_vec;
                }
            } else {
                while (px + S <= tx_end + 1) : (px += S) {
                    var sum_v_vec: VecSF = @splat(0.0);
                    for (int_wy, 0..) |weight, mm| {
                        const y_src = @as(isize, @intCast(spx_start_y + mm)) -
                            @as(isize, @intCast(radius_y));
                        const row_vec: VecSF = if (y_src < 0 or
                            y_src >= @as(isize, @intCast(scratch_geom.scratch_h_subpx)))
                            bg_vec
                        else blk: {
                            const offset = tmp_field_base +
                                @as(usize, @intCast(y_src)) * core_w_px + px;
                            break :blk @as(*const [S]F, @ptrCast(&tmp.slice[offset])).*;
                        };
                        sum_v_vec += row_vec * @as(VecSF, @splat(weight));
                    }
                    @as(*[S]F, @ptrCast(&image_out_arr.slice[out_row_base + px])).* = sum_v_vec;
                }
            }

            while (px <= tx_end) : (px += 1) {
                var sum_v: F = 0.0;
                for (int_wy, 0..) |weight, mm| {
                    const y_src = @as(isize, @intCast(spx_start_y + mm)) -
                        @as(isize, @intCast(radius_y));
                    const val = if (y_src < 0 or
                        y_src >= @as(isize, @intCast(scratch_geom.scratch_h_subpx)))
                        background_value
                    else
                        tmp.slice[tmp_field_base + @as(usize, @intCast(y_src)) * core_w_px + px];
                    sum_v += weight * val;
                }
                image_out_arr.slice[out_row_base + px] = sum_v;
            }
        }
    }
}

pub fn resolveNonSeparableIntegratedSIMD(
    tile: elemtilebinning.ActiveTile,
    sub_samp: usize,
    spx_stride: usize,
    fields_num: u8,
    background_value: F,
    psf: luca.PreparedPSF,
    scratch_geom: scratchresolve_common.ScratchTileGeometry,
    src: *const lm.MatSlice(F),
    touched_min_x: []const usize,
    touched_max_x: []const usize,
    image_out_arr: *lm.NDArray(F),
) void {
    const core_x_min: usize = @intCast(tile.core_px.x_min);
    const core_y_min: usize = @intCast(tile.core_px.y_min);
    const core_w_px = scratch_geom.core_w_px;
    const radius_x = psf.radius_x_subpx;
    const radius_y = psf.radius_y_subpx;
    const int_len_x = psf.int_len_x;
    const int_len_y = psf.int_len_y;

    for (0..scratch_geom.core_h_px) |py| {
        const image_px_y = core_y_min + py;
        const spx_start_y = scratch_geom.core_start_y_subpx + py * sub_samp;

        var min_x = scratch_geom.scratch_w_subpx;
        var max_x: usize = 0;
        const start_y = if (spx_start_y >= radius_y) spx_start_y - radius_y else 0;
        const end_y = @min(
            scratch_geom.scratch_h_subpx - 1,
            spx_start_y + sub_samp - 1 + radius_y,
        );
        for (start_y..end_y + 1) |nn| {
            const r_min = touched_min_x[nn];
            const r_max = touched_max_x[nn];
            if (r_min <= r_max) {
                if (r_min < min_x) min_x = r_min;
                if (r_max > max_x) max_x = r_max;
            }
        }
        if (min_x > max_x) continue;

        const active_min = if (min_x >= radius_x) min_x - radius_x else 0;
        const active_max = max_x + radius_x;
        var tx_start: usize = 0;
        if (active_min > scratch_geom.core_start_x_subpx) {
            tx_start = (active_min - scratch_geom.core_start_x_subpx) / sub_samp;
        }
        var tx_end: usize = core_w_px - 1;
        if (active_max >= scratch_geom.core_start_x_subpx) {
            const calc_end = (active_max - scratch_geom.core_start_x_subpx) / sub_samp;
            if (calc_end < tx_end) tx_end = calc_end;
        } else {
            continue;
        }
        if (tx_start > tx_end) continue;

        const vert_interior = (spx_start_y >= radius_y) and
            (spx_start_y - radius_y + int_len_y <= scratch_geom.scratch_h_subpx);

        for (0..fields_num) |ff| {
            const src_field_base = ff * src.cols_num;
            const out_row_base = image_out_arr.offset3(ff, image_px_y, core_x_min);
            for (tx_start..tx_end + 1) |px| {
                const spx_start_x = scratch_geom.core_start_x_subpx + px * sub_samp;
                const horiz_interior = (spx_start_x >= radius_x) and
                    (spx_start_x - radius_x + int_len_x <= scratch_geom.scratch_w_subpx);

                if (vert_interior and horiz_interior) {
                    const base_y = spx_start_y - radius_y;
                    const base_x = spx_start_x - radius_x;
                    var sum_vec: VecSF = @splat(0.0);
                    var sum_tail: F = 0.0;
                    for (0..int_len_y) |my| {
                        const row_off = src_field_base + (base_y + my) * spx_stride + base_x;
                        const w_row = my * int_len_x;
                        var mx: usize = 0;
                        while (mx + S <= int_len_x) : (mx += S) {
                            const s_vec: VecSF =
                                @as(*const [S]F, @ptrCast(&src.slice[row_off + mx])).*;
                            const w_vec: VecSF =
                                @as(*const [S]F, @ptrCast(&psf.int_weights_2d[w_row + mx])).*;
                            sum_vec += s_vec * w_vec;
                        }
                        while (mx < int_len_x) : (mx += 1) {
                            sum_tail += src.slice[row_off + mx] *
                                psf.int_weights_2d[w_row + mx];
                        }
                    }
                    image_out_arr.slice[out_row_base + px] = @reduce(.Add, sum_vec) + sum_tail;
                } else {
                    var sum: F = 0.0;
                    for (0..int_len_y) |my| {
                        const y_src = @as(isize, @intCast(spx_start_y + my)) -
                            @as(isize, @intCast(radius_y));
                        const w_row = my * int_len_x;
                        for (0..int_len_x) |mx| {
                            const x_src = @as(isize, @intCast(spx_start_x + mx)) -
                                @as(isize, @intCast(radius_x));
                            sum += psf.int_weights_2d[w_row + mx] *
                                scratchresolve_common.sampleScratchOrBackground(
                                    src,
                                    x_src,
                                    y_src,
                                    scratch_geom,
                                    spx_stride,
                                    ff,
                                    background_value,
                                );
                        }
                    }
                    image_out_arr.slice[out_row_base + px] = sum;
                }
            }
        }
    }
}

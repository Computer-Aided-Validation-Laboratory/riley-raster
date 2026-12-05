// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const cameramodels = @import("cameramodels.zig");
const cameratypes = @import("cameratypes.zig");
const std = @import("std");
const buildconfig = @import("buildconfig.zig");

const cameraframeops = @import("cameraframeops.zig");
const rotation = @import("rotation.zig");
const vecstack = @import("vecstack.zig");
const F = buildconfig.F;

// --------------------------------------------------------------------------------------
// Public Entry-Point Func
// --------------------------------------------------------------------------------------

pub fn saveCamera(
    io: std.Io,
    out_dir: std.Io.Dir,
    file_name: []const u8,
    camera_idx: usize,
    camera_input: cameratypes.CameraInput,
) !void {
    const metrics = cameraframeops.calcPlaneMetrics(camera_input);

    const csv_file = try out_dir.createFile(io, file_name, .{});
    defer csv_file.close(io);
    var write_buf: [4096]u8 = undefined;
    var file_writer = csv_file.writer(io, &write_buf);
    const writer = &file_writer.interface;

    try writer.writeAll("key,value\n");
    try writer.print("{s},{d}\n", .{ "camera_idx", camera_idx });
    const coord_sys_str = if (camera_input.coord_sys == .opencv) "opencv" else "opengl";
    try writer.print("{s},{s}\n", .{ "coord_sys", coord_sys_str });
    try writer.print("{s},{d}\n", .{ "pixels_x", camera_input.pixels_num[0] });
    try writer.print("{s},{d}\n", .{ "pixels_y", camera_input.pixels_num[1] });
    try writer.print("{s},{d:.12}\n", .{
        "pixel_size_x_m",
        camera_input.pixels_size[0],
    });
    try writer.print("{s},{d:.12}\n", .{
        "pixel_size_y_m",
        camera_input.pixels_size[1],
    });
    try writer.print("{s},{d:.12}\n", .{
        "focal_length_m",
        camera_input.focal_length,
    });
    try writer.print("{s},{d}\n", .{ "sub_sample", camera_input.sub_sample });
    try writer.print("{s},{e}\n", .{ "background_value", camera_input.background_value });
    var pos_val = camera_input.pos_world;
    var rot_val = camera_input.rot_world;

    if (camera_input.coord_sys == .opencv) {
        const r_riley = camera_input.rot_world.matrix;
        const r_riley_t = r_riley.transpose();
        var r_opencv = r_riley_t;
        r_opencv.set(1, 0, -r_opencv.get(1, 0));
        r_opencv.set(1, 1, -r_opencv.get(1, 1));
        r_opencv.set(1, 2, -r_opencv.get(1, 2));
        r_opencv.set(2, 0, -r_opencv.get(2, 0));
        r_opencv.set(2, 1, -r_opencv.get(2, 1));
        r_opencv.set(2, 2, -r_opencv.get(2, 2));

        const r_opencv_c = r_opencv.mulVec(camera_input.pos_world);
        pos_val = @import("vecstack.zig").initVec3(
            F,
            -r_opencv_c.get(0),
            -r_opencv_c.get(1),
            -r_opencv_c.get(2),
        );
        rot_val = @import("rotation.zig").Rotation.fromMat33(r_opencv);
    }

    try writer.print("{s},{d:.12}\n", .{ "pos_x_m", pos_val.get(0) });
    try writer.print("{s},{d:.12}\n", .{ "pos_y_m", pos_val.get(1) });
    try writer.print("{s},{d:.12}\n", .{ "pos_z_m", pos_val.get(2) });
    try writer.print("{s},{d:.12}\n", .{
        "rot_alpha_z_deg",
        std.math.radiansToDegrees(rot_val.alpha_z),
    });
    try writer.print("{s},{d:.12}\n", .{
        "rot_beta_y_deg",
        std.math.radiansToDegrees(rot_val.beta_y),
    });
    try writer.print("{s},{d:.12}\n", .{
        "rot_gamma_x_deg",
        std.math.radiansToDegrees(rot_val.gamma_x),
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_x_m",
        camera_input.roi_cent_world.get(0),
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_y_m",
        camera_input.roi_cent_world.get(1),
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_z_m",
        camera_input.roi_cent_world.get(2),
    });
    try writer.print("{s},{d:.12}\n", .{
        "sensor_size_x_m",
        metrics.sensor_size[0],
    });
    try writer.print("{s},{d:.12}\n", .{
        "sensor_size_y_m",
        metrics.sensor_size[1],
    });
    try writer.print("{s},{d:.12}\n", .{ "fx_px", metrics.focal_px[0] });
    try writer.print("{s},{d:.12}\n", .{ "fy_px", metrics.focal_px[1] });
    try writer.print("{s},{e}\n", .{
        "cx_px",
        metrics.principal_point_px[0],
    });
    try writer.print("{s},{e}\n", .{
        "cy_px",
        metrics.principal_point_px[1],
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_plane_dist_m",
        metrics.roi_plane_dist,
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_plane_size_x_m",
        metrics.roi_plane_size[0],
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_plane_size_y_m",
        metrics.roi_plane_size[1],
    });
    try writer.print("{s},{d:.12}\n", .{
        "avg_leng_per_pixel_m",
        metrics.avg_leng_per_pixel,
    });
    try writer.print("{s},{d:.12}\n", .{
        "avg_pixel_per_leng",
        metrics.avg_pixel_per_leng,
    });
    try writeDistort(writer, camera_input.distort);
    try file_writer.flush();
}

/// Camera input loaded from CSV together with its backing coefficient storage.
/// Keep this alive while `camera_input` is in use and call `deinit` when finished.
pub const LoadedCamera = struct {
    /// Camera input for rendering; it may borrow the owned `coeffs` storage.
    camera_input: cameratypes.CameraInput,
    /// Owned coefficients, if present; see `PolyMap.coeffs` for layout.
    coeffs: ?[]const F,

    pub fn init(
        outer_alloc: std.mem.Allocator,
        io: std.Io,
        dir: std.Io.Dir,
        file_name: []const u8,
    ) !LoadedCamera {
        var kv = try parseKeyValueCsv(outer_alloc, io, dir, file_name);
        defer deinitKeyValueCsv(outer_alloc, &kv);

        const poly = try loadPoly(outer_alloc, &kv);
        errdefer if (poly) |map| outer_alloc.free(map.coeffs);
        const coord_sys = blk: {
            if (kv.get("coord_sys")) |sys_str| {
                if (std.mem.eql(u8, sys_str, "opencv")) {
                    break :blk cameratypes.CameraCoordSys.opencv;
                }
            }
            break :blk cameratypes.CameraCoordSys.opengl;
        };

        const principal_point_px: ?[2]F = if (kv.contains("cx_px") or kv.contains("cy_px"))
            .{
                try std.fmt.parseFloat(F, try requireValue(&kv, "cx_px")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "cy_px")),
            }
        else
            null;

        var camera_input = cameratypes.CameraInput{
            .pixels_num = .{
                try std.fmt.parseInt(u32, try requireValue(&kv, "pixels_x"), 10),
                try std.fmt.parseInt(u32, try requireValue(&kv, "pixels_y"), 10),
            },
            .pixels_size = .{
                try std.fmt.parseFloat(F, try requireValue(&kv, "pixel_size_x_m")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "pixel_size_y_m")),
            },
            .pos_world = @import("vecstack.zig").initVec3(
                F,
                try std.fmt.parseFloat(F, try requireValue(&kv, "pos_x_m")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "pos_y_m")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "pos_z_m")),
            ),
            .rot_world = @import("rotation.zig").Rotation.init(
                std.math.degreesToRadians(
                    try std.fmt.parseFloat(F, try requireValue(&kv, "rot_alpha_z_deg")),
                ),
                std.math.degreesToRadians(
                    try std.fmt.parseFloat(F, try requireValue(&kv, "rot_beta_y_deg")),
                ),
                std.math.degreesToRadians(
                    try std.fmt.parseFloat(F, try requireValue(&kv, "rot_gamma_x_deg")),
                ),
            ),
            .roi_cent_world = @import("vecstack.zig").initVec3(
                F,
                try std.fmt.parseFloat(F, try requireValue(&kv, "roi_cent_x_m")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "roi_cent_y_m")),
                try std.fmt.parseFloat(F, try requireValue(&kv, "roi_cent_z_m")),
            ),
            .focal_length = try std.fmt.parseFloat(
                F,
                try requireValue(&kv, "focal_length_m"),
            ),
            .sub_sample = try std.fmt.parseInt(
                u32,
                try requireValue(&kv, "sub_sample"),
                10,
            ),
            .principal_point_px = principal_point_px,
            .background_value = try parseOptionalFloatValue(&kv, "background_value", 0.0),
            .distort = try loadDistort(&kv, poly),
            .coord_sys = coord_sys,
        };

        if (coord_sys == .opencv) {
            camera_input = cameraframeops.toOpenGLInput(camera_input);
            camera_input.coord_sys = .opencv;
        }

        return .{ .camera_input = camera_input, .coeffs = if (poly) |map| map.coeffs else null };
    }
    pub fn deinit(self: *const LoadedCamera, outer_alloc: std.mem.Allocator) void {
        if (self.coeffs) |coeffs| outer_alloc.free(coeffs);
    }
};

pub fn saveStereoPair(
    io: std.Io,
    out_dir: std.Io.Dir,
    stereo_file_name: []const u8,
    stereo_pair: cameratypes.StereoPairInput,
) !void {
    var suffix: []const u8 = "";
    if (stereo_file_name.len > 11 and std.mem.eql(
        u8,
        stereo_file_name[0..11],
        "stereo_data",
    )) {
        suffix = stereo_file_name[11 .. stereo_file_name.len - 4];
    }

    var cam0_name_buf: [64]u8 = undefined;
    const cam0_name = try std.fmt.bufPrint(
        &cam0_name_buf,
        "cam0_data{s}.csv",
        .{suffix},
    );

    var cam1_name_buf: [64]u8 = undefined;
    const cam1_name = try std.fmt.bufPrint(
        &cam1_name_buf,
        "cam1_data{s}.csv",
        .{suffix},
    );

    try saveCamera(io, out_dir, cam0_name, 0, stereo_pair.cameras[0]);
    try saveCamera(io, out_dir, cam1_name, 1, stereo_pair.cameras[1]);

    const cam0 = stereo_pair.cameras[0];
    const cam1 = stereo_pair.cameras[1];
    const cam0_opengl = cameraframeops.toOpenGLInput(cam0);
    const cam1_opengl = cameraframeops.toOpenGLInput(cam1);
    const baseline = calculateStereoBaseline(stereo_pair);
    const baseline_len = baseline.vecLen();
    const cam0_metrics = cameraframeops.calcPlaneMetrics(cam0);
    const cam1_metrics = cameraframeops.calcPlaneMetrics(cam1);

    const csv_file = try out_dir.createFile(io, stereo_file_name, .{});
    defer csv_file.close(io);
    var write_buf: [4096]u8 = undefined;
    var file_writer = csv_file.writer(io, &write_buf);
    const writer = &file_writer.interface;

    try writer.writeAll("key,value\n");
    try writer.print("{s},{s}\n", .{ "cam0_file", cam0_name });
    try writer.print("{s},{s}\n", .{ "cam1_file", cam1_name });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_x_m",
        cam0.roi_cent_world.get(0),
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_y_m",
        cam0.roi_cent_world.get(1),
    });
    try writer.print("{s},{d:.12}\n", .{
        "roi_cent_z_m",
        cam0.roi_cent_world.get(2),
    });
    try writer.print("{s},{d:.12}\n", .{ "baseline_x_m", baseline.get(0) });
    try writer.print("{s},{d:.12}\n", .{ "baseline_y_m", baseline.get(1) });
    try writer.print("{s},{d:.12}\n", .{ "baseline_z_m", baseline.get(2) });
    try writer.print("{s},{d:.12}\n", .{ "baseline_len_m", baseline_len });
    try writer.print("{s},{d:.12}\n", .{
        "rel_rot_alpha_z_deg",
        std.math.radiansToDegrees(
            cam1_opengl.rot_world.alpha_z - cam0_opengl.rot_world.alpha_z,
        ),
    });
    try writer.print("{s},{d:.12}\n", .{
        "rel_rot_beta_y_deg",
        std.math.radiansToDegrees(
            cam1_opengl.rot_world.beta_y - cam0_opengl.rot_world.beta_y,
        ),
    });
    try writer.print("{s},{d:.12}\n", .{
        "rel_rot_gamma_x_deg",
        std.math.radiansToDegrees(
            cam1_opengl.rot_world.gamma_x - cam0_opengl.rot_world.gamma_x,
        ),
    });
    try writer.print("{s},{d:.12}\n", .{ "cam0_fx_px", cam0_metrics.focal_px[0] });
    try writer.print("{s},{d:.12}\n", .{ "cam0_fy_px", cam0_metrics.focal_px[1] });
    try writer.print("{s},{d:.12}\n", .{
        "cam0_cx_px",
        cam0_metrics.principal_point_px[0],
    });
    try writer.print("{s},{d:.12}\n", .{
        "cam0_cy_px",
        cam0_metrics.principal_point_px[1],
    });
    try writer.print("{s},{d:.12}\n", .{
        "cam0_focal_length_m",
        cam0.focal_length,
    });
    try writer.print("{s},{d:.12}\n", .{ "cam1_fx_px", cam1_metrics.focal_px[0] });
    try writer.print("{s},{d:.12}\n", .{ "cam1_fy_px", cam1_metrics.focal_px[1] });
    try writer.print("{s},{d:.12}\n", .{
        "cam1_cx_px",
        cam1_metrics.principal_point_px[0],
    });
    try writer.print("{s},{d:.12}\n", .{
        "cam1_cy_px",
        cam1_metrics.principal_point_px[1],
    });
    try writer.print("{s},{d:.12}\n", .{
        "cam1_focal_length_m",
        cam1.focal_length,
    });
    try file_writer.flush();
}

/// Stereo camera inputs loaded from CSV together with their backing
/// camera storage. Keep this alive while `stereo_pair` is in use and call
/// `deinit` when finished.
pub const LoadedStereoPair = struct {
    /// Loaded cameras in `stereo_pair.cameras` order, with their owned coefficients.
    loaded_cameras: [2]LoadedCamera,
    /// Stereo input that may borrow coefficient storage from `loaded_cameras`.
    stereo_pair: cameratypes.StereoPairInput,

    pub fn init(
        outer_alloc: std.mem.Allocator,
        io: std.Io,
        dir: std.Io.Dir,
        stereo_file_name: []const u8,
    ) !LoadedStereoPair {
        var kv = try parseKeyValueCsv(outer_alloc, io, dir, stereo_file_name);
        defer deinitKeyValueCsv(outer_alloc, &kv);
        const cam0_file = try requireValue(&kv, "cam0_file");
        const cam1_file = try requireValue(&kv, "cam1_file");
        const cam0 = try LoadedCamera.init(outer_alloc, io, dir, cam0_file);
        errdefer cam0.deinit(outer_alloc);
        const cam1 = try LoadedCamera.init(outer_alloc, io, dir, cam1_file);
        return .{
            .loaded_cameras = .{ cam0, cam1 },
            .stereo_pair = .{ .cameras = .{ cam0.camera_input, cam1.camera_input } },
        };
    }

    pub fn deinit(self: *const LoadedStereoPair, outer_alloc: std.mem.Allocator) void {
        for (&self.loaded_cameras) |*camera| camera.deinit(outer_alloc);
    }
};

fn calculateStereoBaseline(stereo_pair: cameratypes.StereoPairInput) vecstack.Vec3F {
    const cam0 = stereo_pair.cameras[0];
    const cam1 = stereo_pair.cameras[1];
    return cam1.pos_world.sub(cam0.pos_world);
}

fn parseKeyValueCsv(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    file_name: []const u8,
) !std.StringHashMap([]const u8) {
    var file = try dir.openFile(io, file_name, .{ .mode = .read_only });
    defer file.close(io);

    var read_buf: [128 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &read_buf);
    const reader = &file_reader.interface;

    var kv = std.StringHashMap([]const u8).init(allocator);
    errdefer {
        var iter = kv.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        kv.deinit();
    }

    var is_first = true;
    while (try reader.takeDelimiter('\n')) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0) continue;
        if (is_first) {
            is_first = false;
            if (std.mem.eql(u8, trimmed, "key,value")) continue;
        }

        var iter = std.mem.splitScalar(u8, trimmed, ',');
        const key = iter.next() orelse return error.InvalidCameraCsv;
        const value = iter.next() orelse return error.InvalidCameraCsv;
        if (iter.next() != null) return error.InvalidCameraCsv;

        try kv.put(
            try allocator.dupe(u8, std.mem.trim(u8, key, " \r\t")),
            try allocator.dupe(u8, std.mem.trim(u8, value, " \r\t")),
        );
    }

    return kv;
}

fn deinitKeyValueCsv(
    allocator: std.mem.Allocator,
    kv: *std.StringHashMap([]const u8),
) void {
    var iter = kv.iterator();
    while (iter.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        allocator.free(entry.value_ptr.*);
    }
    kv.deinit();
}

fn requireValue(
    kv: *const std.StringHashMap([]const u8),
    key: []const u8,
) ![]const u8 {
    return kv.get(key) orelse error.MissingCameraField;
}

fn writePolyMetadata(writer: *std.Io.Writer, poly_params: ?cameramodels.PolyMap) !void {
    if (poly_params) |poly| {
        try poly.validate();
        try writer.print("poly_degree,{d}\npoly_mode,{s}\n", .{ poly.degree, @tagName(poly.mode) });
        var key_buf: [64]u8 = undefined;
        for (0..cameramodels.polyTermCount(poly.degree)) |ii| {
            for (0..2) |axis| {
                const key = try std.fmt.bufPrint(
                    &key_buf,
                    "poly_coeff_{d}_{s}",
                    .{ ii, if (axis == 0) "x" else "y" },
                );
                try writer.print("{s},{e}\n", .{ key, poly.coeffs[2 * ii + axis] });
            }
        }
    }
}

fn parseOptionalU8Value(
    kv: *const std.StringHashMap([]const u8),
    key: []const u8,
    def: u8,
) !u8 {
    if (kv.get(key)) |value| {
        return std.fmt.parseInt(u8, value, 10);
    }
    return def;
}

fn parseOptionalFloatValue(
    kv: *const std.StringHashMap([]const u8),
    key: []const u8,
    def: F,
) !F {
    if (kv.get(key)) |value| return std.fmt.parseFloat(F, value);
    return def;
}

fn writeExtendedDistort(
    writer: *std.Io.Writer,
    model: ?cameramodels.BrownConExt.Params,
) !void {
    const ext = model orelse cameramodels.BrownConExt.Params{};
    try writer.print("{s},{d:.12}\n", .{ "s1", ext.s1 });
    try writer.print("{s},{d:.12}\n", .{ "s2", ext.s2 });
    try writer.print("{s},{d:.12}\n", .{ "s3", ext.s3 });
    try writer.print("{s},{d:.12}\n", .{ "s4", ext.s4 });
    try writer.print("{s},{d:.12}\n", .{ "tau_x", ext.tau_x });
    try writer.print("{s},{d:.12}\n", .{ "tau_y", ext.tau_y });
}

fn loadPoly(
    outer_alloc: std.mem.Allocator,
    kv: *const std.StringHashMap([]const u8),
) !?cameramodels.PolyMap {
    if ((try parseOptionalU8Value(kv, "poly_has_inv", 0)) != 0 or
        kv.contains("poly_inv_u_0") or kv.contains("poly_inv_v_0"))
        return error.UnsupportedInvPoly;
    const model = kv.get("distortion_model") orelse return null;
    if (!std.mem.eql(u8, model, "polynomial") and
        !std.mem.eql(u8, model, "brown_conrady_polynomial") and
        !std.mem.eql(u8, model, "brown_conrady_ext_polynomial")) return null;
    const degree = try std.fmt.parseInt(u8, try requireValue(kv, "poly_degree"), 10);
    if (degree < 1 or degree > cameramodels.POLY_MAX_DEGREE) return error.InvalidPolyDegree;
    const mode_str = try requireValue(kv, "poly_mode");
    const mode = std.meta.stringToEnum(cameramodels.PolyMode, mode_str) orelse return error.InvalidPolyMode;
    const coeffs = try outer_alloc.alloc(F, 2 * cameramodels.polyTermCount(degree));
    errdefer outer_alloc.free(coeffs);
    var key_buf: [64]u8 = undefined;
    for (0..cameramodels.polyTermCount(degree)) |ii| {
        for (0..2) |axis| {
            const key = try std.fmt.bufPrint(
                &key_buf,
                "poly_coeff_{d}_{s}",
                .{ ii, if (axis == 0) "x" else "y" },
            );
            coeffs[2 * ii + axis] = try std.fmt.parseFloat(F, try requireValue(kv, key));
        }
    }
    var keys = kv.keyIterator();
    while (keys.next()) |key| {
        if (!std.mem.startsWith(u8, key.*, "poly_coeff_")) continue;
        const suffix = key.*["poly_coeff_".len..];
        const sep = std.mem.indexOfScalar(u8, suffix, '_') orelse
            return error.InvalidPolyCoeffCount;
        const index = std.fmt.parseInt(usize, suffix[0..sep], 10) catch
            return error.InvalidPolyCoeffCount;
        if (index >= cameramodels.polyTermCount(degree) or
            (!std.mem.eql(u8, suffix[sep + 1 ..], "x") and
                !std.mem.eql(u8, suffix[sep + 1 ..], "y"))) return error.InvalidPolyCoeffCount;
    }
    return try cameramodels.PolyMap.init(degree, mode, coeffs);
}

fn writeDistort(
    writer: *std.Io.Writer,
    distort: cameramodels.DistortParams,
) !void {
    switch (distort) {
        .none => {
            try writer.print("{s},{s}\n", .{ "distortion_model", "none" });
            try writer.print("{s},{d:.12}\n", .{ "k1", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k2", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k3", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k4", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k5", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k6", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p1", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p2", 0.0 });
            try writeExtendedDistort(writer, null);
            try writePolyMetadata(writer, null);
        },
        .brown_con => |model| {
            try writer.print("{s},{s}\n", .{
                "distortion_model",
                "brown_conrady",
            });
            try writer.print("{s},{d:.12}\n", .{ "k1", model.k1 });
            try writer.print("{s},{d:.12}\n", .{ "k2", model.k2 });
            try writer.print("{s},{d:.12}\n", .{ "k3", model.k3 });
            try writer.print("{s},{d:.12}\n", .{ "k4", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k5", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k6", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p1", model.p1 });
            try writer.print("{s},{d:.12}\n", .{ "p2", model.p2 });
            try writeExtendedDistort(writer, null);
            try writePolyMetadata(writer, null);
        },
        .brown_con_ext => |model| {
            try writer.print("{s},{s}\n", .{
                "distortion_model",
                "brown_conrady_ext",
            });
            try writer.print("{s},{d:.12}\n", .{ "k1", model.k1 });
            try writer.print("{s},{d:.12}\n", .{ "k2", model.k2 });
            try writer.print("{s},{d:.12}\n", .{ "k3", model.k3 });
            try writer.print("{s},{d:.12}\n", .{ "k4", model.k4 });
            try writer.print("{s},{d:.12}\n", .{ "k5", model.k5 });
            try writer.print("{s},{d:.12}\n", .{ "k6", model.k6 });
            try writer.print("{s},{d:.12}\n", .{ "p1", model.p1 });
            try writer.print("{s},{d:.12}\n", .{ "p2", model.p2 });
            try writeExtendedDistort(writer, model);
            try writePolyMetadata(writer, null);
        },
        .poly => |poly| {
            try writer.print("{s},{s}\n", .{ "distortion_model", "polynomial" });
            try writer.print("{s},{d:.12}\n", .{ "k1", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k2", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k3", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k4", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k5", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k6", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p1", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p2", 0.0 });
            try writeExtendedDistort(writer, null);
            try writePolyMetadata(writer, poly);
        },
        .brown_con_poly => |chain| {
            try writer.print("{s},{s}\n", .{
                "distortion_model",
                "brown_conrady_polynomial",
            });
            try writer.print("{s},{d:.12}\n", .{ "k1", chain.brown_con.k1 });
            try writer.print("{s},{d:.12}\n", .{ "k2", chain.brown_con.k2 });
            try writer.print("{s},{d:.12}\n", .{ "k3", chain.brown_con.k3 });
            try writer.print("{s},{d:.12}\n", .{ "k4", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k5", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "k6", 0.0 });
            try writer.print("{s},{d:.12}\n", .{ "p1", chain.brown_con.p1 });
            try writer.print("{s},{d:.12}\n", .{ "p2", chain.brown_con.p2 });
            try writeExtendedDistort(writer, null);
            try writePolyMetadata(writer, chain.poly);
        },
        .brown_con_ext_poly => |chain| {
            try writer.print("{s},{s}\n", .{
                "distortion_model",
                "brown_conrady_ext_polynomial",
            });
            try writer.print("{s},{d:.12}\n", .{
                "k1",
                chain.brown_con_ext.k1,
            });
            try writer.print("{s},{d:.12}\n", .{
                "k2",
                chain.brown_con_ext.k2,
            });
            try writer.print("{s},{d:.12}\n", .{
                "k3",
                chain.brown_con_ext.k3,
            });
            try writer.print("{s},{d:.12}\n", .{
                "k4",
                chain.brown_con_ext.k4,
            });
            try writer.print("{s},{d:.12}\n", .{
                "k5",
                chain.brown_con_ext.k5,
            });
            try writer.print("{s},{d:.12}\n", .{
                "k6",
                chain.brown_con_ext.k6,
            });
            try writer.print("{s},{d:.12}\n", .{
                "p1",
                chain.brown_con_ext.p1,
            });
            try writer.print("{s},{d:.12}\n", .{
                "p2",
                chain.brown_con_ext.p2,
            });
            try writeExtendedDistort(writer, chain.brown_con_ext);
            try writePolyMetadata(writer, chain.poly);
        },
    }
}

fn loadDistort(
    kv: *const std.StringHashMap([]const u8),
    poly: ?cameramodels.PolyMap,
) !cameramodels.DistortParams {
    const model_name = try requireValue(kv, "distortion_model");
    if (std.mem.eql(u8, model_name, "none")) {
        return .none;
    }
    if (std.mem.eql(u8, model_name, "brown_conrady")) {
        return .{ .brown_con = .{
            .k1 = try std.fmt.parseFloat(F, try requireValue(kv, "k1")),
            .k2 = try std.fmt.parseFloat(F, try requireValue(kv, "k2")),
            .k3 = try std.fmt.parseFloat(F, try requireValue(kv, "k3")),
            .p1 = try std.fmt.parseFloat(F, try requireValue(kv, "p1")),
            .p2 = try std.fmt.parseFloat(F, try requireValue(kv, "p2")),
        } };
    }
    if (std.mem.eql(u8, model_name, "brown_conrady_ext")) {
        return .{ .brown_con_ext = .{
            .k1 = try std.fmt.parseFloat(F, try requireValue(kv, "k1")),
            .k2 = try std.fmt.parseFloat(F, try requireValue(kv, "k2")),
            .k3 = try std.fmt.parseFloat(F, try requireValue(kv, "k3")),
            .k4 = try std.fmt.parseFloat(F, try requireValue(kv, "k4")),
            .k5 = try std.fmt.parseFloat(F, try requireValue(kv, "k5")),
            .k6 = try std.fmt.parseFloat(F, try requireValue(kv, "k6")),
            .p1 = try std.fmt.parseFloat(F, try requireValue(kv, "p1")),
            .p2 = try std.fmt.parseFloat(F, try requireValue(kv, "p2")),
            .s1 = try parseOptionalFloatValue(kv, "s1", 0.0),
            .s2 = try parseOptionalFloatValue(kv, "s2", 0.0),
            .s3 = try parseOptionalFloatValue(kv, "s3", 0.0),
            .s4 = try parseOptionalFloatValue(kv, "s4", 0.0),
            .tau_x = try parseOptionalFloatValue(kv, "tau_x", 0.0),
            .tau_y = try parseOptionalFloatValue(kv, "tau_y", 0.0),
        } };
    }
    if (std.mem.eql(u8, model_name, "polynomial")) {
        return .{ .poly = poly orelse return error.MissingPolyMap };
    }
    if (std.mem.eql(u8, model_name, "brown_conrady_polynomial")) {
        return .{ .brown_con_poly = .{
            .brown_con = .{
                .k1 = try std.fmt.parseFloat(F, try requireValue(kv, "k1")),
                .k2 = try std.fmt.parseFloat(F, try requireValue(kv, "k2")),
                .k3 = try std.fmt.parseFloat(F, try requireValue(kv, "k3")),
                .p1 = try std.fmt.parseFloat(F, try requireValue(kv, "p1")),
                .p2 = try std.fmt.parseFloat(F, try requireValue(kv, "p2")),
            },
            .poly = poly orelse return error.MissingPolyMap,
        } };
    }
    if (std.mem.eql(u8, model_name, "brown_conrady_ext_polynomial")) {
        return .{ .brown_con_ext_poly = .{
            .brown_con_ext = .{
                .k1 = try std.fmt.parseFloat(F, try requireValue(kv, "k1")),
                .k2 = try std.fmt.parseFloat(F, try requireValue(kv, "k2")),
                .k3 = try std.fmt.parseFloat(F, try requireValue(kv, "k3")),
                .k4 = try std.fmt.parseFloat(F, try requireValue(kv, "k4")),
                .k5 = try std.fmt.parseFloat(F, try requireValue(kv, "k5")),
                .k6 = try std.fmt.parseFloat(F, try requireValue(kv, "k6")),
                .p1 = try std.fmt.parseFloat(F, try requireValue(kv, "p1")),
                .p2 = try std.fmt.parseFloat(F, try requireValue(kv, "p2")),
                .s1 = try parseOptionalFloatValue(kv, "s1", 0.0),
                .s2 = try parseOptionalFloatValue(kv, "s2", 0.0),
                .s3 = try parseOptionalFloatValue(kv, "s3", 0.0),
                .s4 = try parseOptionalFloatValue(kv, "s4", 0.0),
                .tau_x = try parseOptionalFloatValue(kv, "tau_x", 0.0),
                .tau_y = try parseOptionalFloatValue(kv, "tau_y", 0.0),
            },
            .poly = poly orelse return error.MissingPolyMap,
        } };
    }
    return error.InvalidDistortModel;
}

// --------------------------------------------------------------------------------------
// Tests
// --------------------------------------------------------------------------------------

fn initTestCamera(
    pos_world: [3]F,
    alpha_z: F,
    beta_y: F,
    gamma_x: F,
    coord_sys: cameratypes.CameraCoordSys,
) cameratypes.CameraInput {
    return .{
        .pixels_num = .{ 640, 480 },
        .pixels_size = .{ 3.45e-6, 3.45e-6 },
        .pos_world = vecstack.initVec3(F, pos_world[0], pos_world[1], pos_world[2]),
        .rot_world = rotation.Rotation.init(alpha_z, beta_y, gamma_x),
        .roi_cent_world = vecstack.initVec3(F, 0.01, 0.02, 0.0),
        .focal_length = 50.0e-3,
        .sub_sample = 2,
        .coord_sys = coord_sys,
    };
}

fn expectVecApproxEqual(expected: vecstack.Vec3F, actual: vecstack.Vec3F) !void {
    const tol: F = if (F == f32) 1.0e-5 else 1.0e-11;
    try std.testing.expectApproxEqAbs(expected.get(0), actual.get(0), tol);
    try std.testing.expectApproxEqAbs(expected.get(1), actual.get(1), tol);
    try std.testing.expectApproxEqAbs(expected.get(2), actual.get(2), tol);
}

const StereoBaselineSummary = struct {
    baseline: vecstack.Vec3F,
    length: F,
};

fn readSummaryBaseline(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    file_name: []const u8,
) !StereoBaselineSummary {
    var kv = try parseKeyValueCsv(allocator, io, dir, file_name);
    defer deinitKeyValueCsv(allocator, &kv);
    return .{
        .baseline = vecstack.initVec3(
            F,
            try std.fmt.parseFloat(F, try requireValue(&kv, "baseline_x_m")),
            try std.fmt.parseFloat(F, try requireValue(&kv, "baseline_y_m")),
            try std.fmt.parseFloat(F, try requireValue(&kv, "baseline_z_m")),
        ),
        .length = try std.fmt.parseFloat(
            F,
            try requireValue(&kv, "baseline_len_m"),
        ),
    };
}

test "camera I/O preserves physical stereo baseline across OpenGL and OpenCV exports" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out_dir = tmp.dir;

    const cam0 = initTestCamera(.{ 0.0125, 0.0175, 0.1600 }, 0.0, 0.0, 0.0, .opengl);
    const cam1 = initTestCamera(.{ 0.0675, 0.0175, 0.1500 }, 0.0, 0.35, 0.0, .opengl);
    const expected_baseline = cam1.pos_world.sub(cam0.pos_world);

    try saveCamera(io, out_dir, "camera_opengl.csv", 0, cam0);
    const loaded_opengl = try LoadedCamera.init(allocator, io, out_dir, "camera_opengl.csv");
    defer loaded_opengl.deinit(allocator);
    try expectVecApproxEqual(cam0.pos_world, loaded_opengl.camera_input.pos_world);

    var cam0_opencv = cam0;
    var cam1_opencv = cam1;
    cam0_opencv.coord_sys = .opencv;
    cam1_opencv.coord_sys = .opencv;
    try saveCamera(io, out_dir, "camera_opencv.csv", 0, cam0_opencv);
    const loaded_opencv = try LoadedCamera.init(allocator, io, out_dir, "camera_opencv.csv");
    defer loaded_opencv.deinit(allocator);
    try expectVecApproxEqual(cam0.pos_world, loaded_opencv.camera_input.pos_world);

    try saveStereoPair(
        io,
        out_dir,
        "stereo_data_opengl.csv",
        .{ .cameras = .{ cam0, cam1 } },
    );
    try saveStereoPair(
        io,
        out_dir,
        "stereo_data_opencv.csv",
        .{ .cameras = .{ cam0_opencv, cam1_opencv } },
    );

    const loaded_stereo = try LoadedStereoPair.init(
        allocator,
        io,
        out_dir,
        "stereo_data_opencv.csv",
    );
    defer loaded_stereo.deinit(allocator);
    try expectVecApproxEqual(cam0.pos_world, loaded_stereo.stereo_pair.cameras[0].pos_world);
    try expectVecApproxEqual(cam1.pos_world, loaded_stereo.stereo_pair.cameras[1].pos_world);

    const opengl_summary = try readSummaryBaseline(
        allocator,
        io,
        out_dir,
        "stereo_data_opengl.csv",
    );
    const opencv_summary = try readSummaryBaseline(
        allocator,
        io,
        out_dir,
        "stereo_data_opencv.csv",
    );
    try expectVecApproxEqual(expected_baseline, opengl_summary.baseline);
    try expectVecApproxEqual(expected_baseline, opencv_summary.baseline);
    const expected_baseline_len = expected_baseline.vecLen();
    const tol: F = if (F == f32) 1.0e-5 else 1.0e-11;
    try std.testing.expectApproxEqAbs(expected_baseline_len, opengl_summary.length, tol);
    try std.testing.expectApproxEqAbs(expected_baseline_len, opencv_summary.length, tol);
}

test "polynomial CSV rejects inverse metadata and invalid forward metadata" {
    const allocator = std.testing.allocator;
    var kv = std.StringHashMap([]const u8).init(allocator);
    defer kv.deinit();
    try kv.put("poly_has_inv", "1");
    try std.testing.expectError(error.UnsupportedInvPoly, loadPoly(allocator, &kv));
    try kv.put("poly_has_inv", "0");
    try kv.put("poly_inv_u_0", "0");
    try std.testing.expectError(error.UnsupportedInvPoly, loadPoly(allocator, &kv));
    _ = kv.remove("poly_inv_u_0");
    try kv.put("distortion_model", "polynomial");
    try kv.put("poly_degree", "8");
    try std.testing.expectError(error.InvalidPolyDegree, loadPoly(allocator, &kv));
    try kv.put("poly_degree", "1");
    try std.testing.expectError(error.MissingCameraField, loadPoly(allocator, &kv));
}

test "polynomial camera CSV round trips each order and chained model" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]u8{ 1, 2, 3, 4, 5, 6, 7 }) |degree| {
        for ([_]cameramodels.PolyMode{ .coordinate, .displacement }) |mode| {
            var coeffs: [72]F = @splat(0);
            for (coeffs[0 .. 2 * cameramodels.polyTermCount(degree)], 0..) |*value, ii|
                value.* = @as(F, @floatFromInt(ii + 1)) * 1e-15;
            const poly = try cameramodels.PolyMap.init(
                degree,
                mode,
                coeffs[0 .. 2 * cameramodels.polyTermCount(degree)],
            );
            const variants = [_]cameramodels.DistortParams{
                .{ .poly = poly },
                .{ .brown_con_poly = .{ .poly = poly } },
                .{ .brown_con_ext_poly = .{ .poly = poly } },
            };
            for (variants) |distort| {
                var camera_input = initTestCamera(.{ 0.0, 0.0, 0.2 }, 0.0, 0.0, 0.0, .opengl);
                camera_input.distort = distort;
                try saveCamera(io, tmp.dir, "camera.csv", 0, camera_input);
                const loaded = try LoadedCamera.init(allocator, io, tmp.dir, "camera.csv");
                defer loaded.deinit(allocator);
                const loaded_model = try cameramodels.DistortModel.init(loaded.camera_input.distort);
                const actual = switch (loaded_model) {
                    .poly => |map| map,
                    .brown_con_poly => |chain| chain.poly,
                    .brown_con_ext_poly => |chain| chain.poly,
                    else => return error.TestUnexpectedResult,
                };
                try std.testing.expectEqual(degree, actual.degree);
                try std.testing.expectEqual(mode, actual.mode);
                try std.testing.expectEqualSlices(F, poly.coeffs, actual.coeffs);
            }
        }
    }
}

test "camera CSV preserves an explicit principal point" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var camera = initTestCamera(.{ 0.0, 0.0, 1.0 }, 0, 0, 0, .opengl);
    try std.testing.expectEqual([2]F{ 320, 240 }, camera.calcPrincipalPoint());
    camera.principal_point_px = .{ 319.125, 240.0000001234567 };
    try saveCamera(io, tmp.dir, "camera.csv", 0, camera);
    const loaded = try LoadedCamera.init(allocator, io, tmp.dir, "camera.csv");
    defer loaded.deinit(allocator);
    try std.testing.expectEqual(camera.principal_point_px, loaded.camera_input.principal_point_px);
}

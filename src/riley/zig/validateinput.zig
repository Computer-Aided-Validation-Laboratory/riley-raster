// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const meshtypes = @import("meshtypes.zig");
const std = @import("std");
const luca = @import("luca");
const lm = @import("luca").lagomath;
const buildconfig = @import("buildconfig.zig");
const meshpipeline = @import("meshpipeline.zig");
const rasterconfig = @import("rasterconfig.zig");
const report = @import("report.zig");

const F = buildconfig.F;
const pipe_cfg = buildconfig.config.shaderpipe;
const max_channels = buildconfig.config.max_image_channels;

// --------------------------------------------------------------------------------------
// File Constants & Tolerances
// --------------------------------------------------------------------------------------

const ROTATION_UNIT_TOLERANCE: F = 1.0e-2;
const ROTATION_ORTHO_TOLERANCE: F = 1.0e-2;
const ROTATION_DET_TOLERANCE: F = 1.0e-2;
const MIN_CAMERA_ROI_DIST: F = 1.0e-6;

// --------------------------------------------------------------------------------------
// Public Error Set & Summary Types
// --------------------------------------------------------------------------------------

pub const InputValidationError = luca.speckleparams.ValidationError || luca.uvtypes.UVError || error{
    NoRenderGroups,
    InvalidRenderGroupWorkers,
    NoCameras,
    InvalidCameraPixels,
    InvalidCameraPixelSize,
    InvalidCameraFocalLength,
    InvalidCameraSubSample,
    InvalidCameraRoi,
    InvalidCameraRotation,
    InvalidCameraDistort,
    InvalidCameraPsf,
    InvalidRenderFormatChannels,
    DistortNotSuppedWithTri3Opt,
    NoMeshes,
    ZeroCoordinateCount,
    ZeroElementCount,
    InvalidCoordinateDimensions,
    InvalidConnectivityDimensions,
    InvalidDisplacementDimensions,
    InvalidNodalFieldDimensions,
    InvalidElemFieldDimensions,
    InvalidTextureDimensions,
    InvalidTexSampleConfig,
    InvalidShaderOutputMap,
    InvalidSpeckleOutputTransform,
    InvalidShaderBitDepth,
    InvalidScalingBounds,
    InvalidFuncShaderParams,
    MissingNodalField,
    MissingUvs,
    InvalidMeshType,
    InvalidSubtessDivs,
    UnsupportedSubtessMeshType,
    InvalidTotalThreads,
    InvalidRenderGroupCount,
    InvalidFrameBatchSize,
    InvalidGeomJobsInFlight,
    InvalidGeomWorkersPerJob,
    InvalidRasterWorkersPerJob,
    InvalidTileSizeMin,
    InvalidTileSizeMax,
    InvalidTileSizeRange,
    InvalidTileSizeOverride,
    InvalidDistortEdgeSpacing,
    InvalidNodalBBoxPadding,
    InvalidGlobalSubpxTileSizeMin,
    InvalidGlobalSubpxTileSizeMax,
    InvalidGlobalSubpxTileSizeRange,
    InvalidGlobalSubpxTileSizeOverride,
    GlobalSubpxTileSizeNotAligned,
    InvalidGlobalSubpxStripeSizeMin,
    InvalidGlobalSubpxStripeSizeMax,
    InvalidGlobalSubpxStripeSizeRange,
    InvalidGlobalSubpxStripeSizeOverride,
    GlobalSubpxStripeSizeNotAligned,
    InvalidBackgroundValue,
    InvalidSaveFrameBuffCount,
    InvalidImageSaveOpts,
    InvalidOutputNameFormat,
    InvalidBenchCaptureBuff,
    InvalidRasterHaloPxOverride,
    UnsuppedImageModeFieldCount,
    InvalidOutputBuff,
    InvalidValidateInputMode,
    NoMeshFrames,
    NoOutputFields,
    InvalidShaderPipe,
    DuplicateShaderFormat,
    NoCompatibleShader,
};

pub const ValidSummary = struct {
    num_time: usize,
    raw_num_fields: u8,
    out_num_fields: u8,
    img_dims: [5]usize,
};

pub const RenderSummary = ValidSummary;

// --------------------------------------------------------------------------------------
// Public Entry-Point Functions
// --------------------------------------------------------------------------------------

/// Performs fast validation (metadata, shapes, dimensions, cross-object compatibility)
/// without scanning large array payloads. Returns a summary of scene dimensions.
pub fn checkRenderInps(
    render_groups: anytype,
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
    imgs_arr: ?*lm.NDArray(F),
    require_out_buff: bool,
    bench_capt: ?[]report.FrameBenchCapture,
) InputValidationError!ValidSummary {
    try checkTopLevelAndRenderGroups(render_groups, config);
    try checkRasterConfig(config);
    try luca.imageio.validateOutputNameFormat(config.output_name_format);
    try checkMeshesMetadata(meshes, cam_inps);
    try checkCameras(cam_inps, config);
    try checkPipeCompatibility(cam_inps, meshes);

    const num_time = meshpipeline.countFrames(meshes, cam_inps);
    if (num_time == 0) {
        return error.NoMeshFrames;
    }
    if (config.save_strategy == .disk or config.save_strategy == .both) {
        if (cam_inps.len > 1 and
            std.mem.indexOf(u8, config.output_name_format, "{camera") == null)
            return error.InvalidOutputNameFormat;
        if (num_time > 1 and
            std.mem.indexOf(u8, config.output_name_format, "{frame") == null)
            return error.InvalidOutputNameFormat;
        for (cam_inps) |camera_input| {
            if (camera_input.render_format == .multifield and
                camera_input.render_format.multifield > 1 and
                std.mem.indexOf(u8, config.output_name_format, "{field") == null)
                return error.InvalidOutputNameFormat;
        }
    }

    const raw_num_fields = meshpipeline.countOutputFields(meshes, cam_inps);
    if (raw_num_fields == 0) {
        return error.NoOutputFields;
    }

    if (bench_capt) |capt| {
        if (config.report_perf != .bench or capt.len != cam_inps.len * num_time) {
            return error.InvalidBenchCaptureBuff;
        }
    }

    const out_num_fields = raw_num_fields;
    const img_dims = calcAllFramesImgDims(
        cam_inps,
        num_time,
        out_num_fields,
    );
    try validOutBuffErr(
        config,
        imgs_arr,
        require_out_buff,
        img_dims,
    );

    return .{
        .num_time = num_time,
        .raw_num_fields = raw_num_fields,
        .out_num_fields = out_num_fields,
        .img_dims = img_dims,
    };
}

fn checkPipeCompatibility(
    cameras: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
) InputValidationError!void {
    for (cameras) |camera| {
        var compatible = false;
        for (meshes) |mesh| {
            const selected = luca.shaderops.selectShader(
                luca.ShaderMonoInput,
                luca.ShaderPipeInput,
                &mesh.shaders,
                std.meta.activeTag(camera.render_format),
            ) orelse continue;
            compatible = true;
            const expected = camera.render_format.channels();
            switch (selected) {
                .direct => if (expected != 1) return error.UnsuppedImageModeFieldCount,
                .pipe => {},
            }
        }
        if (!compatible) {
            return error.NoCompatibleShader;
        }
    }
}

/// Computes metadata needed for allocations in `.off` mode without executing validation.
pub fn summariseRenderInpsAssumeValid(
    cam_inps: []const luca.CameraInput,
    meshes: []const luca.MeshInput,
    config: rasterconfig.RasterConfig,
) ValidSummary {
    const num_time = if (meshes.len > 0) meshpipeline.countFrames(meshes, cam_inps) else 1;
    const raw_num_fields = if (meshes.len > 0)
        meshpipeline.countOutputFields(meshes, cam_inps)
    else
        1;
    const out_num_fields = raw_num_fields;
    _ = config;
    const img_dims = if (cam_inps.len > 0)
        calcAllFramesImgDims(cam_inps, num_time, out_num_fields)
    else
        [5]usize{ 1, num_time, out_num_fields, 1, 1 };

    return .{
        .num_time = num_time,
        .raw_num_fields = raw_num_fields,
        .out_num_fields = out_num_fields,
        .img_dims = img_dims,
    };
}

// --------------------------------------------------------------------------------------
// Top-Level & Render Group Checks
// --------------------------------------------------------------------------------------

fn checkTopLevelAndRenderGroups(
    render_groups: anytype,
    config: rasterconfig.RasterConfig,
) InputValidationError!void {
    _ = config;
    if (render_groups.len == 0) {
        return error.NoRenderGroups;
    }
    for (render_groups) |render_group| {
        if (render_group.workers == 0) {
            return error.InvalidRenderGroupWorkers;
        }
    }
}

fn checkRasterConfig(config: rasterconfig.RasterConfig) InputValidationError!void {
    const padding = config.advanced.solver.oneroot.hull.nodal_bbox_padding_fraction;
    if (!std.math.isFinite(padding) or padding < 0) return error.InvalidNodalBBoxPadding;
    if (!std.math.isFinite(config.advanced.distortion.edge_spacing_px) or
        config.advanced.distortion.edge_spacing_px <= 0.0)
    {
        return error.InvalidDistortEdgeSpacing;
    }
    switch (config.parallel) {
        .threads => |t| if (t == 0) return error.InvalidTotalThreads,
        else => {},
    }
    if (config.advanced.threading) |threading| {
        if (threading.render_group_count) |group_count| {
            if (group_count == 0) return error.InvalidRenderGroupCount;
        }
        if (threading.frame_batch_size_per_group == 0) {
            return error.InvalidFrameBatchSize;
        }
        if (threading.max_geom_jobs_in_flight_per_group == 0) {
            return error.InvalidGeomJobsInFlight;
        }
        if (threading.max_geom_workers_per_job == 0) {
            return error.InvalidGeomWorkersPerJob;
        }
        if (threading.max_raster_workers_per_job == 0) {
            return error.InvalidRasterWorkersPerJob;
        }
    }
    if (config.advanced.raster.tile_size_min == 0) {
        return error.InvalidTileSizeMin;
    }
    if (config.advanced.raster.tile_size_max == 0) {
        return error.InvalidTileSizeMax;
    }
    if (config.advanced.raster.tile_size_min > config.advanced.raster.tile_size_max) {
        return error.InvalidTileSizeRange;
    }
    if (config.advanced.raster.tile_size_override) |tile_size_override| {
        if (tile_size_override < config.advanced.raster.tile_size_min or
            tile_size_override > config.advanced.raster.tile_size_max)
        {
            return error.InvalidTileSizeOverride;
        }
    }
    if (config.advanced.raster.global_subpx_tile_size_min == 0) {
        return error.InvalidGlobalSubpxTileSizeMin;
    }
    if (config.advanced.raster.global_subpx_tile_size_max == 0) {
        return error.InvalidGlobalSubpxTileSizeMax;
    }
    if (config.advanced.raster.global_subpx_tile_size_min >
        config.advanced.raster.global_subpx_tile_size_max)
    {
        return error.InvalidGlobalSubpxTileSizeRange;
    }
    if (config.advanced.raster.global_subpx_tile_size_override) |tile_size_override| {
        if (tile_size_override < config.advanced.raster.global_subpx_tile_size_min or
            tile_size_override > config.advanced.raster.global_subpx_tile_size_max)
        {
            return error.InvalidGlobalSubpxTileSizeOverride;
        }
    }
    if (config.advanced.raster.global_subpx_stripe_size_min == 0) {
        return error.InvalidGlobalSubpxStripeSizeMin;
    }
    if (config.advanced.raster.global_subpx_stripe_size_max == 0) {
        return error.InvalidGlobalSubpxStripeSizeMax;
    }
    if (config.advanced.raster.global_subpx_stripe_size_min >
        config.advanced.raster.global_subpx_stripe_size_max)
    {
        return error.InvalidGlobalSubpxStripeSizeRange;
    }
    if (config.advanced.raster.global_subpx_stripe_size_override) |stripe_size_override| {
        if (stripe_size_override < config.advanced.raster.global_subpx_stripe_size_min or
            stripe_size_override > config.advanced.raster.global_subpx_stripe_size_max)
        {
            return error.InvalidGlobalSubpxStripeSizeOverride;
        }
    }
    if (config.output.save_frame_buff_count == 0) {
        return error.InvalidSaveFrameBuffCount;
    }
}

// --------------------------------------------------------------------------------------
// Mesh & Array Metadata Checks
// --------------------------------------------------------------------------------------

fn checkMeshesMetadata(
    meshes: []const luca.MeshInput,
    cam_inps: []const luca.CameraInput,
) InputValidationError!void {
    if (meshes.len == 0) {
        return error.NoMeshes;
    }

    for (meshes) |mesh| {
        if (mesh.coords.mat.rows_num == 0) {
            return error.ZeroCoordinateCount;
        }
        if (mesh.coords.mat.cols_num != 3 or
            mesh.coords.mem.len != mesh.coords.mat.rows_num * 3)
        {
            return error.InvalidCoordinateDimensions;
        }

        const expected_nodes_per_elem = mesh.mesh_type.getNodesNum();
        if (mesh.connect.table.rows_num == 0) {
            return error.ZeroElementCount;
        }
        if (mesh.connect.table.cols_num != expected_nodes_per_elem or
            mesh.connect.table_mem.len !=
                mesh.connect.table.rows_num * mesh.connect.table.cols_num)
        {
            return error.InvalidConnectivityDimensions;
        }

        if (mesh.disp) |disp_field| {
            if (disp_field.array.dims.len != 3 or
                disp_field.array.dims[0] == 0 or
                disp_field.array.dims[1] != mesh.coords.mat.rows_num or
                disp_field.array.dims[2] != 3 or
                disp_field.array_mem.len !=
                    disp_field.array.dims[0] *
                        disp_field.array.dims[1] *
                        disp_field.array.dims[2])
            {
                return error.InvalidDisplacementDimensions;
            }
        }

        if (mesh.subtess_divs) |divs| {
            if (divs == 0) {
                return error.InvalidSubtessDivs;
            }
            if (mesh.mesh_type == .tri3 or mesh.mesh_type == .tri3opt) {
                return error.UnsupportedSubtessMeshType;
            }
        }

        if (mesh.mesh_type == .tri3opt) {
            for (cam_inps) |cam_inp| {
                if (!luca.cameraprojops.isNoDistort(cam_inp.distort)) {
                    return error.DistortNotSuppedWithTri3Opt;
                }
            }
        }

        const shaders = mesh.shaders;
        if (shaders.mono_direct == null and shaders.mono_pipe == null and
            shaders.ir_direct == null and shaders.ir_pipe == null and
            shaders.rgb_pipe == null and shaders.multifield_pipe == null)
        {
            return error.InvalidShaderPipe;
        }
        if ((shaders.mono_direct != null and shaders.mono_pipe != null) or
            (shaders.ir_direct != null and shaders.ir_pipe != null))
            return error.DuplicateShaderFormat;
        if (shaders.mono_direct) |shader|
            try checkShaderMonoMetadata(shader, mesh.coords.mat.rows_num, &mesh.connect);
        if (shaders.mono_pipe) |pipe|
            try checkPipeMetadata(pipe, mesh.coords.mat.rows_num, &mesh.connect, 1);
        if (shaders.rgb_pipe) |pipe|
            try checkPipeMetadata(pipe, mesh.coords.mat.rows_num, &mesh.connect, 3);
        if (shaders.ir_direct) |shader|
            try checkShaderMonoMetadata(shader, mesh.coords.mat.rows_num, &mesh.connect);
        if (shaders.ir_pipe) |pipe|
            try checkPipeMetadata(pipe, mesh.coords.mat.rows_num, &mesh.connect, 1);
        if (shaders.multifield_pipe) |pipe| {
            // Full validation scans all supplied sources, even when no camera uses this pipe.
            const written = try checkPipeStageMetadata(
                pipe,
                mesh.coords.mat.rows_num,
                &mesh.connect,
            );
            var checked_channels: [(max_channels + 1)]bool = @splat(false);
            for (cam_inps) |camera| {
                if (camera.render_format != .multifield) continue;
                const channels = camera.render_format.multifield;
                if (channels == 0 or channels > max_channels)
                    return error.InvalidRenderFormatChannels;
                if (checked_channels[channels]) continue;
                try checkPipeResolverMetadata(pipe, written, channels);
                checked_channels[channels] = true;
            }
        }
    }
}

fn pipeSourceChannels(source: luca.PipeSourceInput) u8 {
    return switch (source) {
        .nodal => |s| s.field.getFieldsN(),
        .elem => |s| s.field.getFieldsN(),
        .tex_u8, .tex_u16, .tex_f => 1,
        .tex_rgb_u8, .tex_rgb_u16, .tex_rgb_f => 3,
        .tex_multi_u8 => |t| @intCast(t.tex.array.dims[0]),
        .tex_multi_u16 => |t| @intCast(t.tex.array.dims[0]),
        .tex_multi_f => |t| @intCast(t.tex.array.dims[0]),
        .func, .speckle => 1,
        .func_rgb => 3,
        .func_multi => |f| @intCast(f.channels.len),
    };
}

// --------------------------------------------------------------------------------------
// Camera & PSF Checks
// --------------------------------------------------------------------------------------

fn checkCameras(
    cam_inps: []const luca.CameraInput,
    config: rasterconfig.RasterConfig,
) InputValidationError!void {
    if (cam_inps.len == 0) {
        return error.NoCameras;
    }
    for (cam_inps) |cam_inp| {
        try checkCamInp(cam_inp);
        if ((config.save_strategy == .disk or config.save_strategy == .both) and
            cam_inp.output_files.len == 0) return error.InvalidImageSaveOpts;
        for (cam_inp.output_files, 0..) |opts, ii| {
            try checkScaling(opts.scaling);
            if (cam_inp.render_format == .rgb and opts.format == .tiff)
                return error.InvalidImageSaveOpts;
            switch (opts.format) {
                .bmp, .ppm, .tiff => if (opts.file_bits != 8 and opts.file_bits != 16)
                    return error.InvalidImageSaveOpts,
                .fimg => if (opts.file_bits != null) return error.InvalidImageSaveOpts,
                .csv => if (opts.file_bits != null and opts.file_bits != 8 and opts.file_bits != 16)
                    return error.InvalidImageSaveOpts,
            }
            if (opts.file_bits) |file_bits| {
                const adc_bits = opts.adc_bits orelse file_bits;
                if (adc_bits == 0 or adc_bits > file_bits)
                    return error.InvalidImageSaveOpts;
            } else if (opts.adc_bits != null or opts.packing != .spread) {
                return error.InvalidImageSaveOpts;
            }
            for (cam_inp.output_files[0..ii]) |previous| {
                if (previous.format == opts.format) return error.InvalidImageSaveOpts;
            }
        }
        try checkGlobalSubpxAlignment(config, cam_inp.sub_sample);
    }
}

fn checkCamInp(cam_inp: luca.CameraInput) InputValidationError!void {
    if (cam_inp.render_format == .multifield and
        (cam_inp.render_format.multifield == 0 or
            cam_inp.render_format.multifield > max_channels))
    {
        return error.InvalidRenderFormatChannels;
    }
    if (cam_inp.pixels_num[0] == 0 or cam_inp.pixels_num[1] == 0) {
        return error.InvalidCameraPixels;
    }
    if (!isFiniteSlice(&cam_inp.pixels_size) or
        cam_inp.pixels_size[0] <= 0.0 or
        cam_inp.pixels_size[1] <= 0.0)
    {
        return error.InvalidCameraPixelSize;
    }
    if (!std.math.isFinite(cam_inp.focal_length) or
        cam_inp.focal_length <= 0.0)
    {
        return error.InvalidCameraFocalLength;
    }
    if (cam_inp.sub_sample == 0) {
        return error.InvalidCameraSubSample;
    }
    if (!std.math.isFinite(cam_inp.background_value)) {
        return error.InvalidBackgroundValue;
    }
    if (!isFiniteVec3(cam_inp.pos_world) or
        !isFiniteVec3(cam_inp.roi_cent_world))
    {
        return error.InvalidCameraRoi;
    }

    const dx = cam_inp.pos_world.get(0) - cam_inp.roi_cent_world.get(0);
    const dy = cam_inp.pos_world.get(1) - cam_inp.roi_cent_world.get(1);
    const dz = cam_inp.pos_world.get(2) - cam_inp.roi_cent_world.get(2);
    const dist_sq = dx * dx + dy * dy + dz * dz;
    if (dist_sq < MIN_CAMERA_ROI_DIST * MIN_CAMERA_ROI_DIST) {
        return error.InvalidCameraRoi;
    }

    if (!isFiniteSlice(@as(*const [9]F, @ptrCast(&cam_inp.rot_world.matrix.mat)))) {
        return error.InvalidCameraRotation;
    }
    if (!isValidRotationMatrix(cam_inp.rot_world.matrix)) {
        return error.InvalidCameraRotation;
    }
    if (!isValidDistort(cam_inp.distort)) {
        return error.InvalidCameraDistort;
    }
    if (!isValidPsf(cam_inp.psf)) {
        return error.InvalidCameraPsf;
    }
}

fn isValidRotationMatrix(mat: anytype) bool {
    const r00 = mat.get(0, 0);
    const r01 = mat.get(0, 1);
    const r02 = mat.get(0, 2);
    const r10 = mat.get(1, 0);
    const r11 = mat.get(1, 1);
    const r12 = mat.get(1, 2);
    const r20 = mat.get(2, 0);
    const r21 = mat.get(2, 1);
    const r22 = mat.get(2, 2);

    const norm_row0 = r00 * r00 + r01 * r01 + r02 * r02;
    const norm_row1 = r10 * r10 + r11 * r11 + r12 * r12;
    const norm_row2 = r20 * r20 + r21 * r21 + r22 * r22;

    if (@abs(norm_row0 - 1.0) > ROTATION_UNIT_TOLERANCE or
        @abs(norm_row1 - 1.0) > ROTATION_UNIT_TOLERANCE or
        @abs(norm_row2 - 1.0) > ROTATION_UNIT_TOLERANCE)
    {
        return false;
    }

    const dot01 = r00 * r10 + r01 * r11 + r02 * r12;
    const dot02 = r00 * r20 + r01 * r21 + r02 * r22;
    const dot12 = r10 * r20 + r11 * r21 + r12 * r22;

    if (@abs(dot01) > ROTATION_ORTHO_TOLERANCE or
        @abs(dot02) > ROTATION_ORTHO_TOLERANCE or
        @abs(dot12) > ROTATION_ORTHO_TOLERANCE)
    {
        return false;
    }

    const det = r00 * (r11 * r22 - r12 * r21) -
        r01 * (r10 * r22 - r12 * r20) +
        r02 * (r10 * r21 - r11 * r20);

    if (@abs(det - 1.0) > ROTATION_DET_TOLERANCE) {
        return false;
    }

    return true;
}

fn checkGlobalSubpxAlignment(
    config: rasterconfig.RasterConfig,
    sub_samp: u32,
) InputValidationError!void {
    if (config.advanced.raster.buffer_mode == .tile_local) return;

    const tile_size = config.advanced.raster.global_subpx_tile_size_override orelse
        config.advanced.raster.global_subpx_tile_size_min;
    if (@mod(tile_size, sub_samp) != 0) {
        return error.GlobalSubpxTileSizeNotAligned;
    }
    if (config.advanced.raster.buffer_mode == .global_subpx_stripe) {
        const stripe_size =
            config.advanced.raster.global_subpx_stripe_size_override orelse
            config.advanced.raster.global_subpx_stripe_size_min;
        if (@mod(stripe_size, sub_samp) != 0) {
            return error.GlobalSubpxStripeSizeNotAligned;
        }
    }
}

// --------------------------------------------------------------------------------------
// Shader & Texture Metadata Checks
// --------------------------------------------------------------------------------------

fn checkPipeMetadata(
    pipe: luca.ShaderPipeInput,
    coords_num: usize,
    connect: *const luca.Connect,
    channels: u8,
) InputValidationError!void {
    const written = try checkPipeStageMetadata(pipe, coords_num, connect);
    try checkPipeResolverMetadata(pipe, written, channels);
}

fn checkPipeStageMetadata(
    pipe: luca.ShaderPipeInput,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!luca.shaderpipe.RegistersWritten {
    if (pipe.stages.len == 0 or pipe.stages.len > pipe_cfg.max_stages) return error.InvalidShaderPipe;
    var written: luca.shaderpipe.RegistersWritten = .{};
    for (pipe.stages) |stage| switch (stage) {
        .shader => |src| {
            try checkPipeSourceMetadata(src.shader, coords_num, connect);
            const count = pipeSourceChannels(src.shader);
            for (0..count) |offset| {
                var dest = src.register_dest;
                const index = @as(usize, dest.index) + offset;
                if (index >= pipe_cfg.max_registers) return error.InvalidShaderPipe;
                dest.index = @intCast(index);
                written.recordWrite(dest) catch return error.InvalidShaderPipe;
            }
        },
        .grey_to_emissivity => |m| {
            if (!written.isWritten(m.register_source) or m.register_source.kind != .channel or
                m.register_dest.kind != .parameter or
                !std.math.isFinite(m.emissivity_at_black) or
                !std.math.isFinite(m.emissivity_at_white) or
                !std.math.isFinite(m.greylevel_at_black) or
                !std.math.isFinite(m.greylevel_at_white) or
                m.greylevel_at_white <= m.greylevel_at_black or
                m.emissivity_at_black < 0 or m.emissivity_at_black > 1 or
                m.emissivity_at_white < 0 or m.emissivity_at_white > 1)
            {
                return error.InvalidShaderPipe;
            }
            written.recordWrite(m.register_dest) catch return error.InvalidShaderPipe;
        },
        .clamp => |c| {
            if (!written.isWritten(c.register_source) or !std.math.isFinite(c.lower) or
                !std.math.isFinite(c.upper) or c.lower > c.upper)
            {
                return error.InvalidShaderPipe;
            }
            written.recordWrite(c.register_dest) catch return error.InvalidShaderPipe;
        },
        .affine_map => |m| {
            if (!written.isWritten(m.register_source) or !std.math.isFinite(m.gain) or
                !std.math.isFinite(m.offset)) return error.InvalidShaderPipe;
            written.recordWrite(m.register_dest) catch return error.InvalidShaderPipe;
        },
        .lut_map => |m| {
            if (!written.isWritten(m.register_source)) return error.InvalidShaderPipe;
            m.lookup.validate() catch return error.InvalidShaderPipe;
            written.recordWrite(m.register_dest) catch return error.InvalidShaderPipe;
        },
        .blend => |m| {
            if (!written.isWritten(m.a) or !written.isWritten(m.b)) return error.InvalidShaderPipe;
            switch (m.alpha) {
                .fixed => |alpha| if (!std.math.isFinite(alpha)) {
                    return error.InvalidShaderPipe;
                },
                .register => |register_ref| if (!written.isWritten(register_ref)) {
                    return error.InvalidShaderPipe;
                },
            }
            written.recordWrite(m.register_dest) catch return error.InvalidShaderPipe;
        },
        .normalise => |m| {
            if (m.components != 2 and m.components != 3) return error.InvalidShaderPipe;
            if (m.register_source.kind == .constant or m.register_dest.kind == .constant) {
                return error.InvalidShaderPipe;
            }
            for (0..m.components) |offset| {
                const src_idx = @as(usize, m.register_source.index) + offset;
                const dst_idx = @as(usize, m.register_dest.index) + offset;
                if (src_idx >= pipe_cfg.max_registers or dst_idx >= pipe_cfg.max_registers) {
                    return error.InvalidShaderPipe;
                }
                var src = m.register_source;
                src.index = @intCast(src_idx);
                if (!written.isWritten(src)) return error.InvalidShaderPipe;
            }
            for (0..m.components) |offset| {
                var dest = m.register_dest;
                dest.index += @intCast(offset);
                written.recordWrite(dest) catch return error.InvalidShaderPipe;
            }
        },
    };
    return written;
}

fn checkPipeResolverMetadata(
    pipe: luca.ShaderPipeInput,
    written: luca.shaderpipe.RegistersWritten,
    channels: u8,
) InputValidationError!void {
    pipe.resolver.validate(written, pipe.constants, channels) catch return error.InvalidShaderPipe;
}

fn checkShaderMonoMetadata(
    shader: luca.ShaderMonoInput,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    switch (shader) {
        .tex_u8 => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .speckle => |speckle| try checkSpeckleMetadata(speckle, coords_num, connect),
        .tex_u16 => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .tex_f => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .nodal => |nodal_shader| {
            try checkNodalShaderMetadata(nodal_shader, coords_num);
            if (nodal_shader.field.getFieldsN() != 1) return error.UnsuppedImageModeFieldCount;
        },
        .elem => |elem_shader| {
            try checkElemShaderMetadata(elem_shader, connect.getElemsNum());
            if (elem_shader.field.getFieldsN() != 1) return error.UnsuppedImageModeFieldCount;
        },
        .func => |func_shader| try checkFuncShaderMetadata(func_shader, coords_num, connect),
    }
}

fn checkPipeSourceMetadata(
    source: luca.PipeSourceInput,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    switch (source) {
        .tex_u8 => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .speckle => |speckle| try checkSpeckleMetadata(speckle, coords_num, connect),
        .tex_u16 => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .tex_f => |tex_shader| try checkTexShaderMetadata(tex_shader, 1, coords_num, connect),
        .tex_rgb_u8 => |tex_shader| try checkTexShaderMetadata(tex_shader, 3, coords_num, connect),
        .tex_rgb_u16 => |tex_shader| try checkTexShaderMetadata(tex_shader, 3, coords_num, connect),
        .tex_rgb_f => |tex_shader| try checkTexShaderMetadata(tex_shader, 3, coords_num, connect),
        .tex_multi_u8 => |t| try checkTexMultiMetadata(t, coords_num, connect),
        .tex_multi_u16 => |t| try checkTexMultiMetadata(t, coords_num, connect),
        .tex_multi_f => |t| try checkTexMultiMetadata(t, coords_num, connect),
        .nodal => |nodal_shader| try checkNodalShaderMetadata(nodal_shader, coords_num),
        .elem => |elem_shader| try checkElemShaderMetadata(elem_shader, connect.getElemsNum()),
        .func, .func_rgb => |func_shader| try checkFuncShaderMetadata(func_shader, coords_num, connect),
        .func_multi => |multi| try checkFuncMultiShaderMetadata(multi, coords_num, connect),
    }
}

fn checkSpeckleMetadata(
    speckle: luca.SpeckleInput,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    try luca.uvtypes.validateLayout(speckle.uvs, connect, coords_num);
    if (speckle.bits) |bits| switch (bits) {
        8, 10, 12, 14, 16 => {},
        else => return error.InvalidShaderBitDepth,
    };
    try checkScaling(speckle.scaling);
    if (!std.math.isFinite(speckle.output_gain) or
        !std.math.isFinite(speckle.output_offset)) return error.InvalidSpeckleOutputTransform;
    try speckle.params.validate();
}

fn checkTexShaderMetadata(
    tex_shader: anytype,
    expected_channels: usize,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    try checkTexMetadata(tex_shader.tex, expected_channels);
    try luca.uvtypes.validateLayout(tex_shader.uvs, connect, coords_num);
    try checkSampCfg(tex_shader.samp_cfg);
    if (!std.math.isFinite(tex_shader.output_gain) or
        !std.math.isFinite(tex_shader.output_offset)) return error.InvalidShaderOutputMap;
    try checkScaling(tex_shader.scaling);
}

fn checkNodalShaderMetadata(
    nodal_shader: luca.NodalInput,
    coords_num: usize,
) InputValidationError!void {
    const field_dims = nodal_shader.field.array.dims;
    if (field_dims.len != 3 or
        field_dims[0] == 0 or
        field_dims[1] != coords_num or
        field_dims[2] == 0 or
        field_dims[2] > buildconfig.config.max_nodal_fields)
    {
        return error.InvalidNodalFieldDimensions;
    }
    if (!std.math.isFinite(nodal_shader.output_gain) or
        !std.math.isFinite(nodal_shader.output_offset)) return error.InvalidShaderOutputMap;
    try checkScaling(nodal_shader.scaling);
}

fn checkElemShaderMetadata(
    elem_shader: luca.ElemInput,
    elems_num: usize,
) InputValidationError!void {
    const field_dims = elem_shader.field.array.dims;
    if (field_dims.len != 3 or
        field_dims[0] == 0 or
        field_dims[1] != elems_num or
        field_dims[2] == 0 or
        field_dims[2] > buildconfig.config.max_nodal_fields)
    {
        return error.InvalidElemFieldDimensions;
    }
    if (!std.math.isFinite(elem_shader.output_gain) or
        !std.math.isFinite(elem_shader.output_offset)) return error.InvalidShaderOutputMap;
    try checkScaling(elem_shader.scaling);
}

fn checkFuncShaderMetadata(
    func_shader: anytype,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    const require_uvs = func_shader.coord_mode == .uv;
    try checkOptionalUvMetadata(func_shader.uvs, coords_num, connect, require_uvs);
    if (!std.math.isFinite(func_shader.output_gain) or
        !std.math.isFinite(func_shader.output_offset)) return error.InvalidShaderOutputMap;
    try checkScaling(func_shader.scaling);
    try checkFuncParams(func_shader.builtin, func_shader.params);
}

fn checkFuncMultiShaderMetadata(
    multi: luca.FuncMultiInput,
    coords_num: usize,
    connect: *const luca.Connect,
) InputValidationError!void {
    if (multi.channels.len == 0 or multi.channels.len > max_channels)
        return error.UnsuppedImageModeFieldCount;
    try checkOptionalUvMetadata(multi.uvs, coords_num, connect, multi.coord_mode == .uv);
    for (multi.channels) |ch| {
        if (!std.math.isFinite(ch.output_gain) or
            !std.math.isFinite(ch.output_offset)) return error.InvalidShaderOutputMap;
        try checkScaling(ch.scaling);
        try checkFuncParams(ch.builtin, ch.params);
    }
}

fn checkTexMultiMetadata(t: anytype, coords_num: usize, connect: *const luca.Connect) InputValidationError!void {
    try luca.validatearrays.checkTexMultiLayout(t.tex);
    try luca.uvtypes.validateLayout(t.uvs, connect, coords_num);
    try checkSampCfg(t.samp_cfg);
    if (!std.math.isFinite(t.output_gain) or
        !std.math.isFinite(t.output_offset)) return error.InvalidShaderOutputMap;
    try checkScaling(t.scaling);
}

fn checkTexMetadata(tex: anytype, expected_channels: usize) InputValidationError!void {
    const dims = tex.array.dims;
    if (dims.len != 3 or
        dims[0] != expected_channels or
        dims[1] == 0 or
        dims[2] == 0 or
        tex.rows_num != dims[1] or
        tex.cols_num != dims[2])
    {
        return error.InvalidTextureDimensions;
    }
}

fn checkOptionalUvMetadata(
    uvs_opt: ?luca.UVInput,
    coords_num: usize,
    connect: *const luca.Connect,
    required: bool,
) InputValidationError!void {
    if (uvs_opt) |uvs| {
        try luca.uvtypes.validateLayout(uvs, connect, coords_num);
    } else if (required) {
        return error.MissingUvs;
    }
}

fn checkSampCfg(samp_cfg: luca.TexSampConfig) InputValidationError!void {
    if (!samp_cfg.isValid()) {
        return error.InvalidTexSampleConfig;
    }
}

fn checkScaling(scaling: luca.ScaleStrategy) InputValidationError!void {
    switch (scaling) {
        .none, .auto => {},
        .fixed => |bounds| {
            if (!isFiniteSlice(&bounds) or bounds[0] > bounds[1]) {
                return error.InvalidScalingBounds;
            }
        },
        .frac => |bounds| {
            if (!isFiniteSlice(&bounds) or
                bounds[0] < 0.0 or
                bounds[1] > 1.0 or
                bounds[0] > bounds[1])
            {
                return error.InvalidScalingBounds;
            }
        },
    }
}

fn checkFuncParams(
    builtin: luca.FuncShaderBuiltin,
    params: luca.FuncShaderParams,
) InputValidationError!void {
    if (!isFiniteSlice(&params.coord_scale) or
        params.coord_scale[0] == 0.0 or
        params.coord_scale[1] == 0.0 or
        !isFiniteSlice(&params.coord_offset))
    {
        return error.InvalidFuncShaderParams;
    }

    if (std.meta.activeTag(params.settings) != builtin) {
        return error.InvalidFuncShaderParams;
    }

    switch (params.settings) {
        .constant => |c| {
            if (!std.math.isFinite(c.value) or !isFiniteSlice(&c.value_rgb)) {
                return error.InvalidFuncShaderParams;
            }
        },
        .linear => |lin| {
            if (!isFiniteSlice(&lin.coeffs) or !isFinite2D(3, 3, &lin.coeffs_rgb)) {
                return error.InvalidFuncShaderParams;
            }
        },
        .quadratic => |quad| {
            if (!isFiniteSlice(&quad.coeffs) or !isFinite2D(3, 6, &quad.coeffs_rgb)) {
                return error.InvalidFuncShaderParams;
            }
        },
        .sinusoidal, .sinusoidal_approx => |sin| {
            if (!isFiniteSlice(&sin.wave_num_scalar) or
                !isFiniteSlice(&sin.wave_num_rgb) or
                !isFiniteSlice(&sin.amplitudes) or
                !isFiniteSlice(&sin.amplitudes_rgb) or
                !std.math.isFinite(sin.bias) or
                !isFiniteSlice(&sin.bias_rgb))
            {
                return error.InvalidFuncShaderParams;
            }
        },
        .checker => |chk| {
            if (!isFiniteSlice(&chk.levels) or !isFinite2D(2, 3, &chk.levels_rgb)) {
                return error.InvalidFuncShaderParams;
            }
        },
        .checker_smooth => |chk| {
            if (!std.math.isFinite(chk.frequency) or chk.frequency <= 0.0) {
                return error.InvalidFuncShaderParams;
            }
        },
        .lambertian_normal_z => |lam| {
            if (!isFiniteSlice(&lam.coeffs) or !isFinite2D(3, 2, &lam.coeffs_rgb)) {
                return error.InvalidFuncShaderParams;
            }
        },
        .eggbox => |egg| {
            if (!std.math.isFinite(egg.mean) or
                !std.math.isFinite(egg.contrast) or
                !isFiniteSlice(&egg.pitch) or
                egg.pitch[0] == 0.0 or
                egg.pitch[1] == 0.0 or
                !isFiniteSlice(&egg.phase))
            {
                return error.InvalidFuncShaderParams;
            }
        },
    }
}

// --------------------------------------------------------------------------------------
// Output & Save Checks
// --------------------------------------------------------------------------------------

fn calcAllFramesImgDims(
    cam_inps: []const luca.CameraInput,
    num_time: usize,
    out_num_fields: u8,
) [5]usize {
    std.debug.assert(cam_inps.len > 0);

    var max_pix_num = cam_inps[0].pixels_num;
    for (cam_inps[1..]) |cam_inp| {
        max_pix_num[0] = @max(max_pix_num[0], cam_inp.pixels_num[0]);
        max_pix_num[1] = @max(max_pix_num[1], cam_inp.pixels_num[1]);
    }

    return .{
        cam_inps.len,
        num_time,
        @as(usize, out_num_fields),
        max_pix_num[1],
        max_pix_num[0],
    };
}

fn validOutBuffErr(
    config: rasterconfig.RasterConfig,
    imgs_arr: ?*lm.NDArray(F),
    require_out_buff: bool,
    exp_dims: [5]usize,
) InputValidationError!void {
    if (config.save_strategy == .memory or config.save_strategy == .both) {
        if (imgs_arr) |imgs_arr_req| {
            try validAllFramesBuff(imgs_arr_req, exp_dims);
        } else if (require_out_buff) {
            return error.InvalidOutputBuff;
        }
    } else if (imgs_arr != null) {
        return error.InvalidOutputBuff;
    }
}

fn validAllFramesBuff(
    imgs_arr: *const lm.NDArray(F),
    exp_dims: [5]usize,
) InputValidationError!void {
    luca.imageops.validateImageBatchArray(imgs_arr, exp_dims) catch {
        return error.InvalidOutputBuff;
    };
}

// --------------------------------------------------------------------------------------
// Low-Level Distortion & PSF Validators
// --------------------------------------------------------------------------------------

fn isValidPolyMap(map: luca.PolyMap) bool {
    map.validate() catch return false;
    return true;
}

fn isValidDistort(distort: luca.DistortParams) bool {
    return switch (distort) {
        .none => true,
        .brown_con => |bc| isFiniteSlice(&[_]F{
            bc.k1,
            bc.k2,
            bc.k3,
            bc.p1,
            bc.p2,
        }),
        .brown_con_ext => |bc| isFiniteSlice(&[_]F{
            bc.k1,
            bc.k2,
            bc.k3,
            bc.k4,
            bc.k5,
            bc.k6,
            bc.p1,
            bc.p2,
            bc.s1,
            bc.s2,
            bc.s3,
            bc.s4,
            bc.tau_x,
            bc.tau_y,
        }),
        .poly => |poly| isValidPolyMap(poly),
        .brown_con_poly => |chain| isFiniteSlice(&[_]F{
            chain.brown_con.k1,
            chain.brown_con.k2,
            chain.brown_con.k3,
            chain.brown_con.p1,
            chain.brown_con.p2,
        }) and isValidPolyMap(chain.poly),
        .brown_con_ext_poly => |chain| isFiniteSlice(&[_]F{
            chain.brown_con_ext.k1,
            chain.brown_con_ext.k2,
            chain.brown_con_ext.k3,
            chain.brown_con_ext.k4,
            chain.brown_con_ext.k5,
            chain.brown_con_ext.k6,
            chain.brown_con_ext.p1,
            chain.brown_con_ext.p2,
            chain.brown_con_ext.s1,
            chain.brown_con_ext.s2,
            chain.brown_con_ext.s3,
            chain.brown_con_ext.s4,
            chain.brown_con_ext.tau_x,
            chain.brown_con_ext.tau_y,
        }) and isValidPolyMap(chain.poly),
    };
}

fn isValidPsf(psf: luca.PointSpreadFunc) bool {
    return switch (psf) {
        .pixel_box => |box| std.math.isFinite(box.supp_rad_px) and
            box.supp_rad_px >= 0.0,
        .gaussian => |gauss| isFiniteSlice(&[_]F{
            gauss.sigma_px,
            gauss.supp_rad_px,
        }) and
            gauss.sigma_px > 0.0 and
            gauss.supp_rad_px >= 0.0,
        .anisotropic_gaussian => |gauss| isFiniteSlice(&[_]F{
            gauss.sigma_x_px,
            gauss.sigma_y_px,
            gauss.theta_rad,
            gauss.supp_rad_px,
        }) and
            gauss.sigma_x_px > 0.0 and
            gauss.sigma_y_px > 0.0 and
            gauss.supp_rad_px >= 0.0,
    };
}

// --------------------------------------------------------------------------------------
// Generic Low-Level Helpers
// --------------------------------------------------------------------------------------

fn isFiniteSlice(vals: []const F) bool {
    for (vals) |value| {
        if (!std.math.isFinite(value)) {
            return false;
        }
    }
    return true;
}

fn isFinite2D(comptime N1: usize, comptime N2: usize, arr: *const [N1][N2]F) bool {
    for (arr) |*row| {
        if (!isFiniteSlice(row)) {
            return false;
        }
    }
    return true;
}

fn isFiniteVec3(vec_val: anytype) bool {
    return isFiniteSlice(&vec_val.vec);
}

test "raster configuration rejects invalid distortion edge spacing" {
    var config = rasterconfig.RasterConfig{};
    for ([_]F{ 0.0, -1.0, std.math.nan(F), std.math.inf(F) }) |spacing| {
        config.advanced.distortion.edge_spacing_px = spacing;
        try std.testing.expectError(
            error.InvalidDistortEdgeSpacing,
            checkRasterConfig(config),
        );
    }
}

test "pipe metadata validates every distinct requested multifield channel count" {
    var coords = [_]F{ 0, 0, 0, 1, 0, 0, 0, 1, 0 };
    var connect = [_]usize{ 0, 1, 2 };
    const ch0 = luca.Register{ .kind = .channel, .index = 0 };
    const stages = [_]luca.ShaderPipeStageInput{
        .{ .shader = .{
            .shader = .{ .func = .{ .builtin = .constant } },
            .register_dest = ch0,
        } },
    };
    const meshes = [_]luca.MeshInput{.{
        .mesh_type = .tri3,
        .coords = luca.Coords.init(&coords, 3),
        .connect = luca.Connect.init(&connect, 1, 3),
        .disp = null,
        .shaders = .{ .multifield_pipe = .{
            .stages = &stages,
            .resolver = .{ .identity = &.{ch0} },
        } },
    }};
    var cameras: [3]luca.CameraInput = @splat(.{
        .pixels_num = .{ 16, 16 },
        .pixels_size = .{ 1, 1 },
        .pos_world = .initSlice(&.{ 0, 0, 1 }),
        .rot_world = .init(0, 0, 0),
        .roi_cent_world = .initSlice(&.{ 0, 0, 0 }),
        .focal_length = 1,
        .sub_sample = 1,
    });
    for (&cameras) |*camera| camera.render_format = .{ .multifield = 1 };
    try checkMeshesMetadata(&meshes, &cameras);
    try checkPipeCompatibility(&cameras, &meshes);

    cameras[2].render_format = .{ .multifield = 2 };
    try std.testing.expectError(error.InvalidShaderPipe, checkMeshesMetadata(&meshes, &cameras));
    cameras[2].render_format = .{ .multifield = 0 };
    try std.testing.expectError(error.InvalidRenderFormatChannels, checkMeshesMetadata(&meshes, &cameras));
    cameras[2].render_format = .{ .multifield = max_channels + 1 };
    try std.testing.expectError(error.InvalidRenderFormatChannels, checkMeshesMetadata(&meshes, &cameras));
}

test "generic pipe stages validate ordered reads and single writers" {
    var indices_1 = [_]usize{ 0, 1, 2 };
    const connect = luca.Connect.init(&indices_1, 1, 3);
    const ch0 = luca.Register{ .kind = .channel, .index = 0 };
    const ch1 = luca.Register{ .kind = .channel, .index = 1 };
    const ch2 = luca.Register{ .kind = .channel, .index = 2 };
    const f0 = luca.Register{ .kind = .field, .index = 0 };
    const f1 = luca.Register{ .kind = .field, .index = 1 };
    const f2 = luca.Register{ .kind = .field, .index = 2 };
    const p0 = luca.Register{ .kind = .parameter, .index = 0 };
    const table = [_]F{ 0, 1, 2 };
    const original = [_]luca.ShaderPipeStageInput{
        .{
            .shader = .{
                .shader = .{ .func_rgb = .{ .builtin = .constant } },
                .register_dest = ch0,
            },
        },
        .{ .affine_map = .{ .register_source = ch0, .register_dest = f0, .gain = 2, .offset = 1 } },
        .{ .lut_map = .{ .register_source = f0, .register_dest = f1, .lookup = .{ .first = 0, .step = 1, .values = &table } } },
        .{ .blend = .{ .a = ch1, .b = f1, .register_dest = f2, .alpha = .{ .register = f0 } } },
        .{ .normalise = .{ .register_source = ch0, .register_dest = p0, .components = 3 } },
    };
    const result = [_]luca.Register{ch0};
    var stages = original;
    const pipe = luca.ShaderPipeInput{
        .stages = &stages,
        .resolver = .{ .identity = &result },
    };
    try checkPipeMetadata(pipe, 3, &connect, 1);

    stages[1] = .{ .affine_map = .{ .register_source = f1, .register_dest = f0, .gain = 1, .offset = 0 } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[1] = .{ .affine_map = .{ .register_source = ch0, .register_dest = f0, .gain = std.math.nan(F), .offset = 0 } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[1] = original[1];

    stages[2] = .{ .lut_map = .{ .register_source = f0, .register_dest = f1, .lookup = .{ .first = 0, .step = 0, .values = &table } } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[2] = original[2];

    stages[3] = .{ .blend = .{ .a = ch1, .b = f1, .register_dest = f2, .alpha = .{ .register = .{ .kind = .parameter, .index = 9 } } } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[3] = .{ .blend = .{ .a = ch1, .b = f1, .register_dest = f2, .alpha = .{ .fixed = std.math.inf(F) } } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[3] = original[3];

    stages[4] = .{ .normalise = .{ .register_source = ch0, .register_dest = p0, .components = 4 } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[4] = .{ .normalise = .{ .register_source = ch0, .register_dest = ch2, .components = 3 } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
    stages[4] = .{ .normalise = .{ .register_source = ch0, .register_dest = .{ .kind = .parameter, .index = 15 }, .components = 2 } };
    try std.testing.expectError(error.InvalidShaderPipe, checkPipeMetadata(pipe, 3, &connect, 1));
}

test "texture and function validation checks strided UV bounds before scanning logical entries" {
    const alloc = std.testing.allocator;
    const tex = try luca.TexDataFix(u8, 1).init(alloc, 2, 2);
    defer tex.deinit(alloc);
    const multi = try luca.TexDataDyn(u8).init(alloc, 2, 2, 2);
    defer multi.deinit(alloc);
    var coords = [_]F{ 0, 0, 0, 1, 0, 0, 0, 1, 0 };
    var connect = [_]usize{ 0, 1, 2 };
    var dims = [_]usize{ 3, 2 };
    var strides = [_]usize{ 2, 7 };
    const pad = std.math.nan(F);
    var values = [_]F{ 0, pad, 1, pad, 0, pad, pad, 0, pad, 0, pad, 1 };
    const valid = lm.NDArray(F){ .slice = &values, .dims = &dims, .strides = &strides };
    var overflow_strides = [_]usize{ 2, std.math.maxInt(usize) };
    const inputs = [_]lm.NDArray(F){
        .{ .slice = &values, .dims = &dims, .strides = strides[0..1] },
        .{ .slice = values[0 .. values.len - 1], .dims = &dims, .strides = &strides },
        .{ .slice = &values, .dims = &dims, .strides = &overflow_strides },
        valid,
    };
    const Source = enum { texture, function, texture_multi, function_multi };
    for (std.enums.values(Source)) |source| {
        for (inputs, 0..) |uvs, i| {
            var mesh = luca.MeshInput{
                .mesh_type = .tri3,
                .coords = luca.Coords.init(&coords, 3),
                .connect = luca.Connect.init(&connect, 1, 3),
                .disp = null,
                .shaders = .{},
            };
            var stages: [1]luca.ShaderPipeStageInput = undefined;
            const ch0 = luca.Register{ .kind = .channel, .index = 0 };
            switch (source) {
                .texture => mesh.shaders.mono_direct = .{ .tex_u8 = .{ .uvs = .{ .nodal = uvs }, .tex = tex } },
                .function => mesh.shaders.mono_direct = .{ .func = .{
                    .uvs = .{ .nodal = uvs },
                    .builtin = .constant,
                    .coord_mode = .uv,
                } },
                .texture_multi, .function_multi => {
                    stages[0] = .{ .shader = .{
                        .shader = if (source == .texture_multi)
                            .{ .tex_multi_u8 = .{ .uvs = .{ .nodal = uvs }, .tex = multi } }
                        else
                            .{ .func_multi = .{
                                .uvs = .{ .nodal = uvs },
                                .coord_mode = .uv,
                                .channels = &.{.{ .builtin = .constant }},
                            } },
                        .register_dest = ch0,
                    } };
                    mesh.shaders.multifield_pipe = .{ .stages = &stages, .resolver = .{ .identity = &.{ch0} } };
                },
            }
            if (i != inputs.len - 1) {
                try std.testing.expectError(error.InvalidUvDimensions, checkMeshesMetadata(&.{mesh}, &.{}));
                continue;
            }
            try checkMeshesMetadata(&.{mesh}, &.{});
            try luca.validatearrays.checkRenderArrs(&.{mesh});
            values[values.len - 1] = std.math.inf(F);
            try std.testing.expectError(error.NonFiniteUvs, luca.validatearrays.checkRenderArrs(&.{mesh}));
            values[values.len - 1] = 1;
        }
    }
}

test "speckle metadata validates shapes and parameters without scanning UV payloads" {
    var indices_1 = [_]usize{ 0, 1, 2 };
    const connect = luca.Connect.init(&indices_1, 1, 3);
    const alloc = std.testing.allocator;
    var values = [_]F{ std.math.nan(F), 0, 1, 0, 0, 1 };
    const uvs = try lm.NDArray(F).init(alloc, &values, &.{ 3, 2 });
    defer uvs.deinit(alloc);
    const valid = luca.SpeckleInput{
        .uvs = .{ .nodal = uvs },
        .params = .{ .disk = .{ .coverage = 0.5, .radius = 0.1 } },
    };
    try checkShaderMonoMetadata(.{ .speckle = valid }, 3, &connect);
    try checkPipeSourceMetadata(.{ .speckle = valid }, 3, &connect);
    try std.testing.expectEqual(@as(u8, 1), pipeSourceChannels(.{ .speckle = valid }));
    try std.testing.expectError(error.InvalidUvDimensions, checkShaderMonoMetadata(.{ .speckle = valid }, 4, &connect));
    var malformed = valid;
    var dims = [_]usize{3};
    malformed.uvs.nodal.dims = &dims;
    try std.testing.expectError(error.InvalidUvDimensions, checkShaderMonoMetadata(.{ .speckle = malformed }, 3, &connect));
    var wrong_width = [_]usize{ 3, 1 };
    malformed.uvs.nodal.dims = &wrong_width;
    try std.testing.expectError(error.InvalidUvDimensions, checkShaderMonoMetadata(.{ .speckle = malformed }, 3, &connect));

    for ([_]F{ std.math.nan(F), std.math.inf(F), -std.math.inf(F) }) |invalid| {
        var shader = valid;
        shader.output_gain = invalid;
        try std.testing.expectError(error.InvalidSpeckleOutputTransform, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
        shader = valid;
        shader.output_offset = invalid;
        try std.testing.expectError(error.InvalidSpeckleOutputTransform, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
        shader = valid;
        shader.params.disk.radius = invalid;
        try std.testing.expectError(error.InvalidSpeckleRadius, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    }
    for ([_][2]F{ .{ 0, 0 }, .{ -0.0, 0 }, .{ 0.375, 0.375 }, .{ 1, 1 } }) |colors| {
        var shader = valid;
        shader.params.disk.foreground = colors[0];
        shader.params.disk.background = colors[1];
        try std.testing.expectError(error.SpeckleColorsMustDiffer, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    }
    var shader = valid;
    shader.params.disk.foreground = 0.375;
    shader.params.disk.background = std.math.nextAfter(F, 0.375, 1);
    try checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect);
    shader = valid;
    shader.params.disk.radius = 0;
    try std.testing.expectError(error.InvalidSpeckleRadius, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader.params = .{ .perlin = .{ .cell_size = 0 } };
    try std.testing.expectError(error.InvalidSpeckleCellSize, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader = valid;
    shader.params.disk.occupancy = 0;
    try std.testing.expectError(error.InvalidSpeckleOccupancy, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader = valid;
    shader.params.disk.foreground = 1.1;
    try std.testing.expectError(error.InvalidSpeckleForeground, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader = valid;
    shader.bits = 7;
    try std.testing.expectError(error.InvalidShaderBitDepth, checkPipeSourceMetadata(.{ .speckle = shader }, 3, &connect));
    try std.testing.expectError(error.InvalidShaderBitDepth, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader = valid;
    shader.scaling = .{ .fixed = .{ 1, 0 } };
    try std.testing.expectError(error.InvalidScalingBounds, checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect));
    shader = valid;
    shader.output_gain = -2;
    shader.output_offset = -0.5;
    shader.bits = null;
    try checkShaderMonoMetadata(.{ .speckle = shader }, 3, &connect);
}

test "elem shader metadata validation checks element dimensions and channels" {
    var indices_2 = [_]usize{ 0, 1, 2, 0, 2, 3 };
    const connect = luca.Connect.init(&indices_2, 2, 3);
    var indices_3 = [_]usize{ 0, 1, 2, 0, 2, 3, 0, 3, 1 };
    const three_elems = luca.Connect.init(&indices_3, 3, 3);
    const alloc = std.testing.allocator;
    var vals_mono = [_]F{ 1.0, 2.0 };
    const field_mono = luca.Field{
        .array = try lm.NDArray(F).init(alloc, &vals_mono, &.{ 1, 2, 1 }),
        .array_mem = &vals_mono,
    };
    defer field_mono.array.deinit(alloc);

    var vals_rgb = [_]F{ 1.0, 2.0, 3.0, 4.0, 5.0, 6.0 };
    const field_rgb = luca.Field{
        .array = try lm.NDArray(F).init(alloc, &vals_rgb, &.{ 1, 2, 3 }),
        .array_mem = &vals_rgb,
    };
    defer field_rgb.array.deinit(alloc);

    const valid_mono = luca.ElemInput{ .field = field_mono };
    const valid_rgb = luca.ElemInput{ .field = field_rgb };

    try checkShaderMonoMetadata(.{ .elem = valid_mono }, 4, &connect);
    try checkPipeSourceMetadata(.{ .elem = valid_rgb }, 4, &connect);
    try std.testing.expectEqual(@as(u8, 3), pipeSourceChannels(.{ .elem = valid_rgb }));

    try std.testing.expectError(
        error.InvalidElemFieldDimensions,
        checkShaderMonoMetadata(.{ .elem = valid_mono }, 4, &three_elems),
    );
    try std.testing.expectError(
        error.UnsuppedImageModeFieldCount,
        checkShaderMonoMetadata(.{ .elem = valid_rgb }, 4, &connect),
    );

    var bad_gain = valid_mono;
    bad_gain.output_gain = std.math.nan(F);
    try std.testing.expectError(
        error.InvalidShaderOutputMap,
        checkShaderMonoMetadata(.{ .elem = bad_gain }, 4, &connect),
    );
}

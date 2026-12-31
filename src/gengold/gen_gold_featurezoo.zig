// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const meshtypes = @import("../riley/zig/meshtypes.zig");
const std = @import("std");
const luca = @import("luca");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const mo = @import("../riley/zig/meshpipeline.zig");
const orch = @import("../dev_support/orchestration.zig");
const policy = @import("../dev_support/testpolicy.zig");
const rastcfg = @import("../riley/zig/rasterconfig.zig");
const riley = @import("../riley/zig/riley.zig");
const tcfg = @import("../dev_support/testconfig.zig");
const tests = @import("../dev_support/tests.zig");

const F = buildconfig.F;
const CameraInput = luca.CameraInput;
const MeshInput = luca.MeshInput;

const pixel_size_zoo = [2]F{ @floatCast(5.3e-6), @floatCast(5.3e-6) };
const focal_length_zoo: F = @floatCast(50.0e-3);

const Case = struct {
    shape: []const u8,
    elem: []const u8,
    mesh_type: luca.MeshType,
};

const cases = [_]Case{
    .{ .shape = "cube_surf", .elem = "quad9", .mesh_type = .quad9 },
    .{ .shape = "cube_surf", .elem = "tri6", .mesh_type = .tri6 },
    .{ .shape = "cylinder_surf", .elem = "quad8", .mesh_type = .quad8 },
    .{ .shape = "cylinder_surf", .elem = "tri6", .mesh_type = .tri6 },
    .{ .shape = "platewithhole_surf", .elem = "quad4", .mesh_type = .quad4 },
    .{ .shape = "platewithhole_surf", .elem = "tri3", .mesh_type = .tri3 },
};

const mesh_centers = [cases.len][3]F{
    .{ -0.015, 0.0075, 0.0 },
    .{ 0.0, 0.0075, 0.0 },
    .{ 0.015, 0.0075, 0.0 },
    .{ -0.015, -0.0075, 0.0 },
    .{ 0.0, -0.0075, 0.0 },
    .{ 0.015, -0.0075, 0.0 },
};

fn sliceFieldToTwoFrames(
    allocator: std.mem.Allocator,
    field: luca.Field,
) !luca.Field {
    const time_n = field.getTimeN();
    const node_n = field.getCoordN();
    const chan_n = field.getFieldsN();
    const last_t = if (time_n > 1) time_n - 1 else 0;
    var result = try luca.Field.initAlloc(allocator, 2, node_n, chan_n);
    for (0..node_n) |nn| {
        for (0..chan_n) |cc| {
            result.array.set(
                &.{ 0, nn, cc },
                field.array.get(&.{ 0, nn, cc }),
            );
            result.array.set(
                &.{ 1, nn, cc },
                field.array.get(&.{ last_t, nn, cc }),
            );
        }
    }
    return result;
}

fn buildRgbFieldTwoFrames(
    allocator: std.mem.Allocator,
    temp: luca.Field,
    disp: luca.Field,
) !luca.Field {
    const node_n = temp.getCoordN();
    const time_temp = temp.getTimeN();
    const time_disp = disp.getTimeN();
    const last_temp = if (time_temp > 1) time_temp - 1 else 0;
    const last_disp = if (time_disp > 1) time_disp - 1 else 0;

    var field = try luca.Field.initAlloc(allocator, 2, node_n, 3);
    for (0..node_n) |nn| {
        // Frame 0: static
        field.array.set(&.{ 0, nn, 0 }, temp.array.get(&.{ 0, nn, 0 }));
        field.array.set(&.{ 0, nn, 1 }, disp.array.get(&.{ 0, nn, 0 }));
        field.array.set(&.{ 0, nn, 2 }, disp.array.get(&.{ 0, nn, 1 }));

        // Frame 1: deformed
        field.array.set(&.{ 1, nn, 0 }, temp.array.get(&.{ last_temp, nn, 0 }));
        field.array.set(&.{ 1, nn, 1 }, disp.array.get(&.{ last_disp, nn, 0 }));
        field.array.set(&.{ 1, nn, 2 }, disp.array.get(&.{ last_disp, nn, 1 }));
    }
    return field;
}

fn buildElemFieldFromNodal(
    allocator: std.mem.Allocator,
    connect: *const luca.Connect,
    nodal_field: *const luca.Field,
) !luca.Field {
    const time_n = nodal_field.getTimeN();
    const elems_num = connect.getElemsNum();
    const fields_n = nodal_field.getFieldsN();
    const nodes_per_elem = connect.getNodesPerElem();
    const inv_nodes: F = 1.0 / @as(F, @floatFromInt(nodes_per_elem));

    var elem_field = try luca.Field.initAlloc(allocator, time_n, elems_num, fields_n);
    for (0..time_n) |tt| {
        for (0..elems_num) |ee| {
            const elem_nodes = connect.getElem(ee);
            for (0..@as(usize, fields_n)) |ff| {
                var sum: F = 0.0;
                for (elem_nodes) |node_idx| {
                    sum += nodal_field.array.get(&.{ tt, node_idx, ff });
                }
                elem_field.array.set(&.{ tt, ee, ff }, sum * inv_nodes);
            }
        }
    }
    return elem_field;
}

fn textureShaderMono(
    texture: luca.TexDataFix(u8, 1),
    uvs: luca.UVMap,
    comptime bits: u8,
    linear: bool,
) luca.ShaderMonoInput {
    const samp_cfg = luca.TexSampConfig{
        .sample = if (linear) .linear else .cubic_catmull_rom,
        .mode = if (linear) .direct else .lut_lerp,
    };
    const input = luca.TexInput(luca.TexDataFix(u8, 1)){
        .uvs = .{ .nodal = uvs.array },
        .tex = texture,
        .samp_cfg = samp_cfg,
        .output_gain = luca.imageops.getScaleMax(bits),
        .scaling = .auto,
    };
    return .{ .tex_u8 = input };
}

fn textureShaderRGB(
    texture: luca.TexDataFix(u8, 3),
    uvs: luca.UVMap,
    comptime bits: u8,
    linear: bool,
) luca.PipeSourceInput {
    const samp_cfg = luca.TexSampConfig{
        .sample = if (linear) .linear else .cubic_catmull_rom,
        .mode = if (linear) .direct else .lut_lerp,
    };
    const input = luca.TexInput(luca.TexDataFix(u8, 3)){
        .uvs = .{ .nodal = uvs.array },
        .tex = texture,
        .samp_cfg = samp_cfg,
        .output_gain = luca.imageops.getScaleMax(bits),
        .scaling = .auto,
    };
    return .{ .tex_rgb_u8 = input };
}

fn loadZooMesh(
    comptime T: type,
    comptime C: usize,
    comptime bits: u8,
    allocator: std.mem.Allocator,
    io: std.Io,
    case: Case,
    case_index: usize,
    texture: luca.TexDataFix(T, C),
) !MeshInput {
    const dir = try std.fmt.allocPrint(
        allocator,
        "data/shapes/{s}/{s}/",
        .{ case.shape, case.elem },
    );
    const temp_files = &[_][]const u8{
        try std.fmt.allocPrint(allocator, "{s}temperature.csv", .{dir}),
    };
    const disp_files = &[_][]const u8{
        try std.fmt.allocPrint(allocator, "{s}disp_x.csv", .{dir}),
        try std.fmt.allocPrint(allocator, "{s}disp_y.csv", .{dir}),
        try std.fmt.allocPrint(allocator, "{s}disp_z.csv", .{dir}),
    };
    const sim = try luca.meshio.loadSimData(
        allocator,
        io,
        try std.fmt.allocPrint(allocator, "{s}coords.csv", .{dir}),
        try std.fmt.allocPrint(allocator, "{s}connect.csv", .{dir}),
        temp_files,
        disp_files,
    );
    const uvs = try luca.uvio.loadUVMap(
        allocator,
        io,
        try std.fmt.allocPrint(allocator, "{s}uvs.csv", .{dir}),
    );
    const raw_temp = sim.field orelse return error.MissingTemperature;
    const raw_disp = sim.disp orelse return error.MissingDisplacement;

    const temp = try sliceFieldToTwoFrames(allocator, raw_temp);
    const disp = try sliceFieldToTwoFrames(allocator, raw_disp);

    const normal_input: luca.NormalInput = switch (case_index % 3) {
        0 => .none,
        1 => .exact,
        else => .{ .avg = null },
    };

    const shaders: luca.MeshShaderSetInput = if (C == 3) blk: {
        const pipe_source: luca.PipeSourceInput = switch (case_index) {
            0, 2 => textureShaderRGB(
                texture,
                uvs,
                bits,
                case_index != 0,
            ),
            1 => .{ .nodal = .{
                .field = try buildRgbFieldTwoFrames(allocator, temp, disp),
                .output_gain = luca.imageops.getScaleMax(bits),
                .scaling = .auto,
                .scale_over = .over_frames,
            } },
            5 => blk_elem: {
                const rgb_nodal = try buildRgbFieldTwoFrames(allocator, temp, disp);
                const rgb_elem = try buildElemFieldFromNodal(
                    allocator,
                    &sim.connect,
                    &rgb_nodal,
                );
                break :blk_elem .{ .elem = .{
                    .field = rgb_elem,
                    .output_gain = luca.imageops.getScaleMax(bits),
                    .scaling = .auto,
                    .scale_over = .within_frames,
                } };
            },
            3, 4 => blk_fn: {
                const params = if (case_index == 3)
                    luca.FuncShaderParams{
                        .coord_scale = .{ 1000.0, 1000.0 },
                        .settings = .{ .checker = .{} },
                    }
                else
                    luca.FuncShaderParams{
                        .coord_scale = .{ 1.0, 1.0 },
                        .settings = .{ .eggbox = .{
                            .pitch = .{ 0.005, 0.005 },
                        } },
                    };
                const input = luca.FuncInput{
                    .coord_mode = if (case_index == 3)
                        .world_reference
                    else
                        .world_deformed,
                    .builtin = if (case_index == 3) .checker else .eggbox,
                    .params = params,
                    .output_gain = luca.imageops.getScaleMax(bits),
                    .scaling = .auto,
                };
                break :blk_fn .{ .func_rgb = input };
            },
            else => unreachable,
        };
        const stages = try allocator.alloc(luca.ShaderPipeStageInput, 1);
        stages[0] = luca.shaderops.stageSource(pipe_source);
        break :blk .{
            .rgb_pipe = .{
                .stages = stages,
                .resolver = .{ .identity = luca.shaderpipe.identity_channels_3[0..3] },
            },
        };
    } else blk: {
        const mono_shader: luca.ShaderMonoInput = switch (case_index) {
            0, 2 => textureShaderMono(
                texture,
                uvs,
                bits,
                case_index != 0,
            ),
            1 => .{ .nodal = .{
                .field = temp,
                .output_gain = luca.imageops.getScaleMax(bits),
                .scaling = .auto,
                .scale_over = .over_frames,
            } },
            5 => .{ .elem = .{
                .field = try buildElemFieldFromNodal(allocator, &sim.connect, &temp),
                .output_gain = luca.imageops.getScaleMax(bits),
                .scaling = .auto,
                .scale_over = .within_frames,
            } },
            3, 4 => blk_fn: {
                const params = if (case_index == 3)
                    luca.FuncShaderParams{
                        .coord_scale = .{ 1000.0, 1000.0 },
                        .settings = .{ .checker = .{} },
                    }
                else
                    luca.FuncShaderParams{
                        .coord_scale = .{ 1.0, 1.0 },
                        .settings = .{ .eggbox = .{
                            .pitch = .{ 0.005, 0.005 },
                        } },
                    };
                const input = luca.FuncInput{
                    .coord_mode = if (case_index == 3)
                        .world_reference
                    else
                        .world_deformed,
                    .builtin = if (case_index == 3) .checker else .eggbox,
                    .params = params,
                    .output_gain = luca.imageops.getScaleMax(bits),
                    .scaling = .auto,
                };
                break :blk_fn .{ .func = input };
            },
            else => unreachable,
        };
        break :blk .{ .mono_direct = mono_shader };
    };

    return .{
        .mesh_type = case.mesh_type,
        .normals = normal_input,
        .coords = sim.coords,
        .connect = sim.connect,
        .disp = if (case_index % 2 == 1) disp else null,
        .shaders = shaders,
    };
}

pub fn buildZooScene(
    comptime T: type,
    comptime C: usize,
    comptime bits: u8,
    allocator: std.mem.Allocator,
    io: std.Io,
    texture: luca.TexDataFix(T, C),
) ![]MeshInput {
    var meshes = std.ArrayList(MeshInput).empty;
    var groups = std.ArrayList(luca.sceneops.MeshGroup).empty;
    for (cases, 0..) |case, index| {
        try meshes.append(
            allocator,
            try loadZooMesh(T, C, bits, allocator, io, case, index, texture),
        );
        try groups.append(allocator, luca.sceneops.meshGroupSingle(index));
    }
    const plate = &meshes.items[5];
    for (0..plate.coords.mat.rows_num) |node| {
        const xx = plate.coords.mat.get(node, 0);
        const yy = plate.coords.mat.get(node, 1);
        plate.coords.mat.set(node, 0, -yy);
        plate.coords.mat.set(node, 1, xx);
    }
    for (groups.items, mesh_centers) |group, center| {
        luca.sceneops.centerMeshGroupAt(meshes.items, group, center);
    }
    return try meshes.toOwnedSlice(allocator);
}

fn makeZooCamera(
    meshes: []MeshInput,
    pixels_num: [2]u32,
    rot: luca.Rotation,
    sub_sample: u32,
    distort: luca.DistortParams,
    psf: luca.PointSpreadFunc,
) luca.CameraInput {
    const target = luca.sceneops.boundsCenterOverMeshes(meshes);
    return .{
        .pixels_num = pixels_num,
        .pixels_size = pixel_size_zoo,
        .pos_world = luca.cameraframeops.posFillFrameFromRotOverMeshesAndTarg(
            meshes,
            target,
            pixels_num,
            pixel_size_zoo,
            focal_length_zoo,
            rot,
            1.1,
        ),
        .rot_world = rot,
        .roi_cent_world = target,
        .focal_length = focal_length_zoo,
        .sub_sample = sub_sample,
        .distort = distort,
        .psf = psf,
    };
}

pub fn buildAllZooCameras(meshes: []MeshInput) [6]luca.CameraInput {
    const deg = std.math.degreesToRadians;
    const brown: luca.DistortParams = .{ .brown_con = .{
        .k1 = -0.12,
        .k2 = 0.035,
        .p1 = 0.0002,
        .p2 = -0.0001,
    } };
    const gaussian: luca.PointSpreadFunc = .{ .gaussian = .{
        .sigma_px = 0.65,
        .supp_rad_px = 2.0,
    } };

    return .{
        // Cam 0: Face On
        makeZooCamera(
            meshes,
            .{ 400, 250 },
            luca.Rotation.init(0, 0, 0),
            1,
            .none,
            .{ .pixel_box = .{} },
        ),
        // Cam 1: Perspective Tilt + Brown Distortion
        makeZooCamera(
            meshes,
            .{ 400, 250 },
            luca.Rotation.init(0, deg(25.0), 0),
            2,
            brown,
            .{ .pixel_box = .{} },
        ),
        // Cam 2: Off-axis Tilt + Gaussian PSF (Portrait)
        makeZooCamera(
            meshes,
            .{ 250, 400 },
            luca.Rotation.init(0, deg(-28.0), 0),
            2,
            .none,
            gaussian,
        ),
        // Cam 3: Steep Angle + Brown + Gaussian PSF
        makeZooCamera(
            meshes,
            .{ 400, 250 },
            luca.Rotation.init(deg(90.0), deg(25.0), 0),
            2,
            brown,
            gaussian,
        ),
        // Cam 4: Multi-Axis Compound Rotation + Anisotropic Gaussian PSF
        makeZooCamera(
            meshes,
            .{ 400, 250 },
            luca.Rotation.init(deg(18.0), deg(38.0), deg(26.0)),
            2,
            .none,
            .{ .anisotropic_gaussian = .{
                .sigma_x_px = 0.55,
                .sigma_y_px = 0.9,
                .theta_rad = deg(25.0),
                .supp_rad_px = 2.5,
            } },
        ),
        // Cam 5: Reverse Pitch & Yaw + Brown Distortion
        makeZooCamera(
            meshes,
            .{ 400, 250 },
            luca.Rotation.init(deg(-90.0), deg(-20.0), deg(5.0)),
            2,
            brown,
            .{ .pixel_box = .{} },
        ),
    };
}

pub fn generateZooMonoGold(
    allocator: std.mem.Allocator,
    io: std.Io,
    texture_grey: luca.TexDataFix(u8, 1),
    gold_dir_root: []const u8,
    config: rastcfg.RasterConfig,
) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();

    const meshes = try buildZooScene(u8, 1, 8, aa, io, texture_grey);
    var cameras = buildAllZooCameras(meshes);
    for (&cameras) |*cam| {
        cam.background_value = 127.5;
        cam.output_files = tcfg.GOLD_OUTPUT_FILES;
    }

    const gold_dir = try std.fmt.allocPrint(
        aa,
        "{s}/featurezoo_mono",
        .{gold_dir_root},
    );

    var out_dir = try orch.openDirEnsured(io, gold_dir);
    out_dir.close(io);

    var run_config = config;
    run_config.save_strategy = .disk;

    const result = try riley.raster(
        aa,
        io,
        &cameras,
        meshes,
        run_config,
        gold_dir,
    );

    if (result) |images| {
        aa.free(images.slice);
        var images_mut = images;
        images_mut.deinit(aa);
    }
}

pub fn generateZooRgbGold(
    allocator: std.mem.Allocator,
    io: std.Io,
    texture_rgb: luca.TexDataFix(u8, 3),
    gold_dir_root: []const u8,
    config: rastcfg.RasterConfig,
) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();

    const meshes = try buildZooScene(u8, 3, 8, aa, io, texture_rgb);
    const all_cameras = buildAllZooCameras(meshes);
    var rgb_cameras = [_]CameraInput{ all_cameras[0], all_cameras[1] };
    for (&rgb_cameras) |*camera_input| {
        camera_input.render_format = .rgb;
        camera_input.background_value = 127.5;
    }

    const gold_dir = try std.fmt.allocPrint(
        aa,
        "{s}/featurezoo_rgb",
        .{gold_dir_root},
    );

    var out_dir = try orch.openDirEnsured(io, gold_dir);
    out_dir.close(io);

    var run_config = config;
    run_config.save_strategy = .both;

    const result = try riley.raster(
        aa,
        io,
        &rgb_cameras,
        meshes,
        run_config,
        gold_dir,
    );

    var images = result orelse return error.NoResult;
    defer aa.free(images.slice);
    defer images.deinit(aa);
    try tests.savePlanarRgbGold(aa, io, gold_dir, &images);
}

pub fn generateAllFeatureZooCases(
    allocator: std.mem.Allocator,
    io: std.Io,
    texture_grey: luca.TexDataFix(u8, 1),
    texture_rgb: luca.TexDataFix(u8, 3),
    gold_dir_root: []const u8,
    config: rastcfg.RasterConfig,
) !void {
    try generateZooMonoGold(allocator, io, texture_grey, gold_dir_root, config);
    try generateZooRgbGold(allocator, io, texture_rgb, gold_dir_root, config);
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const aa = arena.allocator();

    const texture_grey = try luca.imageio.loadImage(
        u8,
        1,
        aa,
        io,
        "texture/speck128_mono_u8.bmp",
        .bmp,
    );
    const texture_rgb = try luca.imageio.loadImage(
        u8,
        3,
        aa,
        io,
        "texture/speck128_rgb_u8.bmp",
        .bmp,
    );

    var config = tcfg.getRasterConfig(.gold_gen);
    config.save_strategy = .disk;

    std.debug.print("Generating Basic Suite: featurezoo cases...\n", .{});
    try generateAllFeatureZooCases(
        aa,
        io,
        texture_grey,
        texture_rgb,
        policy.goldRoot(.basic),
        config,
    );
    std.debug.print("Done featurezoo.\n", .{});
}

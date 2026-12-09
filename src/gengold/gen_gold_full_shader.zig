// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const shaderfunc = @import("../riley/zig/shaderfunc.zig");
const meshtypes = @import("../riley/zig/meshtypes.zig");
const shadertypes = @import("../riley/zig/shadertypes.zig");
const cameratypes = @import("../riley/zig/cameratypes.zig");
const std = @import("std");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const camera = @import("../riley/zig/cameraprojops.zig");
const fullcase_shader = @import("../tests/fullcase_shader.zig");
const fullfixtures = @import("../dev_support/fullfixtures.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const iio = @import("../riley/zig/imageio.zig");
const mo = @import("../riley/zig/meshpipeline.zig");
const orch = @import("../dev_support/orchestration.zig");
const policy = @import("../dev_support/testpolicy.zig");
const rastcfg = @import("../riley/zig/rasterconfig.zig");
const riley = @import("../riley/zig/riley.zig");
const shaderops = @import("../riley/zig/shaderops.zig");
const normals = @import("../riley/zig/normals.zig");
const tcfg = @import("../dev_support/testconfig.zig");
const tests = @import("../dev_support/tests.zig");

const F = buildconfig.F;
const CameraInput = cameratypes.CameraInput;
const MeshInput = meshtypes.MeshInput;

pub const FullNodalCase = fullcase_shader.FullNodalCase;
pub const FullTexCase = fullcase_shader.FullTexCase;
pub const FullFuncCase = fullcase_shader.FullFuncCase;
pub const FullShaderCase = fullcase_shader.FullShaderCase;

pub fn generateFullShaderCase(
    allocator: std.mem.Allocator,
    io: std.Io,
    mesh_type: gk.MeshType,
    prep: *const fullfixtures.Scene0Prepared,
    textures: *const fullfixtures.FullTextures,
    case: FullShaderCase,
    gold_dir_root: []const u8,
    config: rastcfg.RasterConfig,
) !void {
    const case_name = try case.formatDirName(allocator, mesh_type);
    defer allocator.free(case_name);

    const out_dir_path = try std.fmt.allocPrint(
        allocator,
        "{s}/{s}",
        .{ gold_dir_root, case_name },
    );
    defer allocator.free(out_dir_path);

    var out_dir = try orch.openDirEnsured(io, out_dir_path);
    out_dir.close(io);

    const meshes = try fullcase_shader.buildShaderCaseMeshes(
        allocator,
        mesh_type,
        prep,
        textures,
        case,
    );
    defer if (case.isRgb()) {
        allocator.free(meshes[0].shaders.rgb_pipe.?.stages);
        allocator.free(meshes[1].shaders.rgb_pipe.?.stages);
    };
    var selected_camera = prep.camera_input;
    selected_camera.render_format = if (case.isRgb()) .rgb else .mono;
    selected_camera.output_files = if (case.isRgb()) &.{tcfg.GOLD_BMP} else tcfg.GOLD_OUTPUT_FILES;
    var run_config = config;
    run_config.save_strategy = if (case.isRgb()) .both else .disk;

    const images = try riley.raster(
        allocator,
        io,
        &[_]CameraInput{selected_camera},
        &meshes,
        run_config,
        out_dir_path,
    );

    if (case.isRgb()) {
        var img = images orelse return error.NoResult;
        defer allocator.free(img.slice);
        defer img.deinit(allocator);
        try tests.savePlanarRgbGold(allocator, io, out_dir_path, &img);
    }
}

pub fn generateAllFullShaderCases(
    allocator: std.mem.Allocator,
    io: std.Io,
    gold_dir_root: []const u8,
    config: rastcfg.RasterConfig,
) !void {
    var textures = try fullfixtures.FullTextures.init(allocator, io);
    defer textures.deinit(allocator);

    const mesh_types = [_]gk.MeshType{
        .tri3,
        .tri6,
        .quad4,
        .quad8,
        .quad9,
    };
    const normal_types = [_]normals.NormalType{
        .none,
        .avg,
        .exact,
    };
    const bool_values = [_]bool{ false, true };
    const builtins = [_]shaderfunc.FuncShaderBuiltin{
        .constant,
        .linear,
        .quadratic,
        .sinusoidal,
        .sinusoidal_approx,
        .checker,
        .checker_smooth,
        .lambertian_normal_z,
        .eggbox,
    };
    const coord_modes = [_]shaderfunc.FuncCoordMode{
        .para,
        .uv,
        .world_reference,
        .world_deformed,
    };
    const dtypes = [_]@FieldType(FullTexCase, "dtype"){
        .u8,
        .u16,
        .f64,
    };

    for (mesh_types) |mesh_type| {
        var prep = try fullfixtures.prepareScene0(allocator, io, mesh_type);
        defer prep.deinit(allocator);

        // 1. Nodal cases (18 per mesh)
        for (bool_values) |is_rgb| {
            for (normal_types) |norm| {
                // Scalenone
                try generateFullShaderCase(
                    allocator,
                    io,
                    mesh_type,
                    &prep,
                    &textures,
                    .{
                        .nodal = .{
                            .is_rgb = is_rgb,
                            .scaling = .none,
                            .scale_over = .over_frames,
                            .normal_type = norm,
                        },
                    },
                    gold_dir_root,
                    config,
                );
                // Scalewithin
                try generateFullShaderCase(
                    allocator,
                    io,
                    mesh_type,
                    &prep,
                    &textures,
                    .{
                        .nodal = .{
                            .is_rgb = is_rgb,
                            .scaling = .auto,
                            .scale_over = .within_frames,
                            .normal_type = norm,
                        },
                    },
                    gold_dir_root,
                    config,
                );
                // Scaleover
                try generateFullShaderCase(
                    allocator,
                    io,
                    mesh_type,
                    &prep,
                    &textures,
                    .{
                        .nodal = .{
                            .is_rgb = is_rgb,
                            .scaling = .auto,
                            .scale_over = .over_frames,
                            .normal_type = norm,
                        },
                    },
                    gold_dir_root,
                    config,
                );
            }
        }

        // 2. Texture cases (18 per mesh)
        for (bool_values) |is_rgb| {
            for (dtypes) |dtype| {
                for (normal_types) |norm| {
                    try generateFullShaderCase(
                        allocator,
                        io,
                        mesh_type,
                        &prep,
                        &textures,
                        .{
                            .tex = .{
                                .is_rgb = is_rgb,
                                .dtype = dtype,
                                .normal_type = norm,
                            },
                        },
                        gold_dir_root,
                        config,
                    );
                }
            }
        }

        // 3. Function cases (216 per mesh)
        for (bool_values) |is_rgb| {
            for (builtins) |builtin| {
                for (coord_modes) |coord| {
                    for (normal_types) |norm| {
                        try generateFullShaderCase(
                            allocator,
                            io,
                            mesh_type,
                            &prep,
                            &textures,
                            .{
                                .func = .{
                                    .is_rgb = is_rgb,
                                    .builtin = builtin,
                                    .coord = coord,
                                    .normal_type = norm,
                                },
                            },
                            gold_dir_root,
                            config,
                        );
                    }
                }
            }
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const allocator = arena.allocator();

    var config = tcfg.getRasterConfig(.gold_gen);
    config.save_strategy = .disk;

    const gold_dir_root = policy.goldRoot(.full_shader);
    std.debug.print(
        "Generating Full Suite: shader cases in {s}...\n",
        .{gold_dir_root},
    );
    try generateAllFullShaderCases(
        allocator,
        io,
        gold_dir_root,
        config,
    );
    std.debug.print("Done full shader cases.\n", .{});
}

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const cameratypes = @import("riley/zig/cameratypes.zig");
const meshtypes = @import("riley/zig/meshtypes.zig");
const std = @import("std");
const riley = @import("riley/zig/riley.zig");
const cam = @import("riley/zig/cameraprojops.zig");
const gk = @import("riley/zig/geometrykernels.zig");
const meshio = @import("riley/zig/meshio.zig");
const meshpipe = @import("riley/zig/meshpipeline.zig");
const rastcfg = @import("riley/zig/rasterconfig.zig");
const frontend = @import("riley/zig/rasterfrontend.zig");
const report = @import("riley/zig/report.zig");
const orch = @import("dev_support/orchestration.zig");
const Rotation = @import("riley/zig/rotation.zig").Rotation;
const F = @import("riley/zig/buildconfig.zig").F;
const Timestamp = std.Io.Clock.Timestamp;

const shadertypes = @import("riley/zig/shadertypes.zig");
const texturetypes = @import("riley/zig/texturetypes.zig");
const fieldtypes = @import("riley/zig/fieldtypes.zig");
const ndarray = @import("riley/zig/ndarray.zig");

const SceneKind = enum { multi_root, one_root, sphere200, sphere2000 };
const ElementMix = enum { mixed, quad4, tri6, quad8, quad9 };
const ShaderCase = enum { checker, nodal, texture, pipe };

const BenchArgs = struct {
    out_dir: []const u8 = "out/bench_stats_multiroot",
    elements_per_type: usize = 24,
    element_mix: ElementMix = .mixed,
    width: u32 = 512,
    height: u32 = 512,
    runs: usize = 5,
    warmup: usize = 1,
    threads: u16 = 1,
    sub_sample: u32 = 4,
    scene: SceneKind = .multi_root,
    shader: ShaderCase = .checker,
    flat_scale: F = 1,
    mode: rastcfg.SolverMode = .multiroot_robust,
    hull_mode: rastcfg.MultirootHullMode = .four_children,
    patch_certificate: rastcfg.MultirootPatchCertificate = .bernstein_solzhu,
    seed_order: rastcfg.MultirootSeedOrder = .fixed,
    seed_bank: ?rastcfg.MultirootSeedBank = null,
    seed_contraction: F = (rastcfg.SolverTuningMultiroot{}).seed_contraction,
    save_image: bool = false,
    one_root_edge_mode: rastcfg.EdgeFunMode = .on_the_fly,
    multi_root_edge_mode: rastcfg.EdgeFunMode = (rastcfg.SolverTuningMultiroot{}).edge_fun_mode,
    buffer_mode: rastcfg.BufferMode = .tile_local,
};

fn argSlice(arg: anytype) []const u8 {
    return switch (@typeInfo(@TypeOf(arg))) {
        .pointer => |info| switch (info.size) {
            .slice => arg,
            else => std.mem.span(arg),
        },
        .array => arg[0..],
        else => @compileError("unsupported argument representation"),
    };
}

fn parseArgs(args: anytype) !BenchArgs {
    var result = BenchArgs{};
    var ii: usize = 1;
    while (ii < args.len) : (ii += 2) {
        if (ii + 1 >= args.len) return error.MissingArgumentValue;
        const key = argSlice(args[ii]);
        const value = argSlice(args[ii + 1]);
        if (std.mem.eql(u8, key, "--out-dir")) {
            result.out_dir = value;
        } else if (std.mem.eql(u8, key, "--elements-per-type")) {
            result.elements_per_type = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "--element-type")) {
            result.element_mix = std.meta.stringToEnum(ElementMix, value) orelse
                return error.InvalidElementType;
        } else if (std.mem.eql(u8, key, "--width")) {
            result.width = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, key, "--height")) {
            result.height = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, key, "--runs")) {
            result.runs = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "--warmup")) {
            result.warmup = try std.fmt.parseInt(usize, value, 10);
        } else if (std.mem.eql(u8, key, "--threads")) {
            result.threads = try std.fmt.parseInt(u16, value, 10);
        } else if (std.mem.eql(u8, key, "--sub-sample")) {
            result.sub_sample = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, key, "--scene")) {
            result.scene = std.meta.stringToEnum(SceneKind, value) orelse
                return error.InvalidScene;
        } else if (std.mem.eql(u8, key, "--shader")) {
            result.shader = std.meta.stringToEnum(ShaderCase, value) orelse
                return error.InvalidShader;
        } else if (std.mem.eql(u8, key, "--flat-scale")) {
            result.flat_scale = try std.fmt.parseFloat(F, value);
        } else if (std.mem.eql(u8, key, "--hull-mode")) {
            result.hull_mode = std.meta.stringToEnum(rastcfg.MultirootHullMode, value) orelse
                return error.InvalidHullMode;
        } else if (std.mem.eql(u8, key, "--patch-certificate")) {
            result.patch_certificate = std.meta.stringToEnum(rastcfg.MultirootPatchCertificate, value) orelse
                return error.InvalidPatchCertificate;
        } else if (std.mem.eql(u8, key, "--seed-order")) {
            result.seed_order = std.meta.stringToEnum(rastcfg.MultirootSeedOrder, value) orelse
                return error.InvalidSeedOrder;
        } else if (std.mem.eql(u8, key, "--seed-bank")) {
            result.seed_bank = std.meta.stringToEnum(rastcfg.MultirootSeedBank, value) orelse
                return error.InvalidSeedBank;
        } else if (std.mem.eql(u8, key, "--seed-contraction")) {
            result.seed_contraction = try std.fmt.parseFloat(F, value);
        } else if (std.mem.eql(u8, key, "--save-image")) {
            result.save_image = try parseBool(value);
        } else if (std.mem.eql(u8, key, "--mode")) {
            result.mode = std.meta.stringToEnum(
                rastcfg.SolverMode,
                value,
            ) orelse return error.InvalidMode;
        } else if (std.mem.eql(u8, key, "--one-root-edge-mode")) {
            result.one_root_edge_mode = std.meta.stringToEnum(
                rastcfg.EdgeFunMode,
                value,
            ) orelse return error.InvalidMode;
        } else if (std.mem.eql(u8, key, "--multi-root-edge-mode")) {
            result.multi_root_edge_mode = std.meta.stringToEnum(
                rastcfg.EdgeFunMode,
                value,
            ) orelse return error.InvalidMode;
        } else if (std.mem.eql(u8, key, "--buffer-mode")) {
            result.buffer_mode = std.meta.stringToEnum(
                rastcfg.BufferMode,
                value,
            ) orelse return error.InvalidMode;
        } else {
            return error.UnknownArgument;
        }
    }
    if (result.elements_per_type == 0 or result.width == 0 or
        result.height == 0 or result.runs == 0 or result.threads == 0 or
        result.sub_sample == 0 or !std.math.isFinite(result.flat_scale) or
        result.flat_scale <= 0)
    {
        return error.InvalidBenchmarkSize;
    }
    return result;
}

fn parseBool(value: []const u8) !bool {
    if (std.mem.eql(u8, value, "on") or
        std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "off") or
        std.mem.eql(u8, value, "false")) return false;
    return error.InvalidBoolean;
}

fn fillClipCoords(
    comptime N: usize,
    element_idx: usize,
    group_idx: usize,
    args: BenchArgs,
    output: *[N][3]F,
) void {
    const parents = comptime gk.parentNodeCoords(N);
    const global_idx = group_idx * args.elements_per_type + element_idx;
    const theta_centers = [_]F{ -1, -0.7, 0.7, 1 };
    const secondary_values = [_]F{ -0.55, 0, 0.55 };
    const rolls = [_]F{
        0, std.math.pi / 4.0, std.math.pi / 2.0, 3 * std.math.pi / 4.0,
    };
    const theta_center = theta_centers[element_idx % theta_centers.len];
    const secondary = secondary_values[
        (element_idx / theta_centers.len) % secondary_values.len
    ];
    const roll = if (args.scene == .one_root)
        2 * std.math.pi * @as(F, @floatFromInt(
            (global_idx *% 37) % 101,
        )) / 101
    else
        rolls[(element_idx / 3) % rolls.len];
    const c = @cos(roll);
    const s = @sin(roll);
    const ct = @cos(secondary);
    const st = @sin(secondary);
    const span: F = if (N == 6) 1.2 else 0.6;
    const curved_kind = if (N == 4)
        @as(usize, 2)
    else if (N == 8)
        element_idx % 3
    else
        element_idx % 2;
    const total_elems = if (args.element_mix == .mixed) 4 * args.elements_per_type else args.elements_per_type;
    const aspect = @as(F, @floatFromInt(args.width)) /
        @as(F, @floatFromInt(args.height));
    const cells_x: usize = @intFromFloat(@ceil(@sqrt(
        @as(F, @floatFromInt(total_elems)) * aspect,
    )));
    const cells_y = std.math.divCeil(usize, total_elems, cells_x) catch
        unreachable;
    const cell_width = @as(F, @floatFromInt(args.width)) /
        @as(F, @floatFromInt(cells_x));
    const cell_height = @as(F, @floatFromInt(args.height)) /
        @as(F, @floatFromInt(cells_y));
    const cell_size = @min(cell_width, cell_height);
    const jitter_x = if (args.scene == .one_root)
        0.2 * cell_width * (@as(F, @floatFromInt(
            (global_idx *% 43) % 103,
        )) / 102 - 0.5)
    else
        0;
    const jitter_y = if (args.scene == .one_root)
        0.2 * cell_height * (@as(F, @floatFromInt(
            (global_idx *% 61) % 107,
        )) / 106 - 0.5)
    else
        0;
    const shift_x = (@as(F, @floatFromInt(global_idx % cells_x)) + 0.5) *
        cell_width - 0.5 * @as(F, @floatFromInt(args.width)) + jitter_x;
    const shift_y = (@as(F, @floatFromInt(global_idx / cells_x)) + 0.5) *
        cell_height - 0.5 * @as(F, @floatFromInt(args.height)) + jitter_y;
    for (parents, 0..) |parent, nn| {
        const u = if (N == 6) parent[0] - 1.0 / 3.0 else parent[0];
        const v = if (N == 6) parent[1] - 1.0 / 3.0 else parent[1];
        var px: F = undefined;
        var py: F = undefined;
        var z: F = undefined;
        if (args.scene == .one_root) {
            const size = 0.25 * cell_size * args.flat_scale;
            px = size * (c * u - s * v);
            py = -size * (s * u + c * v);
            z = 2.2;
        } else if (curved_kind < 2) {
            const theta = theta_center + span * u;
            const local_x = @sin(theta);
            const local_y: F = if (curved_kind == 1)
                @sin(secondary - span * v)
            else
                -0.45 * v * ct + @cos(theta) * st;
            const local_z: F = if (curved_kind == 1)
                -@cos(theta) * @cos(secondary - span * v)
            else
                -0.45 * v * st - @cos(theta) * ct;
            const sphere_x = if (curved_kind == 1)
                local_x * @cos(secondary - span * v)
            else
                local_x;
            px = 30 * (c * sphere_x - s * local_y);
            py = 30 * (s * sphere_x + c * local_y);
            z = 2.2 + local_z;
        } else if (N == 4) {
            const ridge: F = if (element_idx % 2 == 0) -0.5 else 0.5;
            const x = 20 * u * (v - ridge);
            const y = -20 * v;
            px = c * x - s * y;
            py = s * x + c * y;
            z = 1 + 0.1 * u;
        } else {
            const ridge: F = if (element_idx % 2 == 0) -0.5 else 0;
            const x = 20 * (u - ridge) * (u - ridge) +
                30 * v * (u * u - 1);
            const y = -20 * v;
            px = c * x - s * y;
            py = s * x + c * y;
            z = 1 + 0.2 * u;
        }
        const footprint_scale = cell_size / 80;
        output[nn] = .{
            px * (if (args.scene == .one_root) 1 else footprint_scale) +
                shift_x * z,
            py * (if (args.scene == .one_root) 1 else footprint_scale) +
                shift_y * z,
            z,
        };
    }
}

fn makeMesh(
    comptime N: usize,
    outer_alloc: std.mem.Allocator,
    mesh_type: gk.MeshType,
    group_idx: usize,
    args: BenchArgs,
) !meshtypes.MeshInput {
    const coord_values = try outer_alloc.alloc(F, args.elements_per_type * N * 3);
    const connect_values = try outer_alloc.alloc(
        usize,
        args.elements_per_type * N,
    );
    for (0..args.elements_per_type) |ee| {
        var clip: [N][3]F = undefined;
        fillClipCoords(N, ee, group_idx, args, &clip);
        if (args.scene == .one_root) {
            var coords: frontend.ElemCoords(N) = undefined;
            for (clip, 0..) |node, nn| {
                coords.x[nn], coords.y[nn], coords.z[nn] = node;
            }
            if (frontend.classifyHighOrdFacing(N, coords) != .one_root) {
                return error.BaselineNotOneRoot;
            }
        }
        for (0..N) |nn| {
            const node_idx = ee * N + nn;
            coord_values[3 * node_idx] = clip[nn][0];
            coord_values[3 * node_idx + 1] = -clip[nn][1];
            coord_values[3 * node_idx + 2] = -clip[nn][2];
            connect_values[node_idx] = node_idx;
        }
    }
    var shaders: shadertypes.MeshShaderSetInput = .{};
    if (args.shader == .checker) {
        shaders.mono_direct = .{ .func = checker };
    } else {
        const nodes_num = args.elements_per_type * N;
        const nodal_field = try fieldtypes.Field.initAlloc(outer_alloc, 1, nodes_num, 1);
        const uvs = try ndarray.NDArray(F).initFlat(outer_alloc, &.{ nodes_num, 2 });
        const parents = comptime gk.parentNodeCoords(N);
        for (0..args.elements_per_type) |ee| {
            for (parents, 0..) |parent, nn| {
                const index = ee * N + nn;
                const u = if (N == 6) parent[0] else 0.5 * (parent[0] + 1);
                const v = if (N == 6) parent[1] else 0.5 * (parent[1] + 1);
                uvs.slice[index * 2] = u;
                uvs.slice[index * 2 + 1] = v;
                nodal_field.array_mem[index] = 0.1 + 0.35 * u + 0.45 * v;
            }
        }
        const nodal = shadertypes.NodalInput{ .field = nodal_field, .scaling = .none };
        if (args.shader == .nodal) {
            shaders.mono_direct = .{ .nodal = nodal };
        } else {
            var texture = try texturetypes.TexDataFix(u8, 1).init(outer_alloc, 256, 256);
            for (0..256) |row| {
                for (0..256) |col| {
                    const value = (row *% 73 +% col *% 151 +% ((row *% col) ^ 173)) % 256;
                    texture.setVal(0, row, col, @intCast(value));
                }
            }
            const texture_input = shadertypes.TexInput(texturetypes.TexDataFix(u8, 1)){
                .tex = texture,
                .uvs = uvs,
                .samp_cfg = .{ .sample = .cubic_catmull_rom, .mode = .direct },
                .scaling = .none,
                .output_gain = 1.0 / 255.0,
            };
            if (args.shader == .texture) {
                shaders.mono_direct = .{ .tex_u8 = texture_input };
            } else {
                const stages = try outer_alloc.alloc(shadertypes.ShaderPipeStageInput, 5);
                stages[0] = .{ .shader = .{
                    .shader = .{ .tex_u8 = texture_input },
                    .register_dest = .{ .kind = .channel, .index = 0 },
                } };
                stages[1] = .{ .shader = .{
                    .shader = .{ .func = checker },
                    .register_dest = .{ .kind = .field, .index = 0 },
                } };
                stages[2] = .{ .shader = .{
                    .shader = .{ .nodal = nodal },
                    .register_dest = .{ .kind = .field, .index = 1 },
                } };
                stages[3] = .{ .blend = .{
                    .a = .{ .kind = .channel, .index = 0 },
                    .b = .{ .kind = .field, .index = 0 },
                    .register_dest = .{ .kind = .channel, .index = 1 },
                    .alpha = .{ .fixed = 0.35 },
                } };
                stages[4] = .{ .affine_map = .{
                    .register_source = .{ .kind = .field, .index = 1 },
                    .register_dest = .{ .kind = .parameter, .index = 0 },
                    .gain = 0.2,
                    .offset = 0.8,
                } };
                const sources = try outer_alloc.alloc(@import("riley/zig/shaderpipe.zig").Register, 1);
                sources[0] = .{ .kind = .channel, .index = 1 };
                shaders.mono_pipe = .{
                    .stages = stages,
                    .resolver = .{ .modulate = .{
                        .register_sources = sources,
                        .factor = .{ .kind = .parameter, .index = 0 },
                    } },
                };
            }
        }
    }
    return .{
        .mesh_type = mesh_type,
        .coords = meshtypes.Coords.init(coord_values, args.elements_per_type * N),
        .connect = meshtypes.Connect.init(connect_values, args.elements_per_type, N),
        .disp = null,
        .shaders = shaders,
    };
}

const checker: shadertypes.FuncInput = .{
    .coord_mode = .world_reference,
    .builtin = .checker,
    .params = .{
        .coord_scale = .{ 4, 4 },
        .settings = .{ .checker = .{} },
    },
    .scaling = .auto,
};

fn loadSphere(alloc: std.mem.Allocator, io: std.Io, scene: SceneKind, element: ElementMix) !meshtypes.MeshInput {
    const mesh_type: gk.MeshType = switch (element) {
        .tri6 => .tri6,
        .quad8 => .quad8,
        .quad9 => .quad9,
        else => return error.InvalidSphereElementType,
    };
    const directory = try std.fmt.allocPrint(alloc, "data/bench/{s}_{s}", .{ @tagName(element), @tagName(scene) });
    const coords = try std.fs.path.join(alloc, &.{ directory, "coords.csv" });
    const connect = try std.fs.path.join(alloc, &.{ directory, "connect.csv" });
    const data = try meshio.loadSimData(alloc, io, coords, connect, null, null);
    return .{
        .mesh_type = mesh_type,
        .coords = data.coords,
        .connect = data.connect,
        .disp = null,
        .shaders = .{ .mono_direct = .{ .func = checker } },
    };
}

pub fn main(init: std.process.Init) !void {
    const outer_alloc = init.gpa;
    const args = try parseArgs(try init.minimal.args.toSlice(init.arena.allocator()));
    var threaded_io = riley.getThreadedIo(
        outer_alloc,
        init.minimal,
        args.threads,
    );
    defer threaded_io.deinit();
    const io = threaded_io.io();
    var arena = std.heap.ArenaAllocator.init(outer_alloc);
    defer arena.deinit();
    const local_alloc = arena.allocator();

    const all_types = [_]ElementMix{ .quad4, .tri6, .quad8, .quad9 };
    const sphere = args.scene == .sphere200 or args.scene == .sphere2000;
    if (sphere and args.shader != .checker) return error.ExpectedSphereCheckerShader;
    const sphere_element: ElementMix = if (args.element_mix == .mixed) .quad9 else args.element_mix;
    const selected_types: []const ElementMix = if (sphere)
        &.{sphere_element}
    else if (args.element_mix == .mixed)
        &all_types
    else
        &.{args.element_mix};
    var mesh_storage: [all_types.len]meshtypes.MeshInput = undefined;
    const meshes = mesh_storage[0..selected_types.len];
    for (selected_types, meshes, 0..) |element_type, *mesh, group_idx| {
        mesh.* = if (sphere) try loadSphere(local_alloc, io, args.scene, element_type) else switch (element_type) {
            .quad4 => try makeMesh(4, local_alloc, .quad4, group_idx, args),
            .tri6 => try makeMesh(6, local_alloc, .tri6, group_idx, args),
            .quad8 => try makeMesh(8, local_alloc, .quad8, group_idx, args),
            .quad9 => try makeMesh(9, local_alloc, .quad9, group_idx, args),
            .mixed => unreachable,
        };
    }
    // Keep a 1% margin on each side of the shorter sensor dimension.
    const sphere_focal: F = @floatFromInt(@min(args.width, args.height));
    const sphere_depth: F = @sqrt(1.0 + 1.0 / (0.49 * 0.49));
    const camera = cameratypes.CameraInput{
        .pixels_num = .{ args.width, args.height },
        .pixels_size = .{ 1, 1 },
        .pos_world = .{ .vec = .{ 0, 0, if (sphere) 5 + sphere_depth else 0 } },
        .rot_world = Rotation.init(0, 0, 0),
        .roi_cent_world = .{ .vec = .{ 0, 0, if (sphere) 5 else -2.2 } },
        .focal_length = if (sphere) sphere_focal else 1,
        .sub_sample = args.sub_sample,
    };
    const config = rastcfg.RasterConfig{
        .parallel = .{ .threads = args.threads },
        .save_strategy = .none,
        .report_perf = .bench,
        .advanced = .{
            .raster = .{ .buffer_mode = args.buffer_mode },
            .solver = .{
                .mode = args.mode,
                .oneroot = .{ .edge_fun_mode = args.one_root_edge_mode },
                .multiroot = .{
                    .hull_mode = args.hull_mode,
                    .patch_certificate = args.patch_certificate,
                    .seed_bank = args.seed_bank,
                    .seed_order = args.seed_order,
                    .seed_contraction = args.seed_contraction,
                    .edge_fun_mode = args.multi_root_edge_mode,
                },
            },
        },
    };
    var out_dir = try orch.openDirEnsured(io, args.out_dir);
    defer out_dir.close(io);
    var file = try out_dir.createFile(io, "raw_stats_multiroot.csv", .{});
    defer file.close(io);
    var write_buf: [4096]u8 = undefined;
    var buffered = file.writer(io, &write_buf);
    const writer = &buffered.interface;
    try writer.writeAll(
        "scene,shader,flat_scale,mode,buffer_mode,one_root_edge_mode,multi_root_edge_mode," ++
            "run,elements,width,height,sub_sample," ++
            "visible,shaded,solver_calls,solver_iters,solver_diverged," ++
            "geometry_ms,prepare_ms,raster_ms,active_ms,e2e_ms," ++
            "melems_s,mpx_s,element_type,patch_certificate,hull_mode,hull_checks,hull_passes,seed_order,binning_ms,multiroot_admitted,multiroot_attempts,multiroot_lane_slots,certified_early,early_1,early_2,early_3,early_4,early_5,early_6,early_7,early_8,early_9\n",
    );
    for (0..args.warmup + args.runs) |rr| {
        var capture: [1]report.FrameBenchCapture = undefined;
        const started = Timestamp.now(io, .awake);
        try riley.rasterAdvancedInto(
            outer_alloc,
            io,
            &.{camera},
            meshes,
            config,
            null,
            null,
            .{ .bench_capture = &capture },
        );
        const elapsed_ns = started.durationTo(
            Timestamp.now(io, .awake),
        ).raw.nanoseconds;
        if (rr < args.warmup) continue;
        const log = capture[0].bench_log;
        const times = log.frame_times;
        const e2e_ms = @as(F, @floatFromInt(elapsed_ns)) / 1e6;
        const geom_ms = (times.geometry_prep + times.tile_overlap) / 1e6;
        const raster_ms = report.rasterStageTime(times) / 1e6;
        const mpixels = @as(F, @floatFromInt(args.width)) *
            @as(F, @floatFromInt(args.height)) / 1e6;
        const seconds = e2e_ms / 1e3;
        try writer.print(
            "{s},{s},{d:.6},{s},{s},{s},{s},{d},{d},{d},{d},{d}," ++
                "{d},{d},{d},{d},{d},{d:.6},{d:.6},{d:.6}," ++
                "{d:.6},{d:.6},{d:.6},{d:.6},{s},{s},{s},{d},{d}",
            .{
                @tagName(args.scene),
                @tagName(args.shader),
                args.flat_scale,
                @tagName(args.mode),
                @tagName(args.buffer_mode),
                @tagName(args.one_root_edge_mode),
                @tagName(args.multi_root_edge_mode),
                rr - args.warmup,
                log.total_elems,
                args.width,
                args.height,
                args.sub_sample,
                log.vis_elems,
                log.total_shaded_px,
                log.solver_calls,
                log.total_solver_iters,
                log.solver_diverged,
                geom_ms,
                times.geom_prep_hulls_shaders / 1e6,
                raster_ms,
                times.active_time / 1e6,
                e2e_ms,
                @as(F, @floatFromInt(log.total_elems)) / seconds / 1e6,
                mpixels / seconds,
                @tagName(if (sphere) sphere_element else args.element_mix),
                @tagName(args.patch_certificate),
                @tagName(args.hull_mode),
                log.tess_checks,
                log.tess_passes,
            },
        );
        try writer.print(",{s},{d:.6},{d},{d},{d},{d}", .{
            @tagName(args.seed_order),
            times.tile_overlap / 1e6,
            log.multiroot_admitted,
            log.multiroot_attempts,
            log.multiroot_lane_slots,
            @reduce(.Add, @as(@Vector(9, u64), log.multiroot_early)),
        });
        for (log.multiroot_early) |count| try writer.print(",{d}", .{count});
        try writer.writeByte('\n');
        std.debug.print(
            "{s} bench {s} run {d}: e2e={d:.3} ms " ++
                "raster={d:.3} ms Newton={d}\n",
            .{
                @tagName(args.scene),
                @tagName(args.mode),
                rr - args.warmup,
                e2e_ms,
                raster_ms,
                log.solver_calls,
            },
        );
    }
    try buffered.flush();

    if (args.save_image) {
        var image_config = config;
        image_config.save_strategy = .memory;
        image_config.report_perf = .off;
        var image = (try riley.raster(outer_alloc, io, &.{camera}, meshes, image_config, null)) orelse
            return error.MissingBenchmarkImage;
        defer image.deinit(outer_alloc);
        defer outer_alloc.free(image.slice);
        var image_file = try out_dir.createFile(io, "render.bin", .{});
        defer image_file.close(io);
        try image_file.writeStreamingAll(io, std.mem.sliceAsBytes(image.slice));
    }
}

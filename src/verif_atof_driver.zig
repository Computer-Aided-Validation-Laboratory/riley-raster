const std = @import("std");
const riley = @import("riley/zig/riley.zig");
const cameratypes = @import("riley/zig/cameratypes.zig");
const camera_ops = @import("riley/zig/cameraprojops.zig");
const model_kernels = @import("riley/zig/cameramodels_common.zig");
const models = @import("riley/zig/cameramodels.zig");
const gk = @import("riley/zig/geometrykernels.zig");
const hull_common = @import("riley/zig/hullmultiroot_common.zig");
const simd_hull = @import("riley/zig/hullmultiroot_simd.zig");
const certificate = @import("riley/zig/patchcertificate.zig");
const mesh = @import("riley/zig/meshtypes.zig");
const shader = @import("riley/zig/shadertypes.zig");
const shaderops = @import("riley/zig/shaderops.zig");
const rotation = @import("riley/zig/rotation.zig");
const buildconfig = @import("riley/zig/buildconfig.zig");
const rasterconfig = @import("riley/zig/rasterconfig.zig");
const F = buildconfig.F;
const frontend = @import("riley/zig/rasterfrontend.zig");
const fieldtypes = @import("riley/zig/fieldtypes.zig");
const ndarray = @import("riley/zig/ndarray.zig");

const Lens = struct {
    kind: enum { none, brown, extended, polynomial, brown_polynomial, extended_polynomial } = .none,
    brown: models.BrownConParams = .{},
    extended: models.BrownConExtParams = .{},
    degree: u8 = 2,
    polynomial: []const F = &.{},

    fn input(self: Lens) !models.DistortParams {
        return switch (self.kind) {
            .none => .none,
            .brown => .{ .brown_con = self.brown },
            .extended => .{ .brown_con_ext = self.extended },
            .polynomial => .{ .poly = try models.PolyMap.init(self.degree, .displacement, self.polynomial) },
            .brown_polynomial => .{ .brown_con_poly = .{
                .brown_con = self.brown,
                .poly = try models.PolyMap.init(self.degree, .displacement, self.polynomial),
            } },
            .extended_polynomial => .{ .brown_con_ext_poly = .{
                .brown_con_ext = self.extended,
                .poly = try models.PolyMap.init(self.degree, .displacement, self.polynomial),
            } },
        };
    }
};

const Camera = struct {
    size: [2]u32,
    pitch: F,
    focal: F,
    principal: [2]F,
    position: [3]F = .{ 0, 0, 0 },
    roi: [3]F = .{ 0, 0, -1 },
    ss: u32,
    background_value: F = 0,
    lens: Lens = .{},
    pixel: ?[2]usize = null,

    fn input(self: Camera, channels: u8) !cameratypes.CameraInput {
        return .{
            .pixels_num = self.size,
            .pixels_size = @splat(self.pitch),
            .focal_length = self.focal,
            .principal_point_px = self.principal,
            .pos_world = .{ .vec = self.position },
            .roi_cent_world = .{ .vec = self.roi },
            .rot_world = rotation.Rotation.init(0, 0, 0),
            .sub_sample = self.ss,
            .background_value = self.background_value,
            .distort = try self.lens.input(),
            .render_format = if (channels > 1) .{ .multifield = channels } else .mono,
        };
    }
};

const Mesh = struct {
    element: gk.MeshType,
    xyz: [][3]F,
    connect: []usize,
    value: F = 1,
    shader_kind: enum { constant, checker } = .constant,
    checker_scale: [2]F = .{ 1, 1 },
    checker_levels: [2]F = .{ 0.25, 1.0 },
    uvs: [][2]F = &.{},
};

const Request = struct {
    operation: enum { render, solve, distort, audit_hull_masks },
    cameras: []const Camera,
    meshes: []Mesh = &.{},
    targets: []const [2]F = &.{},
    fields: bool = false,
    depth: bool = false,
    surface_depth: bool = false,
    diagnose: bool = false,
    solve_details: bool = false,
    threads: u16 = 1,
    solver_mode: rasterconfig.SolverMode = (rasterconfig.SolverTuning{}).mode,
    patch_certificate: rasterconfig.MultirootPatchCertificate = .bernstein_solzhu,
    hull: rasterconfig.SingleRootHullConfig = .{},
};

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.arena.allocator());
    _ = args.next();
    const path = args.next() orelse return error.MissingRequestPath;
    const alloc = init.arena.allocator();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, alloc, .limited(512 * 1024 * 1024));
    const request = (try std.json.parseFromSlice(Request, alloc, bytes, .{ .allocate = .alloc_always })).value;
    var buffer: [65536]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &buffer);
    const writer = &output.interface;
    switch (request.operation) {
        .render => try render(init.gpa, init.io, request, writer),
        .distort => {
            const lens = try models.DistortModel.init(try request.cameras[0].lens.input());
            for (request.targets) |target| {
                const result = invertLens(lens, target) catch {
                    try writeRow(3, writer, @splat(std.math.nan(F)));
                    continue;
                };
                try writeRow(3, writer, result);
            }
        },
        .audit_hull_masks => switch (request.meshes[0].element) {
            inline .tri6, .quad8, .quad9 => |element| try auditHullMasks(element, alloc, request, writer),
            else => return error.UnsupportedSolverElement,
        },
        .solve => switch (request.meshes[0].element) {
            inline .tri6, .quad4, .quad8, .quad9 => |element| try solve(element, request, writer),
            else => return error.UnsupportedSolverElement,
        },
    }
    try writer.flush();
}

fn invertLens(lens: models.DistortModel, target: [2]F) ![3]F {
    const measured = switch (lens) {
        .none => return .{ target[0], target[1], 0 },
        .brown_con => |params| try model_kernels.BrownCon.invMeasured(params, target[0], target[1]),
        .brown_con_ext => |model| try model.invMeasured(target[0], target[1]),
        else => {
            const coords = try models.invDistortModelScal(lens, target[0], target[1]);
            return .{ coords.x, coords.y, std.math.nan(F) };
        },
    };
    return .{ measured.coords.x, measured.coords.y, @floatFromInt(measured.iterations) };
}

fn writeRow(comptime n: usize, writer: *std.Io.Writer, values: [n]F) !void {
    try writer.writeAll(std.mem.asBytes(&values));
}

fn render(alloc: std.mem.Allocator, io: std.Io, request: Request, writer: *std.Io.Writer) !void {
    if (request.surface_depth and (request.cameras.len != 1 or request.depth)) return error.ExpectedSingleSurfaceDepthCamera;
    const meshes = try alloc.alloc(mesh.MeshInput, request.meshes.len);
    defer alloc.free(meshes);
    const stages = try alloc.alloc([1]shader.ShaderPipeStageInput, meshes.len);
    defer alloc.free(stages);
    const fields = try alloc.alloc(fieldtypes.Field, if (request.depth or request.surface_depth) request.meshes.len else 0);
    defer alloc.free(fields);
    var fields_ready: usize = 0;
    defer for (fields[0..fields_ready]) |*field| field.deinit(alloc);
    const uv_arrays = try alloc.alloc(?ndarray.NDArray(F), meshes.len);
    defer alloc.free(uv_arrays);
    @memset(uv_arrays, null);
    defer for (uv_arrays) |*maybe_uv| if (maybe_uv.*) |*uv| uv.deinit(alloc);
    const channels = [_]shader.FuncChannel{
        .{ .builtin = .linear, .params = .{ .settings = .{ .linear = .{ .coeffs = .{ 0, 1, 0 } } } } },
        .{ .builtin = .linear, .params = .{ .settings = .{ .linear = .{ .coeffs = .{ 0, 0, 1 } } } } },
        .{ .builtin = .constant, .params = .{ .settings = .{ .constant = .{ .value = 1 } } } },
    };
    for (request.meshes, meshes, stages, 0..) |source, *dest, *stage, i| {
        const width = source.element.getNodesNum();
        const coords = @as([*]F, @ptrCast(source.xyz.ptr))[0 .. source.xyz.len * 3];
        if (request.depth) {
            if (source.xyz.len != width or source.connect.len != width) return error.ExpectedSingleDepthElement;
            fields[i] = try fieldtypes.Field.initAlloc(alloc, 1, width, 4);
            fields_ready += 1;
            switch (source.element) {
                inline .tri3, .tri6, .quad4, .quad8, .quad9 => |element| {
                    const parents = if (element == .tri3) [3][2]F{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } } else comptime gk.parentNodeCoords(element.getNodesNum());
                    for (source.connect, parents) |node, uv| {
                        fields[i].array.set(&.{ 0, node, 0 }, uv[0]);
                        fields[i].array.set(&.{ 0, node, 1 }, uv[1]);
                        fields[i].array.set(&.{ 0, node, 2 }, 1);
                        fields[i].array.set(&.{ 0, node, 3 }, -source.xyz[node][2]);
                    }
                },
                else => return error.UnsupportedDepthElement,
            }
        } else if (request.surface_depth) {
            fields[i] = try fieldtypes.Field.initAlloc(alloc, 1, source.xyz.len, 2);
            fields_ready += 1;
            for (source.xyz, 0..) |node, index| {
                fields[i].array.set(&.{ 0, index, 0 }, 1);
                fields[i].array.set(&.{ 0, index, 1 }, request.cameras[0].position[2] - node[2]);
            }
        }
        if (source.shader_kind == .checker and source.uvs.len > 0) {
            const uv_slice = @as([*]F, @ptrCast(source.uvs.ptr))[0 .. source.uvs.len * 2];
            uv_arrays[i] = try ndarray.NDArray(F).init(alloc, uv_slice, &.{ source.uvs.len, 2 });
        }
        dest.* = .{
            .mesh_type = source.element,
            .coords = mesh.Coords.init(coords, source.xyz.len),
            .connect = mesh.Connect.init(source.connect, source.connect.len / width, width),
            .disp = null,
            .shaders = if (request.depth) .{ .multifield_pipe = shaderops.identityMulti(4, .{
                .nodal = .{ .field = fields[i] },
            }, stage) } else if (request.surface_depth) .{ .multifield_pipe = shaderops.identityMulti(2, .{
                .nodal = .{ .field = fields[i] },
            }, stage) } else if (request.fields) .{ .multifield_pipe = shaderops.identityMulti(3, .{
                .func_multi = .{ .channels = &channels },
            }, stage) } else if (source.shader_kind == .checker) .{ .mono_direct = .{ .func = .{
                .uvs = uv_arrays[i],
                .coord_mode = if (uv_arrays[i] != null) .uv else .world_reference,
                .builtin = .checker,
                .params = .{
                    .coord_scale = source.checker_scale,
                    .settings = .{ .checker = .{ .levels = source.checker_levels } },
                },
            } } } else .{ .mono_direct = .{ .func = .{
                .builtin = .constant,
                .params = .{ .settings = .{ .constant = .{ .value = source.value } } },
            } } },
        };
    }
    const cameras = try alloc.alloc(cameratypes.CameraInput, request.cameras.len);
    defer alloc.free(cameras);
    for (request.cameras, cameras) |source, *dest| dest.* = try source.input(if (request.depth) 4 else if (request.surface_depth) 2 else if (request.fields) 3 else 1);
    const images = (try riley.raster(alloc, io, cameras, meshes, .{
        .parallel = .{ .threads = request.threads },
        .save_strategy = .memory,
        .advanced = .{ .solver = .{
            .mode = request.solver_mode,
            .oneroot = .{ .hull = request.hull },
            .multiroot = .{
                .patch_certificate = request.patch_certificate,
            },
        } },
    }, null)).?;
    defer images.deinit(alloc);
    defer alloc.free(images.slice);
    for (request.cameras, 0..) |cam, cc| {
        const count = cameras[cc].render_format.channels();
        if (cam.pixel) |pixel| {
            for (0..count) |channel| {
                const val = images.get(&.{ cc, 0, channel, pixel[1], pixel[0] });
                try writer.writeAll(std.mem.asBytes(&val));
            }
        } else {
            const start = cc * images.strides[0];
            try writer.writeAll(std.mem.sliceAsBytes(images.slice[start .. start + images.strides[0]]));
        }
    }
}

fn auditHullMasks(
    comptime element: gk.MeshType,
    alloc: std.mem.Allocator,
    request: Request,
    writer: *std.Io.Writer,
) !void {
    const N = element.getNodesNum();
    const source = request.meshes[0];
    if (source.xyz.len != N or source.connect.len != N) return error.InvalidSolverNodes;
    const input = request.cameras[0];
    const focal = input.focal / input.pitch;
    var coords: frontend.ElemCoords(N) = undefined;
    for (source.connect, 0..) |nn, ii| {
        const xyz = source.xyz[nn];
        coords.x[ii] = focal * xyz[0];
        coords.y[ii] = -focal * xyz[1];
        coords.z[ii] = -xyz[2];
    }
    if (frontend.classifyHighOrdFacing(N, coords) != .multi_root) {
        try writeRow(5, writer, @splat(0));
        return;
    }

    const camera = try camera_ops.CameraPrepared.init(alloc, try input.input(1));
    var original: [4]hull_common.BezierLeafPreCalc = undefined;
    simd_hull.prepareFourBezierLeavesPreCalcSIMD(N, &camera, coords, .bernstein_solzhu, &original);
    var fixed: [16]hull_common.BezierLeafPreCalc = undefined;
    var adaptive: [16]hull_common.BezierLeafPreCalc = undefined;
    var fixed_coarse: [4]hull_common.BezierLeafPreCalc = undefined;
    var adaptive_coarse: [4]hull_common.BezierLeafPreCalc = undefined;
    const fixed_partition = hull_common.prepareRefinedPartition(N, hull_common.BezierLeafPreCalc, simd_hull.prepareEdgesSIMD, &camera, coords, .fixed, &fixed, &fixed_coarse);
    const adaptive_partition = hull_common.prepareRefinedPartition(N, hull_common.BezierLeafPreCalc, simd_hull.prepareEdgesSIMD, &camera, coords, .adaptive, &adaptive, &adaptive_coarse);
    try writeRow(5, writer, .{
        1,
        @floatFromInt(@popCount(certificate.injectiveChildMask(&original))),
        @floatFromInt(@popCount(fixed_partition.injective)),
        @floatFromInt(adaptive_partition.split),
        @floatFromInt(@popCount(adaptive_partition.injective)),
    });

    const W = buildconfig.SimdWidth;
    var first: usize = 0;
    while (first < request.targets.len) : (first += W) {
        const count = @min(W, request.targets.len - first);
        var x: [W]F = @splat(0);
        var y: [W]F = @splat(0);
        var valid: [W]bool = @splat(false);
        for (request.targets[first..][0..count], 0..) |point, lane| {
            x[lane] = point[0];
            y[lane] = point[1];
            valid[lane] = true;
        }
        const h0 = simd_hull.childMaskPreCalcSIMD(&original, x, y, valid);
        const h1 = simd_hull.refinedMaskSIMD(hull_common.BezierLeafPreCalc, &fixed, &.{}, fixed_partition, x, y, valid);
        const h2 = simd_hull.refinedMaskSIMD(hull_common.BezierLeafPreCalc, &fixed, &fixed_coarse, fixed_partition, x, y, valid);
        const h3 = simd_hull.refinedMaskSIMD(hull_common.BezierLeafPreCalc, &adaptive, &.{}, adaptive_partition, x, y, valid);
        const h4 = simd_hull.refinedMaskSIMD(hull_common.BezierLeafPreCalc, &adaptive, &adaptive_coarse, adaptive_partition, x, y, valid);
        for (0..count) |lane| {
            try writeRow(5, writer, .{
                @floatFromInt(h0[lane]), @floatFromInt(h1[lane]), @floatFromInt(h2[lane]),
                @floatFromInt(h3[lane]), @floatFromInt(h4[lane]),
            });
        }
    }
}

fn solve(comptime element: gk.MeshType, request: Request, writer: *std.Io.Writer) !void {
    const N = element.getNodesNum();
    const source = request.meshes[0];
    if (source.xyz.len != N) return error.InvalidSolverNodes;
    const cam = request.cameras[0];
    const focal = cam.focal / cam.pitch;
    var x: [N]F = undefined;
    var y: [N]F = undefined;
    var z: [N]F = undefined;
    for (source.connect, 0..) |index, i| {
        const xyz = source.xyz[index];
        x[i] = focal * xyz[0];
        y[i] = -focal * xyz[1];
        z[i] = -xyz[2];
    }
    const Kernel = switch (element) {
        .tri6 => gk.Tri6Kernel(),
        .quad4 => gk.Quad4Kernel(),
        .quad8, .quad9 => gk.Quad89Kernel(N),
        else => unreachable,
    };
    const seed = Kernel.initSeed(.centroid, null);
    const slices: frontend.Vec3Slices(F) = .{ .x = &x, .y = &y, .z = &z };
    if (comptime buildconfig.config.simd == .on) {
        if (!request.diagnose) {
            const width = buildconfig.SimdWidth;
            const vector_seed = Kernel.initSeedSIMD(.centroid, null);
            var start: usize = 0;
            while (start < request.targets.len) : (start += width) {
                const count = @min(width, request.targets.len - start);
                var pixel_x: [width]F = @splat(request.targets[start][0]);
                var pixel_y: [width]F = @splat(request.targets[start][1]);
                for (0..count) |lane| {
                    pixel_x[lane] = request.targets[start + lane][0];
                    pixel_y[lane] = request.targets[start + lane][1];
                }
                const result = Kernel.solveWeightsNewtonSIMD(
                    buildconfig.config.raster_newton_iter_max,
                    slices,
                    pixel_x,
                    pixel_y,
                    vector_seed.v_xi,
                    vector_seed.v_eta,
                    cam.principal[0],
                    cam.principal[1],
                    null,
                );
                const iters_lanes: [width]u8 = result.v_iters;
                const xi_final_lanes: [width]F = result.v_xi_final;
                const eta_final_lanes: [width]F = result.v_eta_final;
                const status_lanes: [width]u8 = result.v_status;
                const mask_lanes: [width]bool = result.v_mask;
                const resid_x_lanes: [width]F = result.v_resid_x;
                const resid_y_lanes: [width]F = result.v_resid_y;
                const xi_out_lanes: [width]F = result.v_xi_out;
                const eta_out_lanes: [width]F = result.v_eta_out;
                for (0..count) |lane| {
                    const iterations: F = @floatFromInt(iters_lanes[lane]);
                    if (request.solve_details) {
                        try writeRow(7, writer, .{
                            xi_final_lanes[lane],
                            eta_final_lanes[lane],
                            iterations,
                            @floatFromInt(status_lanes[lane]),
                            @floatFromInt(@intFromBool(mask_lanes[lane])),
                            resid_x_lanes[lane],
                            resid_y_lanes[lane],
                        });
                    } else {
                        try writeRow(3, writer, .{
                            if (mask_lanes[lane]) xi_out_lanes[lane] else std.math.nan(F),
                            if (mask_lanes[lane]) eta_out_lanes[lane] else std.math.nan(F),
                            iterations,
                        });
                    }
                }
            }
            return;
        }
    }
    if (request.solve_details) return error.SolveDetailsRequireSimd;
    const classified: F = if (!request.diagnose) 0 else if (frontend.classifyHighOrdFacing(N, .{ .x = x, .y = y, .z = z })) |root_class|
        (if (root_class == .multi_root) 2 else 1)
    else
        0;
    for (request.targets) |target| {
        const result = Kernel.solveWeightsNewton(buildconfig.config.raster_newton_iter_max, .{ .x = &x, .y = &y, .z = &z }, target[0], target[1], cam.principal[0], cam.principal[1], seed.xi, seed.eta);
        if (request.diagnose) {
            const nan = std.math.nan(F);
            var found = [2][3]F{ .{ nan, nan, std.math.inf(F) }, .{ nan, nan, std.math.inf(F) } };
            const seed_count = gk.multiRootSeedCount(N);
            for (0..seed_count) |i| {
                const uv = gk.multiRootSeedCoords(N, @intCast(i));
                const candidate = Kernel.solveWeightsNewton(buildconfig.config.raster_newton_iter_max, slices, target[0], target[1], cam.principal[0], cam.principal[1], uv[0], uv[1]);
                const weights = candidate.weights orelse continue;
                const a = candidate.xi_out;
                const b = candidate.eta_out;
                const in_parent = if (N == 6) a >= 0 and b >= 0 and a + b <= 1 else @abs(a) <= 1 and @abs(b) <= 1;
                if (!in_parent) continue;
                const inv_z = Kernel.calcInvZ(slices, weights);
                if (!(inv_z > 0) or !std.math.isFinite(inv_z)) continue;
                const depth = 1 / inv_z;
                if (depth < found[0][2]) found[0] = .{ a, b, depth };
            }
            if (std.math.isFinite(found[0][2]) and
                frontend.projectedJacDetPhysical(N, slices, found[0][0], found[0][1]) < 0)
            {
                found[1] = found[0];
            }
            try writeRow(10, writer, .{
                if (result.weights != null) result.xi_out else nan,
                if (result.weights != null) result.eta_out else nan,
                @as(F, @floatFromInt(result.iters)),
                classified,
                found[0][0],
                found[0][1],
                found[0][2],
                found[1][0],
                found[1][1],
                found[1][2],
            });
            continue;
        }
        try writeRow(3, writer, .{
            if (result.weights != null) result.xi_out else std.math.nan(F),
            if (result.weights != null) result.eta_out else std.math.nan(F),
            @as(F, @floatFromInt(result.iters)),
        });
    }
}

const std = @import("std");
const riley = @import("../riley/zig/riley.zig");
const cameratypes = @import("../riley/zig/cameratypes.zig");
const models = @import("../riley/zig/cameramodels.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const mesh = @import("../riley/zig/meshtypes.zig");
const shader = @import("../riley/zig/shadertypes.zig");
const shaderops = @import("../riley/zig/shaderops.zig");
const rotation = @import("../riley/zig/rotation.zig");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const rasterconfig = @import("../riley/zig/rasterconfig.zig");
const F = buildconfig.F;
const frontend = @import("../riley/zig/rasterfrontend.zig");
const fieldtypes = @import("../riley/zig/fieldtypes.zig");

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
};

const Request = struct {
    operation: enum { render, solve, distort },
    cameras: []const Camera,
    meshes: []Mesh = &.{},
    targets: []const [2]F = &.{},
    fields: bool = false,
    depth: bool = false,
    diagnose: bool = false,
    threads: u16 = 1,
    robust: bool = false,
    multiroot_backface: rasterconfig.MultirootBackface = .visible,
    robust_partition: rasterconfig.MultirootRobustPartition = .two_by_two,
    seed_order: rasterconfig.MultirootSeedOrder = (rasterconfig.SolverTuningMultiroot{}).seed_order,
    depth_pruning: @import("../riley/zig/rasterconfig.zig").MultirootDepthPruning = .off,
    patch_certificate: @import("../riley/zig/rasterconfig.zig").MultirootPatchCertificate = .bernstein,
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
                const result = models.invDistortModelScal(lens, target[0], target[1]) catch {
                    try writeRow(2, writer, .{ std.math.nan(F), std.math.nan(F) });
                    continue;
                };
                try writeRow(2, writer, .{ result.x, result.y });
            }
        },
        .solve => switch (request.meshes[0].element) {
            inline .tri6, .quad4, .quad8, .quad9 => |element| try solve(element, request, writer),
            else => return error.UnsupportedSolverElement,
        },
    }
    try writer.flush();
}

fn writeRow(comptime n: usize, writer: *std.Io.Writer, values: [n]F) !void {
    try writer.writeAll(std.mem.asBytes(&values));
}

fn render(alloc: std.mem.Allocator, io: std.Io, request: Request, writer: *std.Io.Writer) !void {
    const meshes = try alloc.alloc(mesh.MeshInput, request.meshes.len);
    defer alloc.free(meshes);
    const stages = try alloc.alloc([1]shader.ShaderPipeStageInput, meshes.len);
    defer alloc.free(stages);
    const fields = try alloc.alloc(fieldtypes.Field, if (request.depth) request.meshes.len else 0);
    defer alloc.free(fields);
    var fields_ready: usize = 0;
    defer for (fields[0..fields_ready]) |*field| field.deinit(alloc);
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
        }
        dest.* = .{
            .mesh_type = source.element,
            .coords = mesh.Coords.init(coords, source.xyz.len),
            .connect = mesh.Connect.init(source.connect, source.connect.len / width, width),
            .disp = null,
            .shaders = if (request.depth) .{ .multifield_pipe = shaderops.identityMulti(4, .{
                .nodal = .{ .field = fields[i] },
            }, stage) } else if (request.fields) .{ .multifield_pipe = shaderops.identityMulti(3, .{
                .func_multi = .{ .channels = &channels },
            }, stage) } else .{ .mono_direct = .{ .func = .{
                .builtin = .constant,
                .params = .{ .settings = .{ .constant = .{ .value = source.value } } },
            } } },
        };
    }
    const cameras = try alloc.alloc(cameratypes.CameraInput, request.cameras.len);
    defer alloc.free(cameras);
    for (request.cameras, cameras) |source, *dest| dest.* = try source.input(if (request.depth) 4 else if (request.fields) 3 else 1);
    const images = (try riley.raster(alloc, io, cameras, meshes, .{
        .parallel = .{ .threads = request.threads },
        .save_strategy = .memory,
        .advanced = .{ .solver = .{
            .oneroot = .{ .hull = request.hull },
            .multiroot = .{
                .mode = if (request.robust) .robust else .fast,
                .multiroot_backface = request.multiroot_backface,
                .patch_certificate = request.patch_certificate,
                .depth_pruning = request.depth_pruning,
                .seed_order = request.seed_order,
                .robust_partition = request.robust_partition,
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
    const classified: F = if (frontend.classifyHighOrdFacing(N, .{ .x = x, .y = y, .z = z })) |root_class|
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

// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const std = @import("std");

const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;

const ndarray = @import("ndarray.zig");
const fieldtypes = @import("fieldtypes.zig");
const geometrykernels = @import("geometrykernels.zig");
const meshtypes = @import("meshtypes.zig");
const shadertypes = @import("shadertypes.zig");
const shapefun = @import("shapefun.zig");

// --------------------------------------------------------------------------------------
// Internal Types
// --------------------------------------------------------------------------------------

const VertexKey = struct {
    kind: u8, // 0 = parent corner, 1 = canonical parent edge
    step: u8,
    a: u32,
    b: u32,
};

const LocalKind = struct {
    /// 0..3 = parent corner slot, 10..13 = parent edge index, 255 = element interior.
    kind: u8,
    step: u8,
};

fn SubtessPlan(comptime N: usize) type {
    return struct {
        parent_elems: []u32,
        local_pts: []u16,
        local_weights: [][N]F,
        out_connect: meshtypes.Connect,
        num_out_nodes: usize,
    };
}

// --------------------------------------------------------------------------------------
// Public Entry-Point Functions
// --------------------------------------------------------------------------------------

/// Preprocess scene meshes once before the frame loop, sub-tessellating any mesh
/// whose `subtess_divs` is non-null into linear `.tri3` elements.
///
/// When no mesh requests sub-tessellation, returns `meshes` directly without allocation.
/// All newly allocated buffers are owned by `static_alloc` (the scene static arena).
pub fn preprocessMeshes(
    static_alloc: std.mem.Allocator,
    meshes: []const meshtypes.MeshInput,
) ![]const meshtypes.MeshInput {
    var any_subtess = false;
    for (meshes) |mesh| {
        if (mesh.subtess_divs != null) {
            any_subtess = true;
            break;
        }
    }
    if (!any_subtess) return meshes;

    const out_meshes = try static_alloc.alloc(meshtypes.MeshInput, meshes.len);
    for (meshes, 0..) |mesh, idx| {
        if (mesh.subtess_divs) |divs| {
            out_meshes[idx] = try subtessellateMesh(static_alloc, mesh, divs);
        } else {
            out_meshes[idx] = mesh;
        }
    }
    return out_meshes;
}

/// Sub-tessellate a single non-`tri3` mesh into linear `.tri3` elements with `divs`
/// subdivisions per parent element edge (`divs^2` triangles for `tri6`, `2 * divs^2`
/// triangles for `quad4`/`quad8`/`quad9`).
pub fn subtessellateMesh(
    static_alloc: std.mem.Allocator,
    mesh: meshtypes.MeshInput,
    divs: u8,
) !meshtypes.MeshInput {
    std.debug.assert(divs >= 1);
    return switch (mesh.mesh_type) {
        .quad4 => try subtessellateTyped(4, false, static_alloc, mesh, divs),
        .tri6 => try subtessellateTyped(6, true, static_alloc, mesh, divs),
        .quad8 => try subtessellateTyped(8, false, static_alloc, mesh, divs),
        .quad9 => try subtessellateTyped(9, false, static_alloc, mesh, divs),
        .tri3, .tri3opt => error.UnsupportedSubtessMeshType,
    };
}

// --------------------------------------------------------------------------------------
// Private Implementation
// --------------------------------------------------------------------------------------

fn subtessellateTyped(
    comptime N: usize,
    comptime is_tri: bool,
    static_alloc: std.mem.Allocator,
    mesh: meshtypes.MeshInput,
    divs: u8,
) !meshtypes.MeshInput {
    const plan = try buildPlan(N, is_tri, static_alloc, &mesh.connect, divs);

    const out_coords = try interpolateCoords(N, static_alloc, &mesh.coords, &mesh.connect, &plan);
    const out_disp = if (mesh.disp) |disp|
        try interpolateField(N, static_alloc, &disp, &mesh.connect, &plan)
    else
        null;
    const out_shaders = try interpolateShaderSet(N, static_alloc, mesh.shaders, &mesh.connect, &plan);

    return .{
        .mesh_type = .tri3,
        .normal_type = mesh.normal_type,
        .subtess_divs = null,
        .coords = out_coords,
        .connect = plan.out_connect,
        .disp = out_disp,
        .shaders = out_shaders,
    };
}

fn buildPlan(
    comptime N: usize,
    comptime is_tri: bool,
    static_alloc: std.mem.Allocator,
    connect: *const meshtypes.Connect,
    divs_u8: u8,
) !SubtessPlan(N) {
    const n: usize = @intCast(divs_u8);
    const n_f: F = @floatFromInt(n);
    const num_elems = connect.table.rows_num;

    const num_local_pts: usize = if (is_tri)
        (n + 1) * (n + 2) / 2
    else
        (n + 1) * (n + 1);
    const num_local_tris: usize = if (is_tri)
        n * n
    else
        2 * n * n;

    const local_weights = try static_alloc.alloc([N]F, num_local_pts);
    const local_kinds = try static_alloc.alloc(LocalKind, num_local_pts);
    const local_tris = try static_alloc.alloc([3]u16, num_local_tris);

    if (is_tri) {
        // Row-major barycentric grid (i, j) with i >= 0, j >= 0, i + j <= n.
        var row_starts = try static_alloc.alloc(usize, n + 1);
        var pt_idx: usize = 0;
        for (0..n + 1) |j| {
            row_starts[j] = pt_idx;
            for (0..n + 1 - j) |i| {
                const xi: F = @as(F, @floatFromInt(i)) / n_f;
                const eta: F = @as(F, @floatFromInt(j)) / n_f;
                var dNu: [N]F = undefined;
                var dNv: [N]F = undefined;
                shapefun.shapeFunc(N, xi, eta, &local_weights[pt_idx], &dNu, &dNv);

                local_kinds[pt_idx] = if (i == 0 and j == 0)
                    .{ .kind = 0, .step = 0 }
                else if (i == n and j == 0)
                    .{ .kind = 1, .step = 0 }
                else if (i == 0 and j == n)
                    .{ .kind = 2, .step = 0 }
                else if (j == 0)
                    .{ .kind = 10, .step = @intCast(i) }
                else if (i + j == n)
                    .{ .kind = 11, .step = @intCast(j) }
                else if (i == 0)
                    .{ .kind = 12, .step = @intCast(n - j) }
                else
                    .{ .kind = 255, .step = 0 };

                pt_idx += 1;
            }
        }
        std.debug.assert(pt_idx == num_local_pts);

        var tri_idx: usize = 0;
        for (0..n) |j| {
            for (0..n - j) |i| {
                const v00: u16 = @intCast(row_starts[j] + i);
                const v10: u16 = @intCast(row_starts[j] + i + 1);
                const v01: u16 = @intCast(row_starts[j + 1] + i);
                local_tris[tri_idx] = .{ v00, v10, v01 };
                tri_idx += 1;
                if (i + j < n - 1) {
                    const v11: u16 = @intCast(row_starts[j + 1] + i + 1);
                    local_tris[tri_idx] = .{ v10, v11, v01 };
                    tri_idx += 1;
                }
            }
        }
        std.debug.assert(tri_idx == num_local_tris);
    } else {
        // Uniform Cartesian grid on [-1, 1]^2.
        const stride = n + 1;
        var pt_idx: usize = 0;
        for (0..n + 1) |j| {
            const eta: F = -1.0 + 2.0 * @as(F, @floatFromInt(j)) / n_f;
            for (0..n + 1) |i| {
                const xi: F = -1.0 + 2.0 * @as(F, @floatFromInt(i)) / n_f;
                var dNu: [N]F = undefined;
                var dNv: [N]F = undefined;
                shapefun.shapeFunc(N, xi, eta, &local_weights[pt_idx], &dNu, &dNv);

                local_kinds[pt_idx] = if (i == 0 and j == 0)
                    .{ .kind = 0, .step = 0 }
                else if (i == n and j == 0)
                    .{ .kind = 1, .step = 0 }
                else if (i == n and j == n)
                    .{ .kind = 2, .step = 0 }
                else if (i == 0 and j == n)
                    .{ .kind = 3, .step = 0 }
                else if (j == 0)
                    .{ .kind = 10, .step = @intCast(i) }
                else if (i == n)
                    .{ .kind = 11, .step = @intCast(j) }
                else if (j == n)
                    .{ .kind = 12, .step = @intCast(n - i) }
                else if (i == 0)
                    .{ .kind = 13, .step = @intCast(n - j) }
                else
                    .{ .kind = 255, .step = 0 };

                pt_idx += 1;
            }
        }
        std.debug.assert(pt_idx == num_local_pts);

        var tri_idx: usize = 0;
        for (0..n) |j| {
            for (0..n) |i| {
                const v00: u16 = @intCast(j * stride + i);
                const v10: u16 = @intCast(j * stride + i + 1);
                const v11: u16 = @intCast((j + 1) * stride + i + 1);
                const v01: u16 = @intCast((j + 1) * stride + i);
                local_tris[tri_idx] = .{ v00, v10, v11 };
                tri_idx += 1;
                local_tris[tri_idx] = .{ v00, v11, v01 };
                tri_idx += 1;
            }
        }
        std.debug.assert(tri_idx == num_local_tris);
    }

    const edge_pairs = if (is_tri)
        [_][2]usize{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 } }
    else
        [_][2]usize{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 } };

    // Estimate unique node count to pre-size arrays and hash map cleanly.
    const num_interior_per_elem: usize = if (is_tri)
        (if (n >= 3) (n - 1) * (n - 2) / 2 else 0)
    else
        (n - 1) * (n - 1);
    const est_boundary_keys: usize = num_elems * (if (is_tri) 3 * n else 4 * n) / 2 + 16;
    const est_total_nodes: usize = num_elems * num_interior_per_elem + est_boundary_keys;

    var vertex_map = std.AutoHashMap(VertexKey, usize).init(static_alloc);
    try vertex_map.ensureTotalCapacity(@intCast(@min(est_boundary_keys, std.math.maxInt(u32))));

    var parent_elems: std.ArrayList(u32) = .empty;
    var local_pts: std.ArrayList(u16) = .empty;
    try parent_elems.ensureTotalCapacity(static_alloc, est_total_nodes);
    try local_pts.ensureTotalCapacity(static_alloc, est_total_nodes);

    const out_connect = try meshtypes.Connect.initAlloc(static_alloc, num_elems * num_local_tris, 3);
    const elem_vert_ids = try static_alloc.alloc(usize, num_local_pts);

    for (0..num_elems) |e_idx| {
        const elem = connect.getElem(e_idx);
        const e_u32: u32 = @intCast(e_idx);

        for (0..num_local_pts) |loc_idx| {
            const lk = local_kinds[loc_idx];
            if (lk.kind == 255) {
                const vid = parent_elems.items.len;
                try parent_elems.append(static_alloc, e_u32);
                try local_pts.append(static_alloc, @intCast(loc_idx));
                elem_vert_ids[loc_idx] = vid;
            } else {
                const key: VertexKey = if (lk.kind < 10)
                    .{
                        .kind = 0,
                        .step = 0,
                        .a = @intCast(elem[lk.kind]),
                        .b = 0,
                    }
                else blk: {
                    const ep = edge_pairs[lk.kind - 10];
                    const a: u32 = @intCast(elem[ep[0]]);
                    const b: u32 = @intCast(elem[ep[1]]);
                    break :blk if (a < b)
                        .{ .kind = 1, .step = lk.step, .a = a, .b = b }
                    else
                        .{ .kind = 1, .step = divs_u8 - lk.step, .a = b, .b = a };
                };

                const gop = try vertex_map.getOrPut(key);
                if (!gop.found_existing) {
                    const vid = parent_elems.items.len;
                    gop.value_ptr.* = vid;
                    try parent_elems.append(static_alloc, e_u32);
                    try local_pts.append(static_alloc, @intCast(loc_idx));
                    elem_vert_ids[loc_idx] = vid;
                } else {
                    elem_vert_ids[loc_idx] = gop.value_ptr.*;
                }
            }
        }

        const tri_base = e_idx * num_local_tris;
        for (local_tris, 0..) |lt, t_i| {
            const dst = out_connect.getElem(tri_base + t_i);
            dst[0] = elem_vert_ids[lt[0]];
            dst[1] = elem_vert_ids[lt[1]];
            dst[2] = elem_vert_ids[lt[2]];
        }
    }

    return .{
        .parent_elems = parent_elems.items,
        .local_pts = local_pts.items,
        .local_weights = local_weights,
        .out_connect = out_connect,
        .num_out_nodes = parent_elems.items.len,
    };
}

fn interpolateCoords(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    coords: *const meshtypes.Coords,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !meshtypes.Coords {
    const out = try meshtypes.Coords.initAlloc(static_alloc, plan.num_out_nodes);
    const src_mem = coords.mem;
    const dst_mem = out.mem;

    for (0..plan.num_out_nodes) |vid| {
        const elem = connect.getElem(plan.parent_elems[vid]);
        const w = plan.local_weights[plan.local_pts[vid]];
        var sx: F = 0.0;
        var sy: F = 0.0;
        var sz: F = 0.0;
        inline for (0..N) |k| {
            const base = elem[k] * 3;
            const wk = w[k];
            sx += wk * src_mem[base];
            sy += wk * src_mem[base + 1];
            sz += wk * src_mem[base + 2];
        }
        const dst_base = vid * 3;
        dst_mem[dst_base] = sx;
        dst_mem[dst_base + 1] = sy;
        dst_mem[dst_base + 2] = sz;
    }
    return out;
}

fn interpolateUVs(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    uvs: ndarray.NDArray(F),
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !ndarray.NDArray(F) {
    const dims = [2]usize{ plan.num_out_nodes, 2 };
    const out = try ndarray.NDArray(F).initFlat(static_alloc, dims[0..]);
    const src = uvs.slice;
    const dst = out.slice;

    for (0..plan.num_out_nodes) |vid| {
        const elem = connect.getElem(plan.parent_elems[vid]);
        const w = plan.local_weights[plan.local_pts[vid]];
        var su: F = 0.0;
        var sv: F = 0.0;
        inline for (0..N) |k| {
            const base = elem[k] * 2;
            const wk = w[k];
            su += wk * src[base];
            sv += wk * src[base + 1];
        }
        const dst_base = vid * 2;
        dst[dst_base] = su;
        dst[dst_base + 1] = sv;
    }
    return out;
}

fn interpolateField(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    field: *const fieldtypes.Field,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !fieldtypes.Field {
    const num_frames = field.getTimeN();
    const num_in_nodes = field.getCoordN();
    const num_comps_u8 = field.getFieldsN();
    const num_comps: usize = @intCast(num_comps_u8);

    const out = try fieldtypes.Field.initAlloc(
        static_alloc,
        num_frames,
        plan.num_out_nodes,
        num_comps_u8,
    );

    const src = field.array_mem;
    const dst = out.array_mem;
    const src_frame_stride = num_in_nodes * num_comps;
    const dst_frame_stride = plan.num_out_nodes * num_comps;

    for (0..num_frames) |t| {
        const src_f = src[t * src_frame_stride .. (t + 1) * src_frame_stride];
        const dst_f = dst[t * dst_frame_stride .. (t + 1) * dst_frame_stride];

        for (0..plan.num_out_nodes) |vid| {
            const elem = connect.getElem(plan.parent_elems[vid]);
            const w = plan.local_weights[plan.local_pts[vid]];
            const dst_node = dst_f[vid * num_comps .. (vid + 1) * num_comps];

            for (0..num_comps) |c| {
                var acc: F = 0.0;
                inline for (0..N) |k| {
                    acc += w[k] * src_f[elem[k] * num_comps + c];
                }
                dst_node[c] = acc;
            }
        }
    }
    return out;
}

fn interpolateShaderMono(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    shader: shadertypes.ShaderMonoInput,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !shadertypes.ShaderMonoInput {
    return switch (shader) {
        .nodal => |n| blk: {
            var copy = n;
            copy.field = try interpolateField(N, static_alloc, &n.field, connect, plan);
            break :blk .{ .nodal = copy };
        },
        .tex_u8 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_u8 = copy };
        },
        .tex_u16 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_u16 = copy };
        },
        .tex_f => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_f = copy };
        },
        .func => |f| blk: {
            var copy = f;
            if (f.uvs) |u| copy.uvs = try interpolateUVs(N, static_alloc, u, connect, plan);
            break :blk .{ .func = copy };
        },
        .speckle => |s| blk: {
            var copy = s;
            copy.uvs = try interpolateUVs(N, static_alloc, s.uvs, connect, plan);
            break :blk .{ .speckle = copy };
        },
    };
}

fn interpolatePipeSource(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    source: shadertypes.PipeSourceInput,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !shadertypes.PipeSourceInput {
    return switch (source) {
        .nodal => |n| blk: {
            var copy = n;
            copy.field = try interpolateField(N, static_alloc, &n.field, connect, plan);
            break :blk .{ .nodal = copy };
        },
        .tex_u8 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_u8 = copy };
        },
        .tex_u16 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_u16 = copy };
        },
        .tex_f => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_f = copy };
        },
        .tex_rgb_u8 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_rgb_u8 = copy };
        },
        .tex_rgb_u16 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_rgb_u16 = copy };
        },
        .tex_rgb_f => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_rgb_f = copy };
        },
        .tex_multi_u8 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_multi_u8 = copy };
        },
        .tex_multi_u16 => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_multi_u16 = copy };
        },
        .tex_multi_f => |t| blk: {
            var copy = t;
            copy.uvs = try interpolateUVs(N, static_alloc, t.uvs, connect, plan);
            break :blk .{ .tex_multi_f = copy };
        },
        .func => |f| blk: {
            var copy = f;
            if (f.uvs) |u| copy.uvs = try interpolateUVs(N, static_alloc, u, connect, plan);
            break :blk .{ .func = copy };
        },
        .func_rgb => |f| blk: {
            var copy = f;
            if (f.uvs) |u| copy.uvs = try interpolateUVs(N, static_alloc, u, connect, plan);
            break :blk .{ .func_rgb = copy };
        },
        .func_multi => |f| blk: {
            var copy = f;
            if (f.uvs) |u| copy.uvs = try interpolateUVs(N, static_alloc, u, connect, plan);
            break :blk .{ .func_multi = copy };
        },
        .speckle => |s| blk: {
            var copy = s;
            copy.uvs = try interpolateUVs(N, static_alloc, s.uvs, connect, plan);
            break :blk .{ .speckle = copy };
        },
    };
}

fn interpolateShaderPipe(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    pipe: shadertypes.ShaderPipeInput,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !shadertypes.ShaderPipeInput {
    const out_stages = try static_alloc.alloc(shadertypes.ShaderPipeStageInput, pipe.stages.len);
    for (pipe.stages, 0..) |stage, idx| {
        out_stages[idx] = switch (stage) {
            .shader => |sh| .{
                .shader = .{
                    .shader = try interpolatePipeSource(N, static_alloc, sh.shader, connect, plan),
                    .register_dest = sh.register_dest,
                },
            },
            else => stage,
        };
    }
    return .{
        .stages = out_stages,
        .resolver = pipe.resolver,
        .constants = pipe.constants,
    };
}

fn interpolateShaderSet(
    comptime N: usize,
    static_alloc: std.mem.Allocator,
    shaders: shadertypes.MeshShaderSetInput,
    connect: *const meshtypes.Connect,
    plan: *const SubtessPlan(N),
) !shadertypes.MeshShaderSetInput {
    return .{
        .mono_direct = if (shaders.mono_direct) |s|
            try interpolateShaderMono(N, static_alloc, s, connect, plan)
        else
            null,
        .mono_pipe = if (shaders.mono_pipe) |p|
            try interpolateShaderPipe(N, static_alloc, p, connect, plan)
        else
            null,
        .ir_direct = if (shaders.ir_direct) |s|
            try interpolateShaderMono(N, static_alloc, s, connect, plan)
        else
            null,
        .ir_pipe = if (shaders.ir_pipe) |p|
            try interpolateShaderPipe(N, static_alloc, p, connect, plan)
        else
            null,
        .rgb_pipe = if (shaders.rgb_pipe) |p|
            try interpolateShaderPipe(N, static_alloc, p, connect, plan)
        else
            null,
        .multifield_pipe = if (shaders.multifield_pipe) |p|
            try interpolateShaderPipe(N, static_alloc, p, connect, plan)
        else
            null,
    };
}

// --------------------------------------------------------------------------------------
// Analytic Unit Tests
// --------------------------------------------------------------------------------------

fn signedAreaXY(coords: *const meshtypes.Coords, tri: []const usize) F {
    const x0 = coords.x(tri[0]);
    const y0 = coords.y(tri[0]);
    const x1 = coords.x(tri[1]);
    const y1 = coords.y(tri[1]);
    const x2 = coords.x(tri[2]);
    const y2 = coords.y(tri[2]);
    return 0.5 * ((x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0));
}

test "meshsubtess: tri6 analytic quadratic reproduction and deduplication" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Two adjacent TRI6 elements covering [0, 1]^2 sharing diagonal (1, 2, 4).
    const xy = [_][2]F{
        .{ 0.0, 0.0 }, .{ 1.0, 0.0 }, .{ 0.0, 1.0 },
        .{ 0.5, 0.0 }, .{ 0.5, 0.5 }, .{ 0.0, 0.5 },
        .{ 1.0, 1.0 }, .{ 1.0, 0.5 }, .{ 0.5, 1.0 },
    };
    const coords = try meshtypes.Coords.initAlloc(alloc, xy.len);
    var disp = try fieldtypes.Field.initAlloc(alloc, 2, xy.len, 3);
    const uv_dims = [_]usize{ xy.len, 2 };
    var uvs = try ndarray.NDArray(F).initFlat(alloc, uv_dims[0..]);

    for (xy, 0..) |p, idx| {
        const x = p[0];
        const y = p[1];
        const z = 1.0 + 2.0 * x - 3.0 * y + 4.0 * x * x - 5.0 * x * y + 6.0 * y * y;
        coords.mem[idx * 3] = x;
        coords.mem[idx * 3 + 1] = y;
        coords.mem[idx * 3 + 2] = z;

        // Frame 0 = zero, Frame 1 = quadratic displacement.
        disp.array.set(&.{ 1, idx, 0 }, x * x);
        disp.array.set(&.{ 1, idx, 1 }, y * y);
        disp.array.set(&.{ 1, idx, 2 }, x * y);

        uvs.slice[idx * 2] = x;
        uvs.slice[idx * 2 + 1] = y;
    }

    const connect = try meshtypes.Connect.initAlloc(alloc, 2, 6);
    @memcpy(connect.getElem(0), &[_]usize{ 0, 1, 2, 3, 4, 5 });
    @memcpy(connect.getElem(1), &[_]usize{ 1, 6, 2, 7, 8, 4 });

    for ([_]u8{ 2, 4, 8 }) |divs| {
        const mesh_in = meshtypes.MeshInput{
            .mesh_type = .tri6,
            .subtess_divs = divs,
            .coords = coords,
            .connect = connect,
            .disp = disp,
            .shaders = .{ .mono_direct = .{ .func = .{
                .uvs = uvs,
                .coord_mode = .uv,
                .builtin = .constant,
            } } },
        };

        const out = try subtessellateMesh(alloc, mesh_in, divs);
        const n: usize = divs;
        try std.testing.expectEqual(geometrykernels.MeshType.tri3, out.mesh_type);
        try std.testing.expectEqual(@as(?u8, null), out.subtess_divs);
        try std.testing.expectEqual(2 * n * n, out.connect.table.rows_num);
        try std.testing.expectEqual((n + 1) * (n + 1), out.coords.mat.rows_num);

        const out_disp = out.disp.?;
        const out_uvs = out.shaders.mono_direct.?.func.uvs.?;
        for (0..out.coords.mat.rows_num) |v| {
            const sx = out.coords.x(v);
            const sy = out.coords.y(v);
            const sz = out.coords.z(v);
            const exp_z = 1.0 + 2.0 * sx - 3.0 * sy + 4.0 * sx * sx - 5.0 * sx * sy + 6.0 * sy * sy;
            try std.testing.expectApproxEqAbs(exp_z, sz, 1e-12);
            try std.testing.expectApproxEqAbs(@as(F, 0.0), out_disp.array.get(&.{ 0, v, 0 }), 1e-12);
            try std.testing.expectApproxEqAbs(sx * sx, out_disp.array.get(&.{ 1, v, 0 }), 1e-12);
            try std.testing.expectApproxEqAbs(sy * sy, out_disp.array.get(&.{ 1, v, 1 }), 1e-12);
            try std.testing.expectApproxEqAbs(sx * sy, out_disp.array.get(&.{ 1, v, 2 }), 1e-12);
            try std.testing.expectApproxEqAbs(sx, out_uvs.slice[v * 2], 1e-12);
            try std.testing.expectApproxEqAbs(sy, out_uvs.slice[v * 2 + 1], 1e-12);
        }

        var total_area: F = 0.0;
        for (0..out.connect.table.rows_num) |e| {
            const area = signedAreaXY(&out.coords, out.connect.getElem(e));
            try std.testing.expect(area > 0.0);
            total_area += area;
        }
        try std.testing.expectApproxEqAbs(@as(F, 1.0), total_area, 1e-12);
    }
}

test "meshsubtess: quad4, quad8, quad9 analytic reproduction and deduplication" {
    const tolerance: F = if (F == f32) 2e-6 else 1e-12;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // QUAD4: 2 adjacent quads on [0, 2] x [0, 1], bilinear surface.
    {
        const xy = [_][2]F{
            .{ 0.0, 0.0 }, .{ 1.0, 0.0 }, .{ 1.0, 1.0 }, .{ 0.0, 1.0 },
            .{ 2.0, 0.0 }, .{ 2.0, 1.0 },
        };
        const coords = try meshtypes.Coords.initAlloc(alloc, xy.len);
        for (xy, 0..) |p, idx| {
            coords.mem[idx * 3] = p[0];
            coords.mem[idx * 3 + 1] = p[1];
            coords.mem[idx * 3 + 2] = 0.5 - 1.2 * p[0] + 2.3 * p[1] + 0.8 * p[0] * p[1];
        }
        const connect = try meshtypes.Connect.initAlloc(alloc, 2, 4);
        @memcpy(connect.getElem(0), &[_]usize{ 0, 1, 2, 3 });
        @memcpy(connect.getElem(1), &[_]usize{ 1, 4, 5, 2 });

        const out = try subtessellateMesh(alloc, .{
            .mesh_type = .quad4,
            .subtess_divs = 4,
            .coords = coords,
            .connect = connect,
            .disp = null,
            .shaders = .{},
        }, 4);
        try std.testing.expectEqual(@as(usize, 4 * 16), out.connect.table.rows_num);
        try std.testing.expectEqual(@as(usize, 9 * 5), out.coords.mat.rows_num);
        for (0..out.coords.mat.rows_num) |v| {
            const x = out.coords.x(v);
            const y = out.coords.y(v);
            try std.testing.expectApproxEqAbs(
                0.5 - 1.2 * x + 2.3 * y + 0.8 * x * y,
                out.coords.z(v),
                tolerance,
            );
        }
    }

    // QUAD8: 2 adjacent serendipity quads on [0, 2] x [0, 1].
    {
        const xy = [_][2]F{
            .{ 0.0, 0.0 }, .{ 1.0, 0.0 }, .{ 1.0, 1.0 }, .{ 0.0, 1.0 },
            .{ 0.5, 0.0 }, .{ 1.0, 0.5 }, .{ 0.5, 1.0 }, .{ 0.0, 0.5 },
            .{ 2.0, 0.0 }, .{ 2.0, 1.0 }, .{ 1.5, 0.0 }, .{ 2.0, 0.5 },
            .{ 1.5, 1.0 },
        };
        const coords = try meshtypes.Coords.initAlloc(alloc, xy.len);
        for (xy, 0..) |p, idx| {
            const x = p[0];
            const y = p[1];
            coords.mem[idx * 3] = x;
            coords.mem[idx * 3 + 1] = y;
            coords.mem[idx * 3 + 2] = 1.0 + 0.5 * x - 1.5 * y + 2.0 * x * x +
                3.0 * x * y - 2.5 * y * y + 1.2 * x * x * y - 0.7 * x * y * y;
        }
        const connect = try meshtypes.Connect.initAlloc(alloc, 2, 8);
        @memcpy(connect.getElem(0), &[_]usize{ 0, 1, 2, 3, 4, 5, 6, 7 });
        @memcpy(connect.getElem(1), &[_]usize{ 1, 8, 9, 2, 10, 11, 12, 5 });

        const out = try subtessellateMesh(alloc, .{
            .mesh_type = .quad8,
            .subtess_divs = 4,
            .coords = coords,
            .connect = connect,
            .disp = null,
            .shaders = .{},
        }, 4);
        try std.testing.expectEqual(@as(usize, 4 * 16), out.connect.table.rows_num);
        try std.testing.expectEqual(@as(usize, 9 * 5), out.coords.mat.rows_num);
        for (0..out.coords.mat.rows_num) |v| {
            const x = out.coords.x(v);
            const y = out.coords.y(v);
            const exp_z = 1.0 + 0.5 * x - 1.5 * y + 2.0 * x * x +
                3.0 * x * y - 2.5 * y * y + 1.2 * x * x * y - 0.7 * x * y * y;
            try std.testing.expectApproxEqAbs(exp_z, out.coords.z(v), tolerance);
        }
    }

    // QUAD9: 2 adjacent biquadratic quads on [0, 2] x [0, 1] including x^2 * y^2.
    {
        const xy = [_][2]F{
            .{ 0.0, 0.0 }, .{ 1.0, 0.0 }, .{ 1.0, 1.0 }, .{ 0.0, 1.0 },
            .{ 0.5, 0.0 }, .{ 1.0, 0.5 }, .{ 0.5, 1.0 }, .{ 0.0, 0.5 },
            .{ 0.5, 0.5 }, .{ 2.0, 0.0 }, .{ 2.0, 1.0 }, .{ 1.5, 0.0 },
            .{ 2.0, 0.5 }, .{ 1.5, 1.0 }, .{ 1.5, 0.5 },
        };
        const coords = try meshtypes.Coords.initAlloc(alloc, xy.len);
        for (xy, 0..) |p, idx| {
            const x = p[0];
            const y = p[1];
            coords.mem[idx * 3] = x;
            coords.mem[idx * 3 + 1] = y;
            coords.mem[idx * 3 + 2] = 1.0 + 2.0 * x * x - 2.5 * y * y + 4.5 * x * x * y * y;
        }
        const connect = try meshtypes.Connect.initAlloc(alloc, 2, 9);
        @memcpy(connect.getElem(0), &[_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8 });
        @memcpy(connect.getElem(1), &[_]usize{ 1, 9, 10, 2, 11, 12, 13, 5, 14 });

        const out = try subtessellateMesh(alloc, .{
            .mesh_type = .quad9,
            .subtess_divs = 4,
            .coords = coords,
            .connect = connect,
            .disp = null,
            .shaders = .{},
        }, 4);
        try std.testing.expectEqual(@as(usize, 4 * 16), out.connect.table.rows_num);
        try std.testing.expectEqual(@as(usize, 9 * 5), out.coords.mat.rows_num);
        var total_area: F = 0.0;
        for (0..out.coords.mat.rows_num) |v| {
            const x = out.coords.x(v);
            const y = out.coords.y(v);
            const exp_z = 1.0 + 2.0 * x * x - 2.5 * y * y + 4.5 * x * x * y * y;
            try std.testing.expectApproxEqAbs(exp_z, out.coords.z(v), tolerance);
        }
        for (0..out.connect.table.rows_num) |e| {
            const area = signedAreaXY(&out.coords, out.connect.getElem(e));
            try std.testing.expect(area > 0.0);
            total_area += area;
        }
        try std.testing.expectApproxEqAbs(@as(F, 2.0), total_area, tolerance);
    }
}

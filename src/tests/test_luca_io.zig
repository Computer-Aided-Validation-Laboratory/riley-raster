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
const F = luca.F;

test "Load UVMap from committed tri3 sphere fixture" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const path = "data/min/tri3_sphere200/uvs.csv";
    var uv_map = try luca.uvio.loadUVMap(allocator, io, path);
    defer uv_map.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 256), uv_map.array.dims[0]);

    // First row: 0.4, 0.4
    try std.testing.expectApproxEqAbs(@as(F, 0.4), uv_map.getU(0), 1e-8);
    try std.testing.expectApproxEqAbs(@as(F, 0.4), uv_map.getV(0), 1e-8);

    // Last row: 0.6, 0.6
    try std.testing.expectApproxEqAbs(@as(F, 0.6), uv_map.getU(255), 1e-8);
    try std.testing.expectApproxEqAbs(@as(F, 0.6), uv_map.getV(255), 1e-8);

    const uv = uv_map.getUV(0);
    try std.testing.expectApproxEqAbs(@as(F, 0.4), uv[0], 1e-8);
    try std.testing.expectApproxEqAbs(@as(F, 0.4), uv[1], 1e-8);
}

test "Load UVMap from committed tri6 sphere fixture" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const path = "data/min/tri6_sphere200/uvs.csv";
    var uv_map = try luca.uvio.loadUVMap(allocator, io, path);
    defer uv_map.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 961), uv_map.array.dims[0]);
}

test "Load UVMap from committed tri3 twoelems fixture" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const path = "data/min/tri3_twoelems/uvs.csv";
    var uv_map = try luca.uvio.loadUVMap(allocator, io, path);
    defer uv_map.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 4), uv_map.array.dims[0]);
}

test "Load UVMap from committed tri6 twoelems fixture" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const path = "data/min/tri6_twoelems/uvs.csv";
    var uv_map = try luca.uvio.loadUVMap(allocator, io, path);
    defer uv_map.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 10), uv_map.array.dims[0]);
}

test "loadMultiSimData twoelems" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const dir_paths = [_][]const u8{
        "data/min/tri3_twoelems/",
        "data/min/tri6_twoelems/",
        "data/min/quad4_twoelems/",
        "data/min/quad8_twoelems/",
        "data/min/quad9_twoelems/",
    };

    const sim_datas = try luca.meshio.loadMultiSimData(allocator, io, &dir_paths, .{});
    defer {
        for (sim_datas) |*sim_data| sim_data.deinit(allocator);
        allocator.free(sim_datas);
    }

    const expected_nodes = [_]usize{ 3, 6, 4, 8, 9 };

    for (sim_datas, 0..) |sim_data, ii| {
        try std.testing.expectEqual(@as(usize, 2), sim_data.connect.getElemsNum());
        try std.testing.expectEqual(
            expected_nodes[ii],
            sim_data.connect.getNodesPerElem(),
        );
        if (sim_data.field) |field| {
            try std.testing.expectEqual(sim_data.coords.mat.rows_num, field.getCoordN());
        } else {
            return error.TestExpectedField;
        }
    }
}

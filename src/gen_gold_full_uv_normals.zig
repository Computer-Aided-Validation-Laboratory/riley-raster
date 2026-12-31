// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
// --------------------------------------------------------------------------------------
const std = @import("std");
const fixture = @import("dev_support/fullfixtures.zig");
const suite = @import("tests/test_uv_normals.zig");

pub fn main(init: std.process.Init) !void {
    try generate(init.gpa, init.io);
}

pub fn generate(allocator: std.mem.Allocator, io: std.Io) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var scene = try fixture.prepareScene1(alloc, io);
    defer scene.deinit(alloc);
    for (std.enums.values(suite.Case)) |case| {
        const dir = try suite.goldDir(alloc, case);
        _ = try suite.render(alloc, io, &scene, case, dir);
    }
}

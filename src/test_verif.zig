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
const buildconfig = @import("riley/zig/buildconfig.zig");
const testsuites = @import("dev_support/testsuites.zig");

const solver = @import("tests/test_verif_solver.zig");
const atoc = @import("tests/test_verif_atoc.zig");
const visibility = @import("tests/test_verif_visibility.zig");
const fold_gate = @import("tests/test_verif_fold_gate.zig");
const distort_roundtrip = @import("tests/test_verif_distortion_roundtrip.zig");
const distort_oracle = @import("tests/test_verif_distortion_oracle.zig");
const multiroot = @import("tests/test_verif_multiroot.zig");

comptime {
    // Keep the framing unit tests previously reached through legacy verification.
    _ = luca.cameraframeops;
    if (buildconfig.F != f64 or buildconfig.config.simd != .on) {
        @compileError("test_verif.zig requires precision=f64 and simd=on");
    }
}

test "focused analytic verification suite" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const start = std.Io.Clock.Timestamp.now(io, .awake);
    testsuites.beginSuiteRun();

    try testsuites.printStatus(io, "\nRunning verification tests.\n\n", .{});
    try testsuites.runCase("A1 legacy element solver", allocator, io, solver.run);
    try testsuites.runCase("A2 lens reprojection", allocator, io, atoc.runLens);
    try testsuites.runCase("B silhouette and edge crossings", allocator, io, atoc.runBoundary);
    try testsuites.runCase("A1 and C material reprojection", allocator, io, atoc.runMaterial);
    try testsuites.runCase("E visibility", allocator, io, visibility.run);
    try testsuites.runCase("F solver and hull invariants", allocator, io, multiroot.run);
    try testsuites.runCase("F production strip folds", allocator, io, fold_gate.run);
    try testsuites.runCase(
        "distortion roundtrip",
        allocator,
        io,
        distort_roundtrip.run,
    );
    try testsuites.runCase(
        "distortion oracle",
        allocator,
        io,
        distort_oracle.run,
    );

    const end = std.Io.Clock.Timestamp.now(io, .awake);
    const elapsed_s = testsuites.durationToSeconds(start, end);
    try testsuites.printStatus(io, "\nVerification tests took {d:.3} seconds.\n", .{elapsed_s});
    try testsuites.finishSuiteRun(io);
}

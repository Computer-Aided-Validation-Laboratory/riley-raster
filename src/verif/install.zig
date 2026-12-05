//! Install a generated verification executable relative to the checkout root.
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.arena.allocator());
    _ = args.next();
    const source = args.next() orelse return error.MissingSourcePath;
    const destination = args.next() orelse return error.MissingDestinationPath;
    const directory = std.Io.Dir.cwd();
    try directory.createDirPath(init.io, "bin");
    _ = try directory.updateFile(init.io, source, directory, destination, .{});
}

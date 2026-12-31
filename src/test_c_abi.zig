const std = @import("std");
const c = @import("riley_c");
const abi = @import("riley/zig/c_riley.zig");

extern fn rileyTestAbiLayout(index: usize) usize;

test "C speckle constants match the Zig ABI" {
    inline for (.{
        "RILEY_SHADER_SPECKLE",
        "RILEY_SPECKLE_DISK",
        "RILEY_SPECKLE_GAUSSIAN",
        "RILEY_SPECKLE_PERLIN",
        "RILEY_SPECKLE_BITS_NONE",
        "RILEY_SPECKLE_DEFAULT_SEED",
        "RILEY_PERLIN_DEFAULT_TRANSITION_WIDTH",
    }) |name| {
        const expected = @field(abi, name);
        try std.testing.expectEqual(expected, @as(@TypeOf(expected), @field(c, name)));
    }
}

test "C compiler and Zig agree on every ABI descriptor layout" {
    var index: usize = 0;
    inline for (@typeInfo(abi).@"struct".decl_names) |name| {
        if (comptime std.mem.startsWith(u8, name, "C") and
            @TypeOf(@field(abi, name)) == type)
        {
            const T = @field(abi, name);
            try std.testing.expectEqual(@sizeOf(T), rileyTestAbiLayout(index));
            index += 1;
            try std.testing.expectEqual(@alignOf(T), rileyTestAbiLayout(index));
            index += 1;
            const info = @typeInfo(T);
            switch (info) {
                .@"struct" => |s| {
                    inline for (s.field_names) |field_name| {
                        try std.testing.expectEqual(
                            @offsetOf(T, field_name),
                            rileyTestAbiLayout(index),
                        );
                        index += 1;
                    }
                },
                .@"union" => {},
                else => unreachable,
            }
        }
    }
}

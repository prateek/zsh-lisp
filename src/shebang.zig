const std = @import("std");

pub const ShebangParts = struct {
    line: ?[]const u8,
    rest: []const u8,
};

pub fn splitShebang(source: []const u8) ShebangParts {
    if (!std.mem.startsWith(u8, source, "#!")) return .{ .line = null, .rest = source };
    const newline_index = std.mem.indexOfScalar(u8, source, '\n') orelse {
        return .{ .line = source, .rest = source[0..0] };
    };
    return .{
        .line = source[0 .. newline_index + 1],
        .rest = source[(newline_index + 1)..],
    };
}

pub fn stripShebang(source: []const u8) []const u8 {
    return splitShebang(source).rest;
}

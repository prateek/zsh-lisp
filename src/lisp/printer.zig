const std = @import("std");
const MapEntry = @import("value.zig").MapEntry;
const Value = @import("value.zig").Value;

pub fn writeValue(writer: anytype, value: Value) anyerror!void {
    switch (value) {
        .nil => try writer.writeAll("nil"),
        .boolean => |b| try writer.writeAll(if (b) "true" else "false"),
        .integer => |v| try writer.print("{d}", .{v}),
        .float => |v| {
            var buf: [std.fmt.float.min_buffer_size]u8 = undefined;
            const rendered = try std.fmt.float.render(&buf, v, .{});
            try writer.writeAll(rendered);
        },
        .string => |bytes| try writeStringLiteral(writer, bytes),
        .symbol => |name| try writer.writeAll(name),
        .keyword => |name| {
            try writer.writeByte(':');
            try writer.writeAll(name);
        },
        .list => |items| try writeListLike(writer, '(', ')', items),
        .vector => |items| try writeListLike(writer, '[', ']', items),
        .map => |entries| try writeMap(writer, entries),
        .set => |items| try writeSet(writer, items),
        .builtin => try writer.writeAll("#<builtin>"),
        .lambda => try writer.writeAll("#<fn>"),
        .macro => try writer.writeAll("#<macro>"),
    }
}

pub fn valueToStringAlloc(allocator: std.mem.Allocator, value: Value) anyerror![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();
    try writeValue(out.writer(), value);
    return out.toOwnedSlice();
}

fn writeStringLiteral(writer: anytype, bytes: []const u8) anyerror!void {
    try writer.writeByte('"');
    for (bytes) |ch| {
        switch (ch) {
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            '\\' => try writer.writeAll("\\\\"),
            '"' => try writer.writeAll("\\\""),
            else => try writer.writeByte(ch),
        }
    }
    try writer.writeByte('"');
}

fn writeListLike(writer: anytype, open: u8, close: u8, items: []const Value) anyerror!void {
    try writer.writeByte(open);
    for (items, 0..) |item, i| {
        if (i != 0) try writer.writeByte(' ');
        try writeValue(writer, item);
    }
    try writer.writeByte(close);
}

fn writeMap(writer: anytype, entries: []const MapEntry) anyerror!void {
    try writer.writeByte('{');
    for (entries, 0..) |entry, i| {
        if (i != 0) try writer.writeByte(' ');
        try writeValue(writer, entry.key);
        try writer.writeByte(' ');
        try writeValue(writer, entry.value);
    }
    try writer.writeByte('}');
}

fn writeSet(writer: anytype, items: []const Value) anyerror!void {
    try writer.writeAll("#{");
    for (items, 0..) |item, i| {
        if (i != 0) try writer.writeByte(' ');
        try writeValue(writer, item);
    }
    try writer.writeByte('}');
}

test "printer formats core values" {
    const allocator = std.testing.allocator;

    {
        const printed = try valueToStringAlloc(allocator, .nil);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("nil", printed);
    }
    {
        const printed = try valueToStringAlloc(allocator, .{ .boolean = true });
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("true", printed);
    }
    {
        const printed = try valueToStringAlloc(allocator, .{ .integer = 42 });
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("42", printed);
    }
    {
        const printed = try valueToStringAlloc(allocator, .{ .float = 1.0 });
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("1e0", printed);
    }

    {
        var v = Value{ .string = try allocator.dupe(u8, "hi\n\"there\"") };
        defer v.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, v);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("\"hi\\n\\\"there\\\"\"", printed);
    }

    {
        var sym = Value{ .symbol = try allocator.dupe(u8, "abc") };
        defer sym.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, sym);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("abc", printed);
    }

    {
        var kw = Value{ .keyword = try allocator.dupe(u8, "k") };
        defer kw.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, kw);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings(":k", printed);
    }

    {
        var items = try allocator.alloc(Value, 3);
        items[0] = .{ .symbol = try allocator.dupe(u8, "+") };
        items[1] = .{ .integer = 1 };
        items[2] = .{ .integer = 2 };
        var list = Value{ .list = items };
        defer list.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, list);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("(+ 1 2)", printed);
    }

    {
        var entries = try allocator.alloc(MapEntry, 1);
        entries[0] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "a") },
            .value = .{ .integer = 1 },
        };
        var map = Value{ .map = entries };
        defer map.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, map);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("{:a 1}", printed);
    }

    {
        var items = try allocator.alloc(Value, 2);
        items[0] = .{ .integer = 1 };
        items[1] = .{ .integer = 2 };
        var set = Value{ .set = items };
        defer set.deinit(allocator);
        const printed = try valueToStringAlloc(allocator, set);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("#{1 2}", printed);
    }
}

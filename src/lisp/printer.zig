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
        .atom => try writer.writeAll("#<atom>"),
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

    {
        const Atom = @import("value.zig").Atom;
        const atom = try Atom.create(allocator, .{ .integer = 1 });
        var atom_value = Value{ .atom = atom };
        defer atom_value.deinit(allocator);

        const printed = try valueToStringAlloc(allocator, atom_value);
        defer allocator.free(printed);
        try std.testing.expectEqualStrings("#<atom>", printed);
    }
}

fn randomIdentifierAlloc(allocator: std.mem.Allocator, random: std.Random, max_len: usize) std.mem.Allocator.Error![]u8 {
    std.debug.assert(max_len > 0);
    const len = random.uintLessThan(usize, max_len) + 1;
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);

    const first = random.uintLessThan(u8, 26);
    buf[0] = 'a' + first;

    var i: usize = 1;
    while (i < len) : (i += 1) {
        const pick = random.uintLessThan(u8, 28);
        buf[i] = switch (pick) {
            0...25 => 'a' + @as(u8, @intCast(pick)),
            26 => '_',
            27 => '-',
            else => unreachable,
        };
    }

    if (std.mem.eql(u8, buf, "nil") or std.mem.eql(u8, buf, "true") or std.mem.eql(u8, buf, "false")) {
        buf[0] = 'x';
    }

    return buf;
}

fn randomStringAlloc(allocator: std.mem.Allocator, random: std.Random, max_len: usize) std.mem.Allocator.Error![]u8 {
    const len = random.uintLessThan(usize, max_len + 1);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);

    for (buf) |*ch| {
        const pick = random.uintLessThan(u8, 12);
        ch.* = switch (pick) {
            0...6 => @as(u8, 'a') + pick,
            7 => ' ',
            8 => '\t',
            9 => '\\',
            10 => '\n',
            11 => '"',
            else => unreachable,
        };
    }

    return buf;
}

fn randomLeafValue(allocator: std.mem.Allocator, random: std.Random) std.mem.Allocator.Error!Value {
    const pick = random.uintLessThan(u8, 6);
    return switch (pick) {
        0 => .nil,
        1 => .{ .boolean = random.boolean() },
        2 => .{ .integer = @as(i64, random.int(i32)) },
        3 => blk: {
            const denom_pow = random.uintLessThan(u8, 5);
            const denom_int: i64 = @as(i64, 1) << @as(u6, @intCast(denom_pow));
            const numerator: i32 = random.int(i32);
            const value: f64 = @as(f64, @floatFromInt(numerator)) / @as(f64, @floatFromInt(denom_int));
            break :blk .{ .float = value };
        },
        4 => .{ .string = try randomStringAlloc(allocator, random, 24) },
        5 => blk: {
            const name = try randomIdentifierAlloc(allocator, random, 16);
            if (random.boolean()) {
                break :blk .{ .symbol = name };
            }
            break :blk .{ .keyword = name };
        },
        else => unreachable,
    };
}

fn randomMapKey(allocator: std.mem.Allocator, random: std.Random) std.mem.Allocator.Error!Value {
    return switch (random.uintLessThan(u8, 3)) {
        0 => .{ .keyword = try randomIdentifierAlloc(allocator, random, 12) },
        1 => .{ .symbol = try randomIdentifierAlloc(allocator, random, 12) },
        2 => .{ .integer = @as(i64, random.int(i32)) },
        else => unreachable,
    };
}

fn randomValueSliceAlloc(allocator: std.mem.Allocator, random: std.Random, depth: usize) std.mem.Allocator.Error![]Value {
    const len = random.uintLessThan(usize, 4);
    const items = try allocator.alloc(Value, len);
    var i: usize = 0;
    errdefer {
        for (items[0..i]) |*item| item.deinit(allocator);
        allocator.free(items);
    }
    while (i < len) : (i += 1) items[i] = try randomValue(allocator, random, depth);
    return items;
}

fn randomValue(allocator: std.mem.Allocator, random: std.Random, depth: usize) std.mem.Allocator.Error!Value {
    if (depth == 0) return randomLeafValue(allocator, random);

    return switch (random.uintLessThan(u8, 10)) {
        0...5 => randomLeafValue(allocator, random),
        6 => .{ .list = try randomValueSliceAlloc(allocator, random, depth - 1) },
        7 => .{ .vector = try randomValueSliceAlloc(allocator, random, depth - 1) },
        8 => blk: {
            const len = random.uintLessThan(usize, 4);
            const entries = try allocator.alloc(MapEntry, len);
            var i: usize = 0;
            errdefer {
                for (entries[0..i]) |*entry| {
                    entry.key.deinit(allocator);
                    entry.value.deinit(allocator);
                }
                allocator.free(entries);
            }
            while (i < len) : (i += 1) {
                entries[i].key = try randomMapKey(allocator, random);
                errdefer entries[i].key.deinit(allocator);
                entries[i].value = try randomValue(allocator, random, depth - 1);
            }
            break :blk .{ .map = entries };
        },
        9 => .{ .set = try randomValueSliceAlloc(allocator, random, depth - 1) },
        else => unreachable,
    };
}

test "printer and reader roundtrip (property)" {
    const allocator = std.testing.allocator;
    const Reader = @import("reader.zig").Reader;

    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();

    var i: usize = 0;
    while (i < 200) : (i += 1) {
        var value = try randomValue(allocator, random, 3);
        defer value.deinit(allocator);

        const printed = try valueToStringAlloc(allocator, value);
        defer allocator.free(printed);

        var reader = Reader.init(printed);
        const parsed_opt = try reader.readNext(allocator);
        try std.testing.expect(parsed_opt != null);
        var parsed = parsed_opt.?;
        defer parsed.deinit(allocator);
        try std.testing.expect((try reader.readNext(allocator)) == null);

        try std.testing.expect(Value.eql(value, parsed));
    }
}

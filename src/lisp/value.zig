const std = @import("std");

pub const MapEntry = struct {
    key: Value,
    value: Value,
};

pub const Value = union(enum) {
    pub const BuiltinFn = *const fn (allocator: std.mem.Allocator, args: []const Value) anyerror!Value;
    pub const CloneError = std.mem.Allocator.Error;

    nil,
    boolean: bool,
    integer: i64,
    float: f64,
    string: []u8,
    symbol: []u8,
    keyword: []u8,
    list: []Value,
    vector: []Value,
    map: []MapEntry,
    builtin: BuiltinFn,

    pub fn deinit(self: *Value, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .nil, .boolean, .integer, .float, .builtin => {},
            .string, .symbol, .keyword => |buf| allocator.free(buf),
            .list, .vector => |items| {
                for (items) |*item| item.deinit(allocator);
                allocator.free(items);
            },
            .map => |entries| {
                for (entries) |*entry| {
                    entry.key.deinit(allocator);
                    entry.value.deinit(allocator);
                }
                allocator.free(entries);
            },
        }
        self.* = .nil;
    }

    pub fn clone(self: Value, allocator: std.mem.Allocator) CloneError!Value {
        return switch (self) {
            .nil => .nil,
            .boolean => |v| .{ .boolean = v },
            .integer => |v| .{ .integer = v },
            .float => |v| .{ .float = v },
            .string => |buf| .{ .string = try allocator.dupe(u8, buf) },
            .symbol => |buf| .{ .symbol = try allocator.dupe(u8, buf) },
            .keyword => |buf| .{ .keyword = try allocator.dupe(u8, buf) },
            .list => |items| .{ .list = try cloneValues(allocator, items) },
            .vector => |items| .{ .vector = try cloneValues(allocator, items) },
            .map => |entries| .{ .map = try cloneEntries(allocator, entries) },
            .builtin => |ptr| .{ .builtin = ptr },
        };
    }

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .nil => true,
            .boolean => |av| av == b.boolean,
            .integer => |av| av == b.integer,
            .float => |av| av == b.float,
            .string => |av| std.mem.eql(u8, av, b.string),
            .symbol => |av| std.mem.eql(u8, av, b.symbol),
            .keyword => |av| std.mem.eql(u8, av, b.keyword),
            .list => |av| eqlValues(av, b.list),
            .vector => |av| eqlValues(av, b.vector),
            .map => |av| eqlEntries(av, b.map),
            .builtin => |av| av == b.builtin,
        };
    }
};

fn cloneValues(allocator: std.mem.Allocator, values: []const Value) Value.CloneError![]Value {
    const out = try allocator.alloc(Value, values.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*item| item.deinit(allocator);
        allocator.free(out);
    }
    while (i < values.len) : (i += 1) {
        out[i] = try values[i].clone(allocator);
    }

    return out;
}

fn cloneEntries(allocator: std.mem.Allocator, entries: []const MapEntry) Value.CloneError![]MapEntry {
    const out = try allocator.alloc(MapEntry, entries.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(out);
    }

    while (i < entries.len) : (i += 1) {
        var key = try entries[i].key.clone(allocator);
        errdefer key.deinit(allocator);
        const value = try entries[i].value.clone(allocator);
        out[i] = .{ .key = key, .value = value };
    }

    return out;
}

fn eqlValues(a: []const Value, b: []const Value) bool {
    if (a.len != b.len) return false;
    for (a, b) |av, bv| {
        if (!Value.eql(av, bv)) return false;
    }
    return true;
}

fn eqlEntries(a: []const MapEntry, b: []const MapEntry) bool {
    if (a.len != b.len) return false;
    for (a, b) |av, bv| {
        if (!Value.eql(av.key, bv.key)) return false;
        if (!Value.eql(av.value, bv.value)) return false;
    }
    return true;
}

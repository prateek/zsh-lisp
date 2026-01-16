const std = @import("std");

pub const MapEntry = struct {
    key: Value,
    value: Value,
};

pub const Value = union(enum) {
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

    pub fn deinit(self: *Value, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .nil, .boolean, .integer, .float => {},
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
        };
    }
};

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

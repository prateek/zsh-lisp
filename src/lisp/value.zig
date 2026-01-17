const std = @import("std");

pub const MapEntry = struct {
    key: Value,
    value: Value,
};

pub const Lambda = struct {
    allocator: std.mem.Allocator,
    ref_count: usize = 1,
    env_ptr: *anyopaque,
    env_release: *const fn (*anyopaque) void,
    params: [][]u8,
    body: []Value,

    pub fn create(
        allocator: std.mem.Allocator,
        env_ptr: *anyopaque,
        env_retain: *const fn (*anyopaque) void,
        env_release: *const fn (*anyopaque) void,
        params: []const []const u8,
        body: []const Value,
    ) !*Lambda {
        var params_list = std.array_list.Managed([]u8).init(allocator);
        errdefer {
            for (params_list.items) |param| allocator.free(param);
            params_list.deinit();
        }

        for (params) |param| {
            const owned = try allocator.dupe(u8, param);
            errdefer allocator.free(owned);
            try params_list.append(owned);
        }

        const params_owned = try params_list.toOwnedSlice();
        errdefer {
            for (params_owned) |param| allocator.free(param);
            allocator.free(params_owned);
        }

        var body_list = std.array_list.Managed(Value).init(allocator);
        errdefer {
            for (body_list.items) |*form| form.deinit(allocator);
            body_list.deinit();
        }

        for (body) |form| {
            var cloned = try form.clone(allocator);
            errdefer cloned.deinit(allocator);
            try body_list.append(cloned);
        }

        const body_owned = try body_list.toOwnedSlice();
        errdefer {
            for (body_owned) |*form| form.deinit(allocator);
            allocator.free(body_owned);
        }

        const lambda = try allocator.create(Lambda);
        errdefer allocator.destroy(lambda);

        lambda.* = .{
            .allocator = allocator,
            .ref_count = 1,
            .env_ptr = env_ptr,
            .env_release = env_release,
            .params = params_owned,
            .body = body_owned,
        };
        env_retain(env_ptr);

        return lambda;
    }

    pub fn retain(self: *Lambda) void {
        self.ref_count += 1;
    }

    pub fn release(self: *Lambda) void {
        std.debug.assert(self.ref_count > 0);
        self.ref_count -= 1;
        if (self.ref_count > 0) return;

        const allocator = self.allocator;
        const env_ptr = self.env_ptr;
        const env_release = self.env_release;

        for (self.params) |param| allocator.free(param);
        allocator.free(self.params);

        for (self.body) |*form| form.deinit(allocator);
        allocator.free(self.body);

        allocator.destroy(self);
        env_release(env_ptr);
    }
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
    set: []Value,
    builtin: BuiltinFn,
    lambda: *Lambda,
    macro: *Lambda,

    pub fn deinit(self: *Value, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .nil, .boolean, .integer, .float, .builtin => {},
            .string, .symbol, .keyword => |buf| allocator.free(buf),
            .list, .vector, .set => |items| {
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
            .lambda => |ptr| ptr.release(),
            .macro => |ptr| ptr.release(),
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
            .set => |items| .{ .set = try cloneValues(allocator, items) },
            .builtin => |ptr| .{ .builtin = ptr },
            .lambda => |ptr| blk: {
                ptr.retain();
                break :blk .{ .lambda = ptr };
            },
            .macro => |ptr| blk: {
                ptr.retain();
                break :blk .{ .macro = ptr };
            },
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
            .set => |av| eqlValues(av, b.set),
            .builtin => |av| av == b.builtin,
            .lambda => |av| av == b.lambda,
            .macro => |av| av == b.macro,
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

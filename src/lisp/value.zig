const std = @import("std");
const errors = @import("errors.zig");

pub const MapEntry = struct {
    key: Value,
    value: Value,
};

pub const Lambda = struct {
    allocator: std.mem.Allocator,
    ref_count: usize = 1,
    call_count: usize = 0,
    env_ptr: *anyopaque,
    env_release: *const fn (*anyopaque) void,
    params: [][]u8,
    body: []Value,
    compiled: ?Compiled = null,

    pub const ListKind = enum(u8) {
        call,
        quote,
        if_,
        do,
        ns,
        load,
        require,
        with_exec_stub,
        with_exec,
        def,
        deftest,
        use_fixtures,
        snapshot,
        defmacro,
        let_,
        fn_,
        macroexpand,
        run_tests,
        set_bang,
        with_pipe_stub,
        and_,
        or_,
    };

    pub const CompiledList = struct {
        kind: ListKind,
        items: []const Value,
        compiled_items: []CompiledExpr,
        head_token: ?[]const u8,
    };

    pub const CompiledMapEntry = struct {
        key: CompiledExpr,
        value: CompiledExpr,
    };

    pub const CompiledExpr = union(enum) {
        nil,
        boolean: bool,
        integer: i64,
        float: f64,
        string: []const u8,
        symbol: []const u8,
        keyword: []const u8,
        list: CompiledList,
        vector: []CompiledExpr,
        map: []CompiledMapEntry,
        set: []CompiledExpr,
        raw: *const Value,
    };

    pub const Compiled = struct {
        arena: std.heap.ArenaAllocator,
        body: []CompiledExpr,

        pub fn deinit(self: *Compiled) void {
            self.arena.deinit();
            self.* = undefined;
        }
    };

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

        if (self.compiled) |*compiled| {
            compiled.deinit();
            self.compiled = null;
        }

        for (self.params) |param| allocator.free(param);
        allocator.free(self.params);

        for (self.body) |*form| form.deinit(allocator);
        allocator.free(self.body);

        allocator.destroy(self);
        env_release(env_ptr);
    }
};

pub const Atom = struct {
    allocator: std.mem.Allocator,
    ref_count: usize = 1,
    mutex: std.Thread.Mutex = .{},
    version: usize = 0,
    value: Value,

    pub fn create(allocator: std.mem.Allocator, initial: Value) !*Atom {
        const atom = try allocator.create(Atom);
        errdefer allocator.destroy(atom);

        var value = try initial.clone(allocator);
        errdefer value.deinit(allocator);

        atom.* = .{
            .allocator = allocator,
            .ref_count = 1,
            .mutex = .{},
            .version = 0,
            .value = value,
        };
        return atom;
    }

    pub fn retain(self: *Atom) void {
        self.ref_count += 1;
    }

    pub fn release(self: *Atom) void {
        std.debug.assert(self.ref_count > 0);
        self.ref_count -= 1;
        if (self.ref_count > 0) return;

        const allocator = self.allocator;
        self.value.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn derefClone(self: *Atom, allocator: std.mem.Allocator) Value.CloneError!Value {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.value.clone(allocator);
    }

    pub fn reset(self: *Atom, new_value: Value) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        var owned = try new_value.clone(self.allocator);
        errdefer owned.deinit(self.allocator);

        self.value.deinit(self.allocator);
        self.value = owned;
        self.version += 1;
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
    atom: *Atom,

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
            .atom => |ptr| ptr.release(),
        }
        self.* = .nil;
    }

    pub fn clone(self: Value, allocator: std.mem.Allocator) CloneError!Value {
        return switch (self) {
            .nil => .nil,
            .boolean => |v| .{ .boolean = v },
            .integer => |v| .{ .integer = v },
            .float => |v| .{ .float = v },
            .string => |buf| blk: {
                const owned = try allocator.dupe(u8, buf);
                errors.propagateSpanForClone(allocator, buf, owned);
                break :blk .{ .string = owned };
            },
            .symbol => |buf| blk: {
                const owned = try allocator.dupe(u8, buf);
                errors.propagateSpanForClone(allocator, buf, owned);
                break :blk .{ .symbol = owned };
            },
            .keyword => |buf| blk: {
                const owned = try allocator.dupe(u8, buf);
                errors.propagateSpanForClone(allocator, buf, owned);
                break :blk .{ .keyword = owned };
            },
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
            .atom => |ptr| blk: {
                ptr.retain();
                break :blk .{ .atom = ptr };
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
            .map => |av| eqlMap(av, b.map),
            .set => |av| eqlSet(av, b.set),
            .builtin => |av| av == b.builtin,
            .lambda => |av| av == b.lambda,
            .macro => |av| av == b.macro,
            .atom => |av| av == b.atom,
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

fn eqlSet(a: []const Value, b: []const Value) bool {
    for (a, 0..) |av, idx| {
        if (sliceContainsValue(a[0..idx], av)) continue;
        if (!sliceContainsValue(b, av)) return false;
    }

    for (b, 0..) |bv, idx| {
        if (sliceContainsValue(b[0..idx], bv)) continue;
        if (!sliceContainsValue(a, bv)) return false;
    }

    return true;
}

fn sliceContainsValue(haystack: []const Value, needle: Value) bool {
    for (haystack) |candidate| {
        if (Value.eql(candidate, needle)) return true;
    }
    return false;
}

fn eqlMap(a: []const MapEntry, b: []const MapEntry) bool {
    var i = a.len;
    while (i > 0) {
        i -= 1;
        const key = a[i].key;
        if (entriesContainKey(a[(i + 1)..], key)) continue;

        const value_b = mapLastValue(b, key) orelse return false;
        if (!Value.eql(a[i].value, value_b)) return false;
    }

    var j = b.len;
    while (j > 0) {
        j -= 1;
        const key = b[j].key;
        if (entriesContainKey(b[(j + 1)..], key)) continue;

        if (mapLastValue(a, key) == null) return false;
    }

    return true;
}

fn entriesContainKey(entries: []const MapEntry, needle: Value) bool {
    for (entries) |entry| {
        if (Value.eql(entry.key, needle)) return true;
    }
    return false;
}

fn mapLastValue(entries: []const MapEntry, needle: Value) ?Value {
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const entry = entries[i];
        if (Value.eql(entry.key, needle)) return entry.value;
    }
    return null;
}

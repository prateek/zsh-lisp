const std = @import("std");
const Value = @import("value.zig").Value;

pub const Env = struct {
    allocator: std.mem.Allocator,
    parent: ?*Env,
    bindings: std.StringHashMapUnmanaged(Value) = .empty,
    owned_keys: std.ArrayListUnmanaged([]u8) = .empty,
    ref_count: usize = 1,

    pub fn create(allocator: std.mem.Allocator, parent: ?*Env) !*Env {
        const env = try allocator.create(Env);
        env.* = .{
            .allocator = allocator,
            .parent = parent,
            .bindings = .empty,
            .owned_keys = .empty,
            .ref_count = 1,
        };
        if (parent) |p| p.retain();
        return env;
    }

    pub fn retain(self: *Env) void {
        self.ref_count += 1;
    }

    pub fn release(self: *Env) void {
        std.debug.assert(self.ref_count > 0);
        self.ref_count -= 1;
        if (self.ref_count > 0) return;

        const allocator = self.allocator;
        const parent = self.parent;

        self.clearBindings();
        if (parent) |p| p.release();
        allocator.destroy(self);
    }

    pub fn deinit(self: *Env) void {
        self.release();
    }

    pub fn teardown(self: *Env) void {
        self.clearBindings();
        self.release();
    }

    pub fn get(self: *const Env, name: []const u8) ?Value {
        if (self.bindings.get(name)) |v| return v;
        const parent = self.parent orelse return null;
        return parent.get(name);
    }

    pub fn ensureTotalCapacity(self: *Env, capacity: usize) !void {
        try self.bindings.ensureTotalCapacity(self.allocator, @intCast(capacity));
    }

    pub fn set(self: *Env, name: []const u8, value: Value) !void {
        var value_clone = try value.clone(self.allocator);
        errdefer value_clone.deinit(self.allocator);

        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value_clone;
            return;
        }

        try self.owned_keys.ensureUnusedCapacity(self.allocator, 1);
        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, value_clone);
        self.owned_keys.appendAssumeCapacity(key);
    }

    /// Like `set`, but takes ownership of `value` without cloning it.
    pub fn setOwned(self: *Env, name: []const u8, value: Value) !void {
        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value;
            return;
        }

        var owned = value;
        errdefer owned.deinit(self.allocator);

        try self.owned_keys.ensureUnusedCapacity(self.allocator, 1);
        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, owned);
        self.owned_keys.appendAssumeCapacity(key);
    }

    pub fn setStatic(self: *Env, comptime name: []const u8, value: Value) !void {
        var value_clone = try value.clone(self.allocator);
        errdefer value_clone.deinit(self.allocator);

        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value_clone;
            return;
        }

        try self.bindings.put(self.allocator, name, value_clone);
    }

    /// Like `setOwned`, but stores `name` without duplicating it (intended for string literals / static names).
    pub fn setOwnedStatic(self: *Env, comptime name: []const u8, value: Value) !void {
        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value;
            return;
        }

        var owned = value;
        errdefer owned.deinit(self.allocator);

        try self.bindings.put(self.allocator, name, owned);
    }

    /// Like `setOwned`, but returns the previous value (caller owns it and must `deinit` it with this Env's allocator).
    pub fn replaceOwned(self: *Env, name: []const u8, value: Value) !Value {
        if (self.bindings.getEntry(name)) |entry| {
            const old = entry.value_ptr.*;
            entry.value_ptr.* = value;
            return old;
        }

        var owned = value;
        errdefer owned.deinit(self.allocator);

        try self.owned_keys.ensureUnusedCapacity(self.allocator, 1);
        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, owned);
        self.owned_keys.appendAssumeCapacity(key);
        return .nil;
    }

    fn clearBindings(self: *Env) void {
        var it = self.bindings.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.bindings.deinit(self.allocator);
        self.bindings = .empty;

        for (self.owned_keys.items) |key| self.allocator.free(key);
        self.owned_keys.deinit(self.allocator);
        self.owned_keys = .empty;
    }
};

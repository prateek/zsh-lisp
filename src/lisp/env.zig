const std = @import("std");
const Value = @import("value.zig").Value;

pub const Env = struct {
    allocator: std.mem.Allocator,
    parent: ?*Env,
    bindings: std.StringHashMapUnmanaged(Value) = .empty,
    ref_count: usize = 1,

    pub fn create(allocator: std.mem.Allocator, parent: ?*Env) !*Env {
        const env = try allocator.create(Env);
        env.* = .{
            .allocator = allocator,
            .parent = parent,
            .bindings = .empty,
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

    pub fn set(self: *Env, name: []const u8, value: Value) !void {
        var value_clone = try value.clone(self.allocator);
        errdefer value_clone.deinit(self.allocator);

        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value_clone;
            return;
        }

        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, value_clone);
    }

    /// Like `set`, but takes ownership of `value` without cloning it.
    pub fn setOwned(self: *Env, name: []const u8, value: Value) !void {
        if (self.bindings.getEntry(name)) |entry| {
            entry.value_ptr.deinit(self.allocator);
            entry.value_ptr.* = value;
            return;
        }

        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, value);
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

        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.bindings.put(self.allocator, key, owned);
        return .nil;
    }

    fn clearBindings(self: *Env) void {
        var it = self.bindings.iterator();
        while (it.next()) |entry| {
            self.allocator.free(@constCast(entry.key_ptr.*));
            entry.value_ptr.deinit(self.allocator);
        }
        self.bindings.deinit(self.allocator);
        self.bindings = .empty;
    }
};

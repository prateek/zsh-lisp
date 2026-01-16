const std = @import("std");
const Value = @import("value.zig").Value;

pub const Env = struct {
    allocator: std.mem.Allocator,
    parent: ?*const Env,
    bindings: std.StringHashMapUnmanaged(Value) = .empty,

    pub fn init(allocator: std.mem.Allocator, parent: ?*const Env) Env {
        return .{
            .allocator = allocator,
            .parent = parent,
        };
    }

    pub fn deinit(self: *Env) void {
        var it = self.bindings.iterator();
        while (it.next()) |entry| {
            self.allocator.free(@constCast(entry.key_ptr.*));
            entry.value_ptr.deinit(self.allocator);
        }
        self.bindings.deinit(self.allocator);
        self.* = undefined;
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
};


const std = @import("std");

const lisp = @import("lisp.zig");
const shebang = @import("shebang.zig");
const errors = @import("lisp/errors.zig");

const max_source_bytes = 16 * 1024 * 1024;

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    env: *lisp.Env,

    pub fn init(allocator: std.mem.Allocator) !Runtime {
        const env = try lisp.initCoreEnv(allocator);
        return .{ .allocator = allocator, .env = env };
    }

    pub fn deinit(self: *Runtime) void {
        self.env.deinit();
        self.* = undefined;
    }

    pub fn setArgs(self: *Runtime, args: []const []const u8) std.mem.Allocator.Error!void {
        const allocator = self.allocator;
        const items = try allocator.alloc(lisp.Value, args.len);
        var i: usize = 0;
        errdefer {
            for (items[0..i]) |*item| item.deinit(allocator);
            allocator.free(items);
        }

        for (args) |arg| {
            const owned = try allocator.dupe(u8, arg);
            items[i] = .{ .string = owned };
            i += 1;
        }

        var old = try self.env.replaceOwned("*args*", .{ .vector = items });
        old.deinit(allocator);
    }

    pub fn evalSource(self: *Runtime, source_path: ?[]const u8, source: []const u8) anyerror!lisp.Value {
        const allocator = self.allocator;
        const parts = shebang.splitShebang(source);
        const base_offset: usize = if (parts.line) |line| line.len else 0;

        const prev_parse_ctx = errors.setSourceContext(.{
            .source_path = source_path,
            .source = source,
            .base_offset = base_offset,
            .source_map = null,
        });
        defer _ = errors.setSourceContext(prev_parse_ctx);

        const stat = if (source_path) |path| std.fs.cwd().statFile(path) catch null else null;
        const mtime: i64 = if (stat) |s| @intCast(s.mtime) else 0;

        var parsed = try lisp.readAllWithSourceMapCached(allocator, std.fs.cwd(), source_path, parts.rest, .{
            .source_len = @intCast(source.len),
            .source_mtime = mtime,
            .base_offset = @intCast(base_offset),
        }, null);
        defer parsed.source_map.deinit(allocator);

        const prev_ctx = errors.setSourceContext(.{
            .source_path = source_path,
            .source = source,
            .base_offset = base_offset,
            .source_map = &parsed.source_map,
        });
        defer _ = errors.setSourceContext(prev_ctx);

        const forms = parsed.forms;
        defer {
            for (forms) |*form| form.deinit(allocator);
            allocator.free(forms);
        }

        return evalForms(allocator, self.env, forms);
    }

    pub fn evalFile(self: *Runtime, path: []const u8) anyerror!lisp.Value {
        const allocator = self.allocator;
        const abs_path = try std.fs.cwd().realpathAlloc(allocator, path);
        defer allocator.free(abs_path);

        try lisp.setLoadDirFromPath(allocator, self.env, abs_path);

        const stat = try std.fs.cwd().statFile(abs_path);
        const mtime: i64 = @intCast(stat.mtime);
        if (try lisp.readCacheForFileAlloc(allocator, std.fs.cwd(), abs_path, stat.size, mtime, null)) |cached_const| {
            var cached = cached_const;
            defer {
                for (cached.forms) |*form| form.deinit(allocator);
                allocator.free(cached.forms);
                cached.source_map.deinit(allocator);
            }

            const prev_ctx = errors.setSourceContext(.{
                .source_path = abs_path,
                .source = null,
                .base_offset = cached.base_offset,
                .source_map = &cached.source_map,
            });
            defer _ = errors.setSourceContext(prev_ctx);

            return evalForms(allocator, self.env, cached.forms);
        }

        const source = try std.fs.cwd().readFileAlloc(allocator, abs_path, max_source_bytes);
        defer allocator.free(source);

        return self.evalSource(abs_path, source);
    }

    pub fn lookup(self: *Runtime, name: []const u8) anyerror!?lisp.Value {
        const bound = self.env.get(name) orelse return null;
        return try bound.clone(self.allocator);
    }

    pub fn callNamed(self: *Runtime, name: []const u8, args: []const lisp.Value) anyerror!lisp.Value {
        const pushed = errors.pushTraceFrame(name, null);
        defer if (pushed) errors.popTraceFrame();
        errdefer errors.captureTraceIfEmpty();

        const callee = self.env.get(name) orelse return errors.failUnboundSymbol(name);
        return self.callValue(name, callee, args);
    }

    pub fn callValue(self: *Runtime, callee_name: ?[]const u8, callee: lisp.Value, args: []const lisp.Value) anyerror!lisp.Value {
        return switch (callee) {
            .builtin => |func| try func(self.allocator, args),
            .lambda, .macro => |func| try lisp.callLambda(self.allocator, callee_name, func, args),
            else => error.NotCallable,
        };
    }

    pub fn formatErrorAlloc(self: *Runtime, err: anyerror) std.mem.Allocator.Error![]u8 {
        var out: std.io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        lisp.writeError(&out.writer, err) catch return error.OutOfMemory;
        return try out.toOwnedSlice();
    }
};

fn evalForms(allocator: std.mem.Allocator, env: *lisp.Env, forms: []const lisp.Value) anyerror!lisp.Value {
    var last: lisp.Value = .nil;
    errdefer last.deinit(allocator);

    for (forms) |form| {
        const next = try lisp.eval(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }

    return last;
}

test "Runtime evaluates source (ignores shebang) and can call functions" {
    const allocator = std.testing.allocator;

    var runtime = try Runtime.init(allocator);
    defer runtime.deinit();

    {
        var out = try runtime.evalSource(null, "#!/usr/bin/env zsh-lisp\n(+ 1 2)\n");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        const args = [_]lisp.Value{ .{ .integer = 40 }, .{ .integer = 2 } };
        var out = try runtime.callNamed("+", &args);
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }

    {
        var out = try runtime.evalSource(null, "(def! add2 (fn* [x] (+ x 2)))\n");
        defer out.deinit(allocator);
    }

    {
        const args = [_]lisp.Value{.{ .integer = 40 }};
        var out = try runtime.callNamed("add2", &args);
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

test "Runtime.evalFile reads files and sets load dir for relative load" {
    const allocator = std.testing.allocator;

    var runtime = try Runtime.init(allocator);
    defer runtime.deinit();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("a");
    try tmp.dir.writeFile(.{ .sub_path = "a/nested.zl", .data = "42\n" });
    try tmp.dir.writeFile(.{ .sub_path = "a/main.zl", .data = "(load \"nested.zl\")\n" });

    const main_path = try tmp.dir.realpathAlloc(allocator, "a/main.zl");
    defer allocator.free(main_path);

    var out = try runtime.evalFile(main_path);
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), out.integer);
}

test "Runtime.formatErrorAlloc returns friendly diagnostics" {
    const allocator = std.testing.allocator;

    var runtime = try Runtime.init(allocator);
    defer runtime.deinit();

    _ = runtime.callNamed("does-not-exist", &.{}) catch |err| {
        try std.testing.expectEqualStrings("UnboundSymbol", @errorName(err));

        const msg = try runtime.formatErrorAlloc(err);
        defer allocator.free(msg);
        try std.testing.expect(std.mem.containsAtLeast(u8, msg, 1, "Unbound symbol"));
        return;
    };

    try std.testing.expect(false);
}

test "Runtime.callNamed reports arity errors with callee name" {
    const allocator = std.testing.allocator;

    var runtime = try Runtime.init(allocator);
    defer runtime.deinit();

    {
        var out = try runtime.evalSource(null, "(def! add2 (fn* [x] (+ x 2)))\n");
        defer out.deinit(allocator);
    }

    _ = runtime.callNamed("add2", &.{}) catch |err| {
        try std.testing.expectEqualStrings("ExpectedArity", @errorName(err));

        const msg = try runtime.formatErrorAlloc(err);
        defer allocator.free(msg);
        try std.testing.expect(std.mem.containsAtLeast(u8, msg, 1, "Wrong number of args for add2"));
        return;
    };

    try std.testing.expect(false);
}

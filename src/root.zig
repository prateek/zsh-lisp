//! Core library for zsh-lisp.
const std = @import("std");
const builtin = @import("builtin");

pub const lisp = @import("lisp.zig");
pub const shebang = @import("shebang.zig");
pub const shell_backend = @import("shell_backend.zig");
pub const runtime = @import("runtime.zig");
pub const Runtime = runtime.Runtime;

pub const ExecStdin = union(enum) {
    none,
    bytes: []const u8,
    file: []const u8,
};

pub const ExecOptions = struct {
    max_output_bytes: usize = 1024 * 1024,
    cwd: ?[]const u8 = null,
    env_map: ?*const std.process.EnvMap = null,
    stdin: ExecStdin = .none,
};

pub const ExecResult = struct {
    term: std.process.Child.Term,
    stdout: []u8,
    stderr: []u8,
    duration_ms: u64,

    pub fn deinit(self: *ExecResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }

    pub fn exitCode(self: ExecResult) ?u8 {
        return switch (self.term) {
            .Exited => |code| code,
            else => null,
        };
    }

    pub fn signal(self: ExecResult) ?u32 {
        return switch (self.term) {
            .Signal => |sig| sig,
            .Stopped => |sig| sig,
            else => null,
        };
    }
};

pub fn exec(allocator: std.mem.Allocator, argv: []const []const u8, options: ExecOptions) !ExecResult {
    if (argv.len == 0) return error.EmptyArgv;

    var timer = try std.time.Timer.start();
    if (options.stdin == .none) {
        const run_result = try std.process.Child.run(.{
            .allocator = allocator,
            .argv = argv,
            .cwd = options.cwd,
            .env_map = options.env_map,
            .max_output_bytes = options.max_output_bytes,
        });

        return .{
            .term = run_result.term,
            .stdout = run_result.stdout,
            .stderr = run_result.stderr,
            .duration_ms = timer.read() / std.time.ns_per_ms,
        };
    }

    if (builtin.single_threaded) return error.StdinUnsupported;

    var stdout: std.ArrayList(u8) = .empty;
    defer stdout.deinit(allocator);

    var stderr: std.ArrayList(u8) = .empty;
    defer stderr.deinit(allocator);

    var child = std.process.Child.init(argv, allocator);
    child.stdin_behavior = .Pipe;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    child.cwd = options.cwd;
    child.env_map = options.env_map;

    try child.spawn();

    var stdin_thread_joined = false;
    var has_stdin_thread = false;
    var stdin_thread: std.Thread = undefined;
    var stdin_writer: StdinWriter = undefined;

    errdefer {
        _ = child.kill() catch {};
        if (has_stdin_thread and !stdin_thread_joined) stdin_thread.join();
        _ = child.wait() catch {};
    }

    var stdin_file = child.stdin orelse return error.ChildStdinUnavailable;
    child.stdin = null;
    errdefer stdin_file.close();

    stdin_writer = switch (options.stdin) {
        .bytes => |bytes| .{
            .dst = stdin_file,
            .src = .{ .bytes = bytes },
        },
        .file => |path| blk: {
            var src_file = try openInputFile(options.cwd, path);
            errdefer src_file.close();
            break :blk .{
                .dst = stdin_file,
                .src = .{ .file = src_file },
            };
        },
        .none => unreachable,
    };

    stdin_thread = try std.Thread.spawn(.{}, StdinWriter.threadMain, .{&stdin_writer});
    has_stdin_thread = true;

    try child.collectOutput(allocator, &stdout, &stderr, options.max_output_bytes);

    stdin_thread.join();
    stdin_thread_joined = true;

    if (stdin_writer.err) |err| return err;

    return .{
        .term = try child.wait(),
        .stdout = try stdout.toOwnedSlice(allocator),
        .stderr = try stderr.toOwnedSlice(allocator),
        .duration_ms = timer.read() / std.time.ns_per_ms,
    };
}

fn openInputFile(cwd: ?[]const u8, path: []const u8) !std.fs.File {
    if (std.fs.path.isAbsolute(path)) {
        return try std.fs.openFileAbsolute(path, .{});
    }

    if (cwd) |cwd_path| {
        var dir: std.fs.Dir = if (std.fs.path.isAbsolute(cwd_path))
            try std.fs.openDirAbsolute(cwd_path, .{})
        else
            try std.fs.cwd().openDir(cwd_path, .{});
        defer dir.close();

        return try dir.openFile(path, .{});
    }

    return try std.fs.cwd().openFile(path, .{});
}

const StdinWriter = struct {
    dst: std.fs.File,
    src: Source,
    err: ?anyerror = null,

    const Source = union(enum) {
        bytes: []const u8,
        file: std.fs.File,
    };

    fn threadMain(self: *StdinWriter) void {
        defer self.dst.close();
        switch (self.src) {
            .bytes => |bytes| {
                self.dst.writeAll(bytes) catch |err| {
                    if (err != error.BrokenPipe) self.err = err;
                };
            },
            .file => |src_file| {
                var src = src_file;
                defer src.close();

                var buf: [32 * 1024]u8 = undefined;
                while (true) {
                    const n = src.read(buf[0..]) catch |err| {
                        self.err = err;
                        break;
                    };
                    if (n == 0) break;
                    self.dst.writeAll(buf[0..n]) catch |err| {
                        if (err != error.BrokenPipe) self.err = err;
                        break;
                    };
                }
            },
        }
    }
};

test "exec captures stdout and exit status" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    var result = try exec(
        allocator,
        &[_][]const u8{ "/bin/echo", "hello" },
        .{ .max_output_bytes = 16 * 1024 },
    );
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(?u8, 0), result.exitCode());
    try std.testing.expect(result.signal() == null);
    try std.testing.expect(std.mem.eql(u8, result.stdout, "hello\n"));
    try std.testing.expectEqualSlices(u8, "", result.stderr);
}

test "exec writes stdin when provided" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    var result = try exec(
        allocator,
        &[_][]const u8{"/bin/cat"},
        .{
            .max_output_bytes = 16 * 1024,
            .stdin = .{ .bytes = "hello\n" },
        },
    );
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(?u8, 0), result.exitCode());
    try std.testing.expectEqualStrings("hello\n", result.stdout);
    try std.testing.expectEqualStrings("", result.stderr);
}

test "exec streams stdin from file when provided" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "in.txt", .data = "hello\n" });

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);

    var result = try exec(allocator, &[_][]const u8{"/bin/cat"}, .{
        .max_output_bytes = 16 * 1024,
        .cwd = cwd_abs,
        .stdin = .{ .file = "in.txt" },
    });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(?u8, 0), result.exitCode());
    try std.testing.expectEqualStrings("hello\n", result.stdout);
    try std.testing.expectEqualStrings("", result.stderr);
}

test "exec errors when stdout exceeds max_output_bytes" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var result = exec(
        allocator,
        &[_][]const u8{ "/usr/bin/head", "-c", "2048", "/dev/zero" },
        .{ .max_output_bytes = 1024 },
    ) catch |err| {
        try std.testing.expectEqualStrings("StdoutStreamTooLong", @errorName(err));
        return;
    };
    defer result.deinit(allocator);

    try std.testing.expect(false);
}

test "exec returns non-zero exit code" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    var result = try exec(allocator, &[_][]const u8{"/usr/bin/false"}, .{ .max_output_bytes = 16 * 1024 });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(?u8, 1), result.exitCode());
}

test "exec sets cwd" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);

    const expected = try std.fmt.allocPrint(allocator, "{s}\n", .{cwd_abs});
    defer allocator.free(expected);

    var result = try exec(allocator, &[_][]const u8{"/bin/pwd"}, .{ .max_output_bytes = 16 * 1024, .cwd = cwd_abs });
    defer result.deinit(allocator);

    try std.testing.expectEqualStrings(expected, result.stdout);
}

test "exec sets env var" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var env_map = try std.process.getEnvMap(allocator);
    defer env_map.deinit();

    try env_map.put("ZSH_LISP_TEST_FOO", "bar");

    var result = try exec(allocator, &[_][]const u8{"/usr/bin/env"}, .{
        .max_output_bytes = 64 * 1024,
        .env_map = &env_map,
    });
    defer result.deinit(allocator);

    try std.testing.expect(std.mem.containsAtLeast(u8, result.stdout, 1, "ZSH_LISP_TEST_FOO=bar\n"));
}

fn evalOne(allocator: std.mem.Allocator, env: *lisp.Env, source: []const u8) !lisp.Value {
    const forms = try lisp.readAll(allocator, source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    var last: lisp.Value = .nil;
    errdefer last.deinit(allocator);

    for (forms) |form| {
        const next = try lisp.eval(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }

    return last;
}

test "load resolves relative paths against __zsh_lisp_load_dir__" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try lisp.initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("a");
    try tmp.dir.makePath("b");

    try tmp.dir.writeFile(.{ .sub_path = "a/nested.zl", .data = "42\n" });
    try tmp.dir.writeFile(.{ .sub_path = "a/lib.zl", .data = "(load \"nested.zl\")\n" });
    try tmp.dir.writeFile(.{ .sub_path = "b/main.zl", .data = "nil\n" });

    const main_path = try tmp.dir.realpathAlloc(allocator, "b/main.zl");
    defer allocator.free(main_path);
    try lisp.setLoadDirFromPath(allocator, env, main_path);

    var out = try evalOne(allocator, env, "(load \"../a/lib.zl\")");
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), out.integer);
}

test "require loads a file once and returns nil" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try lisp.initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "nil\n" });
    const main_path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(main_path);
    try lisp.setLoadDirFromPath(allocator, env, main_path);

    const marker_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "marker.txt" });
    defer allocator.free(marker_path);
    try tmp.dir.writeFile(.{ .sub_path = "marker.txt", .data = "" });

    const lib_source = try std.fmt.allocPrint(
        allocator,
        "(exec {{:stdout {{:file \"{s}\" :append true}}}} \"/bin/echo\" \"loaded\")\n",
        .{marker_path},
    );
    defer allocator.free(lib_source);
    try tmp.dir.writeFile(.{ .sub_path = "lib.zl", .data = lib_source });

    {
        var out = try evalOne(allocator, env, "(require \"lib.zl\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(require \"./lib.zl\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    const contents = try tmp.dir.readFileAlloc(allocator, "marker.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("loaded\n", contents);
}

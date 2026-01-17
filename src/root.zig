//! Core library for zsh-lisp.
const std = @import("std");
const builtin = @import("builtin");

pub const lisp = @import("lisp.zig");
pub const shebang = @import("shebang.zig");

pub const ExecOptions = struct {
    max_output_bytes: usize = 1024 * 1024,
    cwd: ?[]const u8 = null,
    env_map: ?*const std.process.EnvMap = null,
    stdin: ?[]const u8 = null,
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
    if (options.stdin == null) {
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

    stdin_writer = .{
        .file = stdin_file,
        .bytes = options.stdin.?,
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

const StdinWriter = struct {
    file: std.fs.File,
    bytes: []const u8,
    err: ?anyerror = null,

    fn threadMain(self: *StdinWriter) void {
        self.file.writeAll(self.bytes) catch |err| {
            if (err != error.BrokenPipe) self.err = err;
        };
        self.file.close();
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
            .stdin = "hello\n",
        },
    );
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

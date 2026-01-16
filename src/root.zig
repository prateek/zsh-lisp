//! Core library for zsh-lisp.
const std = @import("std");
const builtin = @import("builtin");

pub const lisp = @import("lisp.zig");

pub const ExecOptions = struct {
    max_output_bytes: usize = 1024 * 1024,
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
    const run_result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
        .max_output_bytes = options.max_output_bytes,
    });

    return .{
        .term = run_result.term,
        .stdout = run_result.stdout,
        .stderr = run_result.stderr,
        .duration_ms = timer.read() / std.time.ns_per_ms,
    };
}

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

test "exec returns non-zero exit code" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    var result = try exec(allocator, &[_][]const u8{ "/usr/bin/false" }, .{ .max_output_bytes = 16 * 1024 });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(?u8, 1), result.exitCode());
}

const std = @import("std");
const zsh_lisp = @import("zsh_lisp");

const help =
    \\zsh-lisp (prototype)
    \\
    \\Usage:
    \\  zsh-lisp exec -- <cmd> [args...]
    \\
    \\Notes:
    \\  - `exec` prints a JSON object with stdout/stderr (UTF-8 when valid, plus base64).
    \\  - The zsh-lisp process exits with the same code as the child process.
    \\
;

pub fn main() u8 {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args_z = std.process.argsAlloc(allocator) catch return 1;
    defer std.process.argsFree(allocator, args_z);

    if (args_z.len < 2) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const subcommand = argSlice(args_z[1]);
    if (std.mem.eql(u8, subcommand, "-h") or std.mem.eql(u8, subcommand, "--help")) {
        writeHelp(std.fs.File.stdout()) catch {};
        return 0;
    }

    if (std.mem.eql(u8, subcommand, "exec")) {
        return runExec(allocator, args_z);
    }

    writeHelp(std.fs.File.stderr()) catch {};
    return 2;
}

fn writeHelp(file: std.fs.File) !void {
    var buffer: [4096]u8 = undefined;
    var file_writer = file.writer(&buffer);
    const writer = &file_writer.interface;
    try writer.writeAll(help);
    try writer.flush();
}

fn runExec(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var cmd_start: usize = 2;
    if (args_z.len >= 3 and std.mem.eql(u8, argSlice(args_z[2]), "--")) {
        cmd_start = 3;
    }
    if (args_z.len <= cmd_start) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const argv = allocator.alloc([]const u8, args_z.len - cmd_start) catch return 1;
    defer allocator.free(argv);
    for (argv, 0..) |*slot, i| {
        slot.* = argSlice(args_z[cmd_start + i]);
    }

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var result = zsh_lisp.exec(allocator, argv, .{}) catch |err| {
        writeJsonError(stdout, @errorName(err)) catch {};
        return 1;
    };
    defer result.deinit(allocator);

    const out_utf8: ?[]const u8 = if (std.unicode.utf8ValidateSlice(result.stdout)) result.stdout else null;
    const err_utf8: ?[]const u8 = if (std.unicode.utf8ValidateSlice(result.stderr)) result.stderr else null;

    const out_b64 = base64Alloc(allocator, result.stdout) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(out_b64);
    const err_b64 = base64Alloc(allocator, result.stderr) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(err_b64);

    const Payload = struct {
        exit: ?u8,
        signal: ?u32,
        duration_ms: u64,
        out: ?[]const u8,
        out_b64: []const u8,
        err: ?[]const u8,
        err_b64: []const u8,
    };

    const payload: Payload = .{
        .exit = result.exitCode(),
        .signal = result.signal(),
        .duration_ms = result.duration_ms,
        .out = out_utf8,
        .out_b64 = out_b64,
        .err = err_utf8,
        .err_b64 = err_b64,
    };

    std.json.Stringify.value(payload, .{}, stdout) catch return 1;
    stdout.writeByte('\n') catch return 1;
    stdout.flush() catch return 1;

    return childExitCode(payload);
}

fn base64Alloc(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const size = encoder.calcSize(bytes.len);
    const buf = try allocator.alloc(u8, size);
    _ = encoder.encode(buf, bytes);
    return buf;
}

fn childExitCode(payload: anytype) u8 {
    if (payload.exit) |code| return code;
    if (payload.signal) |sig| {
        const code: u32 = 128 + sig;
        if (code > std.math.maxInt(u8)) return std.math.maxInt(u8);
        return @intCast(code);
    }
    return 1;
}

fn writeJsonError(stdout: *std.io.Writer, error_name: []const u8) !void {
    const payload = .{ .@"error" = error_name };
    try std.json.Stringify.value(payload, .{}, stdout);
    try stdout.writeByte('\n');
    try stdout.flush();
}

fn argSlice(arg_z: [:0]const u8) []const u8 {
    return arg_z[0..arg_z.len];
}

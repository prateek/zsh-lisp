const std = @import("std");
const zsh_lisp = @import("zsh_lisp");

const help =
    \\zsh-lisp (prototype)
    \\
    \\Usage:
    \\  zsh-lisp exec [--cwd <dir>] [--env <KEY=VALUE>]... -- <cmd> [args...]
    \\  zsh-lisp exec --shell [--cwd <dir>] [--env <KEY=VALUE>]... -- <cmdline> [args...]
    \\  zsh-lisp check <file>
    \\  zsh-lisp fmt [<file>]
    \\  zsh-lisp run <file>
    \\  zsh-lisp test <file>
    \\  zsh-lisp repl
    \\
    \\Notes:
    \\  - `exec` prints a JSON object with stdout/stderr (UTF-8 when valid, plus base64).
    \\  - For `exec`, zsh-lisp exits with the child process’s code.
    \\  - `exec --shell` runs `zsh -f -o pipefail -c <cmdline>` with `$0` set to `zsh-lisp` (args start at `$1`).
    \\  - `fmt` prints formatted source to stdout.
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

    if (std.mem.eql(u8, subcommand, "check")) {
        return runCheck(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "fmt")) {
        return runFmt(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "run")) {
        return runScript(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "test")) {
        return runTest(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "repl")) {
        return runRepl(allocator);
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

fn usageError() u8 {
    writeHelp(std.fs.File.stderr()) catch {};
    return 2;
}

fn runExec(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var env_map: std.process.EnvMap = undefined;
    var has_env_map = false;
    defer if (has_env_map) env_map.deinit();

    var exec_options: zsh_lisp.ExecOptions = .{};
    var shell_mode = false;
    const shell_prefix = [_][]const u8{ "zsh", "-f", "-o", "pipefail", "-c" };
    const shell_arg0 = "zsh-lisp";

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, arg, "--shell")) {
            shell_mode = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--cwd")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            exec_options.cwd = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--env")) {
            i += 1;
            if (i >= args_z.len) return usageError();

            const assignment = argSlice(args_z[i]);
            const eq = std.mem.indexOfScalar(u8, assignment, '=') orelse return usageError();
            if (eq == 0) return usageError();

            if (!has_env_map) {
                env_map = std.process.getEnvMap(allocator) catch |err| {
                    writeJsonError(stdout, @errorName(err)) catch {};
                    return 1;
                };
                has_env_map = true;
                exec_options.env_map = &env_map;
            }

            const key = assignment[0..eq];
            const value = assignment[(eq + 1)..];
            env_map.put(key, value) catch |err| {
                writeJsonError(stdout, @errorName(err)) catch {};
                return 1;
            };

            i += 1;
            continue;
        }

        if (std.mem.startsWith(u8, arg, "--")) {
            return usageError();
        }

        break;
    }

    const cmd_start = i;
    if (args_z.len <= cmd_start) return usageError();

    const argv_len: usize = if (shell_mode) shell_prefix.len + (args_z.len - cmd_start) + 1 else (args_z.len - cmd_start);

    const argv = allocator.alloc([]const u8, argv_len) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(argv);
    if (shell_mode) {
        for (shell_prefix, 0..) |arg, idx| argv[idx] = arg;
        argv[shell_prefix.len] = argSlice(args_z[cmd_start]);
        argv[shell_prefix.len + 1] = shell_arg0;
        for (argv[(shell_prefix.len + 2)..], 0..) |*slot, idx| {
            slot.* = argSlice(args_z[cmd_start + 1 + idx]);
        }
    } else {
        for (argv, 0..) |*slot, idx| {
            slot.* = argSlice(args_z[cmd_start + idx]);
        }
    }

    var result = zsh_lisp.exec(allocator, argv, exec_options) catch |err| {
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

fn runFmt(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    const max_bytes = 16 * 1024 * 1024;

    const source = switch (args_z.len) {
        2 => std.fs.File.stdin().readToEndAlloc(allocator, max_bytes) catch |err| {
            writeReplError(stderr, err);
            return 1;
        },
        3 => std.fs.cwd().readFileAlloc(allocator, argSlice(args_z[2]), max_bytes) catch |err| {
            writeReplError(stderr, err);
            return 1;
        },
        else => {
            writeHelp(std.fs.File.stderr()) catch {};
            return 2;
        },
    };
    defer allocator.free(source);

    formatSource(allocator, source, stdout) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    stdout.flush() catch return 1;
    return 0;
}

fn runScript(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    if (args_z.len != 3) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const path = argSlice(args_z[2]);
    const source = std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    runProgram(allocator, stripShebang(source), stdout) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    stdout.flush() catch return 1;
    return 0;
}

fn runCheck(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    if (args_z.len != 3) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const path = argSlice(args_z[2]);
    const source = std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    const forms = zsh_lisp.lisp.readAll(allocator, stripShebang(source)) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = zsh_lisp.lisp.checkForms(allocator, forms) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(diags);

    if (diags.len == 0) return 0;

    for (diags) |diag| {
        switch (diag.kind) {
            .unbound_symbol => stderr.print("Error: Unbound symbol: {s}\n", .{diag.symbol}) catch {},
        }
    }
    stderr.print("FAIL {d} issue(s)\n", .{diags.len}) catch {};
    stderr.flush() catch {};
    return 1;
}

fn runTest(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    if (args_z.len != 3) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const path = argSlice(args_z[2]);
    const source = std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    const env = zsh_lisp.lisp.initCoreEnv(allocator) catch return 1;
    defer env.teardown();

    const forms = zsh_lisp.lisp.readAll(allocator, stripShebang(source)) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    for (forms) |form| {
        var out = zsh_lisp.lisp.eval(allocator, env, form) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        out.deinit(allocator);
    }

    var run_ast = zsh_lisp.lisp.readOne(allocator, "(run-tests)") catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer run_ast.deinit(allocator);

    var summary = zsh_lisp.lisp.eval(allocator, env, run_ast) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer summary.deinit(allocator);

    const failed = mapKeywordInt(summary, "failed") orelse {
        zsh_lisp.lisp.writeValue(stderr, summary) catch {};
        stderr.writeByte('\n') catch {};
        stderr.flush() catch {};
        return 1;
    };
    const total = mapKeywordInt(summary, "total") orelse 0;

    if (failed > 0) {
        writeTestFailures(stderr, summary);
        stderr.print("FAIL {d}/{d} tests\n", .{ failed, total }) catch {};
        stderr.flush() catch {};
        return 1;
    }

    stdout.print("PASS {d} tests\n", .{total}) catch return 1;
    stdout.flush() catch return 1;
    return 0;
}

fn runProgram(allocator: std.mem.Allocator, source: []const u8, stdout: anytype) anyerror!void {
    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    const forms = try zsh_lisp.lisp.readAll(allocator, source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    for (forms) |form| {
        var out = try zsh_lisp.lisp.eval(allocator, env, form);
        defer out.deinit(allocator);

        try zsh_lisp.lisp.writeValue(stdout, out);
        try stdout.writeByte('\n');
        try flushIfPossible(stdout);
    }
}

fn formatSource(allocator: std.mem.Allocator, source: []const u8, stdout: anytype) anyerror!void {
    const rest = try writeShebangIfPresent(source, stdout);
    const forms = try zsh_lisp.lisp.readAll(allocator, rest);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    for (forms) |form| {
        try zsh_lisp.lisp.writeValue(stdout, form);
        try stdout.writeByte('\n');
    }
}

fn writeShebangIfPresent(source: []const u8, stdout: anytype) anyerror![]const u8 {
    const parts = splitShebang(source);
    const line = parts.line orelse return parts.rest;

    try stdout.writeAll(line);
    if (line.len == 0 or line[line.len - 1] != '\n') {
        try stdout.writeByte('\n');
    }
    return parts.rest;
}

fn flushIfPossible(writer: anytype) anyerror!void {
    const T = @TypeOf(writer);
    switch (@typeInfo(T)) {
        .pointer => |ptr| {
            if (@hasDecl(ptr.child, "flush")) try writer.flush();
        },
        else => {
            if (@hasDecl(T, "flush")) try writer.flush();
        },
    }
}

fn mapKeywordValue(value: zsh_lisp.lisp.Value, key: []const u8) ?zsh_lisp.lisp.Value {
    const map_entries = switch (value) {
        .map => |entries| entries,
        else => return null,
    };

    for (map_entries) |entry| {
        const kw = switch (entry.key) {
            .keyword => |name| name,
            else => continue,
        };
        if (std.mem.eql(u8, kw, key)) return entry.value;
    }
    return null;
}

fn mapKeywordInt(value: zsh_lisp.lisp.Value, key: []const u8) ?i64 {
    const found = mapKeywordValue(value, key) orelse return null;
    return switch (found) {
        .integer => |v| v,
        else => null,
    };
}

fn writeTestFailures(stderr: *std.io.Writer, summary: zsh_lisp.lisp.Value) void {
    const failures = switch (mapKeywordValue(summary, "failures") orelse return) {
        .vector => |items| items,
        else => return,
    };

    for (failures) |failure| {
        const name = if (mapKeywordValue(failure, "name")) |val|
            switch (val) {
                .symbol => |sym| sym,
                .string => |s| s,
                else => "<unknown>",
            }
        else
            "<unknown>";
        const err_name = if (mapKeywordValue(failure, "error")) |val|
            switch (val) {
                .string => |s| s,
                .symbol => |sym| sym,
                else => "<unknown>",
            }
        else
            "<unknown>";

        stderr.print("FAIL {s}: {s}\n", .{ name, err_name }) catch {};
    }
}

const ShebangParts = struct {
    line: ?[]const u8,
    rest: []const u8,
};

fn splitShebang(source: []const u8) ShebangParts {
    if (!std.mem.startsWith(u8, source, "#!")) return .{ .line = null, .rest = source };
    const newline_index = std.mem.indexOfScalar(u8, source, '\n') orelse {
        return .{ .line = source, .rest = source[0..0] };
    };
    return .{
        .line = source[0 .. newline_index + 1],
        .rest = source[(newline_index + 1)..],
    };
}

fn stripShebang(source: []const u8) []const u8 {
    return splitShebang(source).rest;
}

fn replReadNeedsMoreInput(err: anytype, reader_index: usize, input: []const u8) bool {
    return switch (err) {
        error.UnterminatedDelimited,
        error.UnterminatedString,
        error.UnexpectedEof,
        => true,
        error.MapMissingValue => reader_index >= input.len,
        else => false,
    };
}

fn replResetBuffer(buffer: *std.array_list.Managed(u8), consumed: *usize) void {
    buffer.items = buffer.items[0..0];
    consumed.* = 0;
}

fn replCompactBuffer(buffer: *std.array_list.Managed(u8), consumed: *usize) void {
    if (consumed.* == 0) return;
    if (consumed.* >= buffer.items.len) {
        replResetBuffer(buffer, consumed);
        return;
    }

    const remaining = buffer.items.len - consumed.*;
    if (consumed.* < 4096 and consumed.* < buffer.items.len / 2) return;

    std.mem.copyForwards(u8, buffer.items[0..remaining], buffer.items[consumed.*..]);
    buffer.items = buffer.items[0..remaining];
    consumed.* = 0;
}

fn runRepl(allocator: std.mem.Allocator) u8 {
    const env = zsh_lisp.lisp.initCoreEnv(allocator) catch return 1;
    defer env.teardown();

    const stdin = std.fs.File.stdin();
    const is_tty = stdin.isTty();
    var in = stdin.deprecatedReader();

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    var buffer = std.array_list.Managed(u8).init(allocator);
    defer buffer.deinit();
    var buffer_consumed: usize = 0;

    while (true) {
        const awaiting_more = buffer_consumed < buffer.items.len;
        if (is_tty) {
            const prompt = if (awaiting_more) "...> " else "zsh-lisp> ";
            stdout.writeAll(prompt) catch return 1;
            stdout.flush() catch return 1;
        }

        const line = (in.readUntilDelimiterOrEofAlloc(allocator, '\n', 1024 * 1024) catch return 1) orelse break;
        defer allocator.free(line);

        if (!awaiting_more) {
            const trimmed = std.mem.trim(u8, line, " \t\r\n");
            if (trimmed.len == 0) continue;
            if (std.mem.eql(u8, trimmed, ":q") or std.mem.eql(u8, trimmed, ":quit")) break;
        }

        buffer.appendSlice(line) catch return 1;
        buffer.append('\n') catch return 1;

        process: {
            const input = buffer.items[buffer_consumed..];
            var reader = zsh_lisp.lisp.Reader.init(input);
            while (true) {
                const form_start = reader.index;
                const maybe_form = reader.readNext(allocator) catch |err| {
                    if (replReadNeedsMoreInput(err, reader.index, input)) {
                        buffer_consumed += form_start;
                        replCompactBuffer(&buffer, &buffer_consumed);
                        break :process;
                    }

                    writeReplError(stderr, err);
                    replResetBuffer(&buffer, &buffer_consumed);
                    break :process;
                };

                if (maybe_form == null) {
                    replResetBuffer(&buffer, &buffer_consumed);
                    break :process;
                }

                var form = maybe_form.?;
                defer form.deinit(allocator);

                var out = zsh_lisp.lisp.eval(allocator, env, form) catch |err| {
                    writeReplError(stderr, err);
                    continue;
                };
                defer out.deinit(allocator);

                zsh_lisp.lisp.writeValue(stdout, out) catch return 1;
                stdout.writeByte('\n') catch return 1;
                stdout.flush() catch return 1;
            }
        }
    }

    return 0;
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

fn writeReplError(stderr: *std.io.Writer, err: anytype) void {
    stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
    stderr.flush() catch {};
}

fn argSlice(arg_z: [:0]const u8) []const u8 {
    return arg_z[0..arg_z.len];
}

test "runProgram evaluates forms and prints results" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    try runProgram(allocator, "(+ 1 2)\n(+ 3 4)", out.writer());
    try std.testing.expectEqualStrings("3\n7\n", out.items);
}

test "formatSource prints canonical formatting" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    try formatSource(allocator, "( + 1   2 )\n(+ 3 4)", out.writer());
    try std.testing.expectEqualStrings("(+ 1 2)\n(+ 3 4)\n", out.items);
}

test "formatSource preserves shebang line" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const source =
        \\#!/usr/bin/env zsh-lisp
        \\( + 1 2 )
    ;
    try formatSource(allocator, source, out.writer());
    try std.testing.expectEqualStrings("#!/usr/bin/env zsh-lisp\n(+ 1 2)\n", out.items);
}

test "stripShebang removes the first line when present" {
    const source =
        \\#!/usr/bin/env zsh-lisp
        \\(+ 1 2)
    ;
    const stripped = stripShebang(source);
    try std.testing.expectEqualStrings("(+ 1 2)", stripped);
}

test "replReadNeedsMoreInput treats incomplete forms as continuations" {
    const allocator = std.testing.allocator;

    {
        const input = "(+ 1";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "\"hello";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "{:a";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "{:a}";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(!replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "(do {:a})";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(!replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }
}

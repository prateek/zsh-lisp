const std = @import("std");
const reader = @import("reader.zig");
const reader_diagnostics = @import("reader_diagnostics.zig");
const shebang = @import("../shebang.zig");

const SourceMap = reader.SourceMap;

pub const ErrorContext = struct {
    err: ?anyerror = null,
    payload: Payload = .none,
    trace: Trace = .{},
};

const Payload = union(enum) {
    none,
    unbound_symbol: ShortString,
    expected_arity: ExpectedArity,
    exec_term: ExecTerm,
    stream_too_long: StreamTooLong,
    snapshot: SnapshotError,
};

const max_trace_frames = 32;

const TraceFrame = struct {
    label: ShortString = .{},
    path: ShortString = .{},
    line: usize = 0,
    column: usize = 0,
};

const Trace = struct {
    frames: [max_trace_frames]TraceFrame = [_]TraceFrame{.{}} ** max_trace_frames,
    len: usize = 0,
    truncated: bool = false,
};

pub const SourceContext = struct {
    source_path: ?[]const u8 = null,
    source: ?[]const u8 = null,
    base_offset: usize = 0,
    source_map: ?*SourceMap = null,
};

const ExpectedArity = struct {
    min: usize,
    max: ?usize,
    got: usize,
    callee: ShortString = .{},
};

const ExecTerm = struct {
    exit: ?u8 = null,
    signal: ?u32 = null,
};

const StreamTooLong = struct {
    stream: Stream,
    max_output_bytes: usize,
};

const SnapshotError = struct {
    kind: SnapshotKind,
    key: ShortString = .{},
    path: ShortString = .{},
    expected: ShortString = .{},
    actual: ShortString = .{},
};

const SnapshotKind = enum {
    missing,
    mismatch,
};

pub const Stream = enum {
    stdout,
    stderr,
};

const ShortString = struct {
    buf: [128]u8 = undefined,
    len: usize = 0,

    fn set(self: *ShortString, value: []const u8) void {
        self.len = @min(value.len, self.buf.len);
        std.mem.copyForwards(u8, self.buf[0..self.len], value[0..self.len]);
    }

    fn slice(self: *const ShortString) []const u8 {
        return self.buf[0..self.len];
    }
};

threadlocal var last_context: ErrorContext = .{};
threadlocal var active_source_context: SourceContext = .{};
threadlocal var trace_stack: Trace = .{};

pub fn setSourceContext(ctx: SourceContext) SourceContext {
    const prev = active_source_context;
    active_source_context = ctx;

    const base_line_offset = baseLineOffsetForContext(ctx);
    _ = reader_diagnostics.setSourceHint(.{
        .path = ctx.source_path,
        .base_line_offset = base_line_offset,
    });

    return prev;
}

pub fn clearContext() void {
    last_context = .{};
}

pub fn pushTraceFrame(label: []const u8, token_for_span: ?[]const u8) bool {
    if (trace_stack.len >= trace_stack.frames.len) {
        trace_stack.truncated = true;
        return false;
    }

    var frame = &trace_stack.frames[trace_stack.len];
    frame.* = .{};
    frame.label.set(label);

    if (active_source_context.source_path) |path| frame.path.set(path);

    if (token_for_span) |token| {
        if (active_source_context.source_map) |source_map| {
            if (source_map.get(.{ .ptr = @intFromPtr(token.ptr), .len = token.len })) |span| {
                if (active_source_context.source) |source| {
                    const loc = lineColumnFromByteIndex(source, active_source_context.base_offset + span.start);
                    frame.line = loc.line;
                    frame.column = loc.column;
                }
            }
        }
    }

    trace_stack.len += 1;
    return true;
}

pub fn propagateSpanForClone(allocator: std.mem.Allocator, original: []const u8, cloned: []const u8) void {
    const source_map = active_source_context.source_map orelse return;
    const span = source_map.get(.{ .ptr = @intFromPtr(original.ptr), .len = original.len }) orelse return;
    source_map.put(allocator, .{ .ptr = @intFromPtr(cloned.ptr), .len = cloned.len }, span) catch {};
}

pub fn popTraceFrame() void {
    if (trace_stack.len == 0) return;
    trace_stack.len -= 1;
    if (trace_stack.len == 0) trace_stack.truncated = false;
}

pub fn captureTraceIfEmpty() void {
    if (last_context.trace.len != 0) return;
    if (trace_stack.len == 0) return;

    last_context.trace.truncated = trace_stack.truncated;
    last_context.trace.len = trace_stack.len;
    for (trace_stack.frames[0..trace_stack.len], 0..) |frame, i| {
        last_context.trace.frames[i] = frame;
    }
}

pub fn failUnboundSymbol(name: []const u8) anyerror {
    var symbol: ShortString = .{};
    symbol.set(name);
    last_context = .{
        .err = error.UnboundSymbol,
        .payload = .{ .unbound_symbol = symbol },
    };
    return error.UnboundSymbol;
}

pub fn failExpectedArity(callee: ?[]const u8, min: usize, max: ?usize, got: usize) anyerror {
    var callee_buf: ShortString = .{};
    if (callee) |name| callee_buf.set(name);

    last_context = .{
        .err = error.ExpectedArity,
        .payload = .{
            .expected_arity = .{
                .min = min,
                .max = max,
                .got = got,
                .callee = callee_buf,
            },
        },
    };
    return error.ExpectedArity;
}

pub fn failExecNonZeroExit(term: std.process.Child.Term) anyerror {
    setExecTerm(term, error.ExecNonZeroExit);
    return error.ExecNonZeroExit;
}

pub fn failExecSignaled(term: std.process.Child.Term) anyerror {
    setExecTerm(term, error.ExecSignaled);
    return error.ExecSignaled;
}

pub fn failExecFailed(term: std.process.Child.Term) anyerror {
    setExecTerm(term, error.ExecFailed);
    return error.ExecFailed;
}

fn setExecTerm(term: std.process.Child.Term, err: anyerror) void {
    var ctx: ExecTerm = .{};
    switch (term) {
        .Exited => |code| ctx.exit = code,
        .Signal => |sig| ctx.signal = sig,
        .Stopped => |sig| ctx.signal = sig,
        else => {},
    }
    last_context = .{
        .err = err,
        .payload = .{ .exec_term = ctx },
    };
}

pub fn failStdoutStreamTooLong(max_output_bytes: usize) anyerror {
    setStreamTooLong(.stdout, max_output_bytes, error.StdoutStreamTooLong);
    return error.StdoutStreamTooLong;
}

pub fn failStderrStreamTooLong(max_output_bytes: usize) anyerror {
    setStreamTooLong(.stderr, max_output_bytes, error.StderrStreamTooLong);
    return error.StderrStreamTooLong;
}

pub fn failSnapshotMissing(key: []const u8, path: []const u8, actual: []const u8) anyerror {
    var key_buf: ShortString = .{};
    key_buf.set(key);
    var path_buf: ShortString = .{};
    path_buf.set(path);
    var actual_buf: ShortString = .{};
    actual_buf.set(actual);

    last_context = .{
        .err = error.SnapshotMissing,
        .payload = .{
            .snapshot = .{
                .kind = .missing,
                .key = key_buf,
                .path = path_buf,
                .actual = actual_buf,
            },
        },
    };

    return error.SnapshotMissing;
}

pub fn failSnapshotMismatch(key: []const u8, path: []const u8, expected: []const u8, actual: []const u8) anyerror {
    var key_buf: ShortString = .{};
    key_buf.set(key);
    var path_buf: ShortString = .{};
    path_buf.set(path);
    var expected_buf: ShortString = .{};
    expected_buf.set(expected);
    var actual_buf: ShortString = .{};
    actual_buf.set(actual);

    last_context = .{
        .err = error.SnapshotMismatch,
        .payload = .{
            .snapshot = .{
                .kind = .mismatch,
                .key = key_buf,
                .path = path_buf,
                .expected = expected_buf,
                .actual = actual_buf,
            },
        },
    };

    return error.SnapshotMismatch;
}

fn setStreamTooLong(stream: Stream, max_output_bytes: usize, err: anyerror) void {
    last_context = .{
        .err = err,
        .payload = .{
            .stream_too_long = .{
                .stream = stream,
                .max_output_bytes = max_output_bytes,
            },
        },
    };
}

pub fn writeError(writer: anytype, err: anytype) !void {
    const err_any: anyerror = err;
    defer {
        if (last_context.err) |ctx_err| {
            if (ctx_err == err_any) clearContext();
        } else if (last_context.trace.len > 0) {
            clearContext();
        }

        const reader_ctx = reader_diagnostics.getReaderErrorContext();
        if (reader_ctx.err) |ctx_err| {
            if (ctx_err == err_any) reader_diagnostics.clearReaderErrorContext();
        }
    }

    switch (err_any) {
        error.EmptyInput => try writeReaderError(writer, "Empty input", err_any),
        error.InvalidKeyword => try writeReaderError(writer, "Invalid keyword", err_any),
        error.InvalidStringEscape => try writeReaderError(writer, "Invalid string escape", err_any),
        error.MapMissingValue => try writeReaderError(writer, "Map missing value", err_any),
        error.MismatchedCloseDelimiter => try writeReaderError(writer, "Mismatched close delimiter", err_any),
        error.TrailingInput => try writeReaderError(writer, "Trailing input", err_any),
        error.UnexpectedChar => try writeReaderError(writer, "Unexpected character", err_any),
        error.UnexpectedCloseDelimiter => try writeReaderError(writer, "Unexpected close delimiter", err_any),
        error.UnexpectedEof => try writeReaderError(writer, "Unexpected EOF", err_any),
        error.UnterminatedDelimited => try writeReaderError(writer, "Unterminated delimiter", err_any),
        error.UnterminatedString => try writeReaderError(writer, "Unterminated string", err_any),
        error.UnboundSymbol => {
            const symbol = switch (last_context.payload) {
                .unbound_symbol => |value| value.slice(),
                else => "",
            };
            if (symbol.len > 0) {
                try writer.print("Error: Unbound symbol: {s}\n", .{symbol});
            } else {
                try writer.writeAll("Error: Unbound symbol\n");
            }
        },
        error.ExpectedArity => {
            const ctx = switch (last_context.payload) {
                .expected_arity => |value| value,
                else => null,
            };

            if (ctx) |arity| {
                const has_callee = arity.callee.len > 0;
                if (has_callee) {
                    try writer.print("Error: Wrong number of args for {s}: ", .{arity.callee.slice()});
                } else {
                    try writer.writeAll("Error: Wrong number of args: ");
                }

                if (arity.max) |max| {
                    if (max == arity.min) {
                        try writer.print("expected {d}, got {d}\n", .{ arity.min, arity.got });
                    } else {
                        try writer.print("expected {d}-{d}, got {d}\n", .{ arity.min, max, arity.got });
                    }
                } else {
                    try writer.print("expected at least {d}, got {d}\n", .{ arity.min, arity.got });
                }
            } else {
                try writer.writeAll("Error: Wrong number of args\n");
            }
        },
        error.ExecNonZeroExit => {
            const exit_code = switch (last_context.payload) {
                .exec_term => |value| value.exit,
                else => null,
            };
            if (exit_code) |code| {
                try writer.print("Error: Command exited with code {d}\n", .{code});
            } else {
                try writer.writeAll("Error: Command exited non-zero\n");
            }
        },
        error.ExecSignaled => {
            const signal = switch (last_context.payload) {
                .exec_term => |value| value.signal,
                else => null,
            };
            if (signal) |sig| {
                try writer.print("Error: Command terminated by signal {d}\n", .{sig});
            } else {
                try writer.writeAll("Error: Command terminated by signal\n");
            }
        },
        error.ExecFailed => {
            try writer.writeAll("Error: Command execution failed\n");
        },
        error.StdoutStreamTooLong, error.StderrStreamTooLong => {
            const ctx = switch (last_context.payload) {
                .stream_too_long => |value| value,
                else => null,
            };
            if (ctx) |details| {
                const stream_name: []const u8 = switch (details.stream) {
                    .stdout => "stdout",
                    .stderr => "stderr",
                };
                try writer.print("Error: {s} exceeded max-output-bytes ({d})\n", .{ stream_name, details.max_output_bytes });
            } else {
                try writer.print("Error: {s}\n", .{@errorName(err_any)});
            }
        },
        error.SnapshotMissing, error.SnapshotMismatch => {
            const ctx = switch (last_context.payload) {
                .snapshot => |value| value,
                else => null,
            };

            if (ctx) |snap| {
                try writer.print("Error: Snapshot {s}: :{s}\n", .{
                    if (snap.kind == .missing) "missing" else "mismatch",
                    snap.key.slice(),
                });
                if (snap.expected.len > 0) {
                    try writer.print("Expected: {s}\n", .{snap.expected.slice()});
                }
                if (snap.actual.len > 0) {
                    try writer.print("Actual:   {s}\n", .{snap.actual.slice()});
                }
                if (snap.path.len > 0) {
                    try writer.print("Snapshot file: {s}\n", .{snap.path.slice()});
                }
                try writer.writeAll("Hint: Run `zsh-lisp test <file> --update-snapshots` to write snapshots.\n");
            } else {
                try writer.print("Error: {s}\n", .{@errorName(err_any)});
            }
        },
        error.DivideByZero => try writer.writeAll("Error: Divide by zero\n"),
        error.NotCallable => try writer.writeAll("Error: Value is not callable\n"),
        error.ExpectedString => try writer.writeAll("Error: Expected string\n"),
        error.ExpectedSymbol => try writer.writeAll("Error: Expected symbol\n"),
        error.ExpectedCollection => try writer.writeAll("Error: Expected collection\n"),
        error.ExpectedSequence => try writer.writeAll("Error: Expected list or vector\n"),
        error.ExpectedVector => try writer.writeAll("Error: Expected vector\n"),
        error.ExpectedMap => try writer.writeAll("Error: Expected map\n"),
        error.ExpectedKeyword => try writer.writeAll("Error: Expected keyword\n"),
        error.ExpectedBoolean => try writer.writeAll("Error: Expected boolean\n"),
        error.ExpectedInteger => try writer.writeAll("Error: Expected integer\n"),
        error.ExpectedNumber => try writer.writeAll("Error: Expected number\n"),
        error.ExpectedSignal => try writer.writeAll("Error: Expected signal (integer or keyword)\n"),
        error.ExpectedLambda => try writer.writeAll("Error: Expected function\n"),
        error.ExpectedEvenBindings => try writer.writeAll("Error: Expected even number of binding forms\n"),
        error.ExpectedEvenKeyValues => try writer.writeAll("Error: Expected even number of key/value forms\n"),
        error.MacroExpansionLimit => try writer.writeAll("Error: Macro expansion limit exceeded\n"),
        error.IndexOutOfBounds => try writer.writeAll("Error: Index out of bounds\n"),
        error.InvalidPid => try writer.writeAll("Error: Invalid pid\n"),
        error.InvalidSignal => try writer.writeAll("Error: Invalid signal\n"),
        error.UnknownSignal => try writer.writeAll("Error: Unknown signal\n"),
        error.KillUnsupported => try writer.writeAll("Error: kill is unsupported on this platform\n"),
        else => try writer.print("Error: {s}\n", .{@errorName(err_any)}),
    }

    if (last_context.trace.len > 0) {
        try writer.writeAll("Stack trace:\n");
        var idx = last_context.trace.len;
        while (idx > 0) {
            idx -= 1;
            const frame = last_context.trace.frames[idx];
            const label = frame.label.slice();
            const has_path = frame.path.len > 0;
            const has_loc = frame.line != 0 and frame.column != 0;
            if (label.len == 0) continue;

            if (has_path and has_loc) {
                try writer.print("  at {s} ({s}:{d}:{d})\n", .{ label, frame.path.slice(), frame.line, frame.column });
            } else if (has_loc) {
                try writer.print("  at {s} (line {d}, column {d})\n", .{ label, frame.line, frame.column });
            } else {
                try writer.print("  at {s}\n", .{label});
            }
        }

        if (last_context.trace.truncated) {
            try writer.writeAll("  ... (truncated)\n");
        }
    }
}

const LineColumn = struct {
    line: usize,
    column: usize,
};

fn lineColumnFromByteIndex(text: []const u8, byte_index: usize) LineColumn {
    var line: usize = 1;
    var column: usize = 1;

    const limit = @min(byte_index, text.len);
    for (text[0..limit]) |ch| {
        if (ch == '\n') {
            line += 1;
            column = 1;
            continue;
        }
        column += 1;
    }

    return .{ .line = line, .column = column };
}

fn baseLineOffsetForContext(ctx: SourceContext) usize {
    const source = ctx.source orelse return 0;
    const limit = @min(ctx.base_offset, source.len);
    var count: usize = 0;
    for (source[0..limit]) |ch| {
        if (ch == '\n') count += 1;
    }
    return count;
}

fn writeReaderError(writer: anytype, message: []const u8, err_any: anyerror) !void {
    const ctx = reader_diagnostics.getReaderErrorContext();
    const matches = if (ctx.err) |ctx_err| ctx_err == err_any else false;
    if (!matches or ctx.line == 0 or ctx.column == 0) {
        try writer.print("Error: {s}\n", .{message});
        return;
    }

    const path = ctx.path.buf[0..ctx.path.len];
    if (path.len > 0) {
        try writer.print("Error: {s} ({s}:{d}:{d})\n", .{ message, path, ctx.line, ctx.column });
        return;
    }
    try writer.print("Error: {s} (line {d}, column {d})\n", .{ message, ctx.line, ctx.column });
}

test "writeError includes unbound symbol name" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failUnboundSymbol("foo");
    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings("Error: Unbound symbol: foo\n", out.items);
}

test "writeError includes expected arity details" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failExpectedArity("if", 2, 3, 1);
    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings("Error: Wrong number of args for if: expected 2-3, got 1\n", out.items);
}

test "writeError includes exec exit code" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failExecNonZeroExit(.{ .Exited = 42 });
    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings("Error: Command exited with code 42\n", out.items);
}

test "writeError includes stream max-output-bytes" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failStdoutStreamTooLong(1024);
    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings("Error: stdout exceeded max-output-bytes (1024)\n", out.items);
}

test "writeError includes parse error location" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const forms = reader.readAll(allocator, "\"abc") catch |err| {
        try writeError(out.writer(), err);
        try std.testing.expectEqualStrings("Error: Unterminated string (line 1, column 5)\n", out.items);
        return;
    };

    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    try std.testing.expect(false);
}

test "writeError parse error location accounts for shebang base_offset" {
    const allocator = std.testing.allocator;

    const source = "#!/usr/bin/env zsh-lisp\n\"abc";
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_ctx = setSourceContext(.{
        .source_path = "main.zl",
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = setSourceContext(prev_ctx);

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const forms = reader.readAll(allocator, parts.rest) catch |err| {
        try writeError(out.writer(), err);
        try std.testing.expectEqualStrings("Error: Unterminated string (main.zl:2:5)\n", out.items);
        return;
    };

    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    try std.testing.expect(false);
}

const std = @import("std");
const builtin = @import("builtin");
const reader = @import("reader.zig");
const reader_diagnostics = @import("reader_diagnostics.zig");
const shebang = @import("../shebang.zig");

const SourceMap = reader.SourceMap;
const supports_host_io = !builtin.target.cpu.arch.isWasm();

pub const ErrorContext = struct {
    err: ?anyerror = null,
    payload: Payload = .none,
    trace: Trace = .{},
    contexts: Contexts = .{},
};

const Payload = union(enum) {
    none,
    unbound_symbol: ShortString,
    expected_arity: ExpectedArity,
    exec_term: ExecTerm,
    glob: GlobError,
    stream_too_long: StreamTooLong,
    snapshot: SnapshotError,
};

const max_trace_frames = 32;
const max_context_frames = 8;

const TraceFrame = struct {
    label: ShortString = .{},
    path: ShortString = .{},
    path_truncated: bool = false,
    line: usize = 0,
    column: usize = 0,
    byte_index: usize = std.math.maxInt(usize),
};

pub const TraceSite = struct {
    label: ?[]const u8 = null,
    path: ?[]const u8 = null,
    line: ?usize = null,
    column: ?usize = null,
};

pub const CapturedTraceFrame = struct {
    label: []u8,
    path: ?[]u8,
    line: ?usize,
    column: ?usize,

    pub fn deinit(self: *CapturedTraceFrame, allocator: std.mem.Allocator) void {
        if (self.label.len > 0) allocator.free(self.label);
        if (self.path) |path| {
            if (path.len > 0) allocator.free(path);
        }
        self.* = undefined;
    }
};

pub const CapturedTrace = struct {
    frames: []CapturedTraceFrame,
    truncated: bool,
    owned_frames: bool,

    pub fn deinit(self: *CapturedTrace, allocator: std.mem.Allocator) void {
        for (self.frames) |*frame| frame.deinit(allocator);
        if (self.owned_frames) allocator.free(self.frames);
        self.* = undefined;
    }
};

const Trace = struct {
    frames: [max_trace_frames]TraceFrame = [_]TraceFrame{.{}} ** max_trace_frames,
    len: usize = 0,
    truncated: bool = false,
};

pub const ContextKind = enum {
    load,
    require,
};

const ContextFrame = struct {
    kind: ContextKind = .load,
    path: ShortString = .{},
};

const Contexts = struct {
    frames: [max_context_frames]ContextFrame = [_]ContextFrame{.{}} ** max_context_frames,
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

const GlobError = struct {
    pattern: ShortString = .{},
    message: ShortString = .{},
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

pub fn captureLastTraceAlloc(allocator: std.mem.Allocator) std.mem.Allocator.Error!CapturedTrace {
    captureTraceIfEmpty();

    if (last_context.trace.len == 0) return .{ .frames = &.{}, .truncated = false, .owned_frames = false };

    var out = std.array_list.Managed(CapturedTraceFrame).init(allocator);
    errdefer {
        for (out.items) |*frame| frame.deinit(allocator);
        out.deinit();
    }

    var idx = last_context.trace.len;
    while (idx > 0) {
        idx -= 1;
        const frame = last_context.trace.frames[idx];
        const label = frame.label.slice();
        if (label.len == 0) continue;

        const has_path = frame.path.len > 0;
        var line = frame.line;
        var column = frame.column;
        if ((line == 0 or column == 0) and has_path and !frame.path_truncated and frame.byte_index != std.math.maxInt(usize)) {
            if (lineColumnFromFileByteIndexBestEffort(frame.path.slice(), frame.byte_index)) |loc| {
                line = loc.line;
                column = loc.column;
            }
        }

        try out.append(.{
            .label = try allocator.dupe(u8, label),
            .path = if (has_path) try allocator.dupe(u8, frame.path.slice()) else null,
            .line = if (line != 0) line else null,
            .column = if (column != 0) column else null,
        });
    }

    const frames = try out.toOwnedSlice();
    out.deinit();
    return .{
        .frames = frames,
        .truncated = last_context.trace.truncated,
        .owned_frames = true,
    };
}

pub fn currentTraceSite() ?TraceSite {
    if (trace_stack.len == 0) return null;
    const frame = &trace_stack.frames[trace_stack.len - 1];

    if ((frame.line == 0 or frame.column == 0) and frame.path.len != 0 and !frame.path_truncated and frame.byte_index != std.math.maxInt(usize)) {
        if (lineColumnFromFileByteIndexBestEffort(frame.path.slice(), frame.byte_index)) |loc| {
            frame.line = loc.line;
            frame.column = loc.column;
        }
    }

    var site: TraceSite = .{};
    const label = frame.label.slice();
    if (label.len != 0) site.label = label;
    const path = frame.path.slice();
    if (path.len != 0) site.path = path;
    if (frame.line != 0) site.line = frame.line;
    if (frame.column != 0) site.column = frame.column;

    if (site.label == null and site.path == null and site.line == null and site.column == null) return null;
    return site;
}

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

pub fn pushFileContext(kind: ContextKind, path: []const u8) void {
    if (last_context.contexts.len >= last_context.contexts.frames.len) {
        last_context.contexts.truncated = true;
        return;
    }

    var frame = &last_context.contexts.frames[last_context.contexts.len];
    frame.* = .{};
    frame.kind = kind;
    frame.path.set(path);
    last_context.contexts.len += 1;
}

pub fn pushTraceFrame(label: []const u8, token_for_span: ?[]const u8) bool {
    if (trace_stack.len >= trace_stack.frames.len) {
        trace_stack.truncated = true;
        return false;
    }

    var frame = &trace_stack.frames[trace_stack.len];
    frame.* = .{};
    frame.label.set(label);

    if (active_source_context.source_path) |path| {
        frame.path.set(path);
        frame.path_truncated = path.len > frame.path.buf.len;
    }

    if (token_for_span) |token| {
        if (active_source_context.source_map) |source_map| {
            if (source_map.get(.{ .ptr = @intFromPtr(token.ptr), .len = token.len })) |span| {
                const idx = active_source_context.base_offset + span.start;
                frame.byte_index = idx;

                if (active_source_context.source) |source| {
                    const loc = lineColumnFromByteIndex(source, idx);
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

pub fn failGlobFailed(pattern: []const u8, message: []const u8) anyerror {
    var pattern_buf: ShortString = .{};
    pattern_buf.set(pattern);
    var message_buf: ShortString = .{};
    message_buf.set(std.mem.trimRight(u8, message, "\r\n"));

    last_context = .{
        .err = error.GlobFailed,
        .payload = .{ .glob = .{ .pattern = pattern_buf, .message = message_buf } },
    };

    return error.GlobFailed;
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
        if (last_context.err != null or last_context.trace.len > 0 or last_context.contexts.len > 0) {
            clearContext();
        }

        const reader_ctx = reader_diagnostics.getReaderErrorContext();
        if (reader_ctx.err) |ctx_err| {
            if (ctx_err == err_any) reader_diagnostics.clearReaderErrorContext();
        }
    }

    const has_contexts = last_context.contexts.len > 0;
    if (has_contexts) {
        const outer = last_context.contexts.frames[last_context.contexts.len - 1];
        try writeContextLine(writer, "", true, outer);
        try writer.writeAll("Caused by:\n");

        if (last_context.contexts.len > 1) {
            var idx = last_context.contexts.len - 1;
            while (idx > 0) {
                idx -= 1;
                try writeContextLine(writer, "  ", false, last_context.contexts.frames[idx]);
            }
        }

        if (last_context.contexts.truncated) {
            try writer.writeAll("  ... (truncated)\n");
        }

        try writeErrorMessage(writer, "  ", err_any);
    } else {
        try writeErrorMessage(writer, "", err_any);
    }

    if (last_context.trace.len > 0) {
        try writer.writeAll("Stack trace:\n");
        var idx = last_context.trace.len;
        while (idx > 0) {
            idx -= 1;
            const frame = last_context.trace.frames[idx];
            const label = frame.label.slice();
            const has_path = frame.path.len > 0;
            var line = frame.line;
            var column = frame.column;
            if ((line == 0 or column == 0) and has_path and !frame.path_truncated and frame.byte_index != std.math.maxInt(usize)) {
                if (lineColumnFromFileByteIndexBestEffort(frame.path.slice(), frame.byte_index)) |loc| {
                    line = loc.line;
                    column = loc.column;
                }
            }
            const has_loc = line != 0 and column != 0;
            if (label.len == 0) continue;

            if (has_path and has_loc) {
                try writer.print("  at {s} ({s}:{d}:{d})\n", .{ label, frame.path.slice(), line, column });
            } else if (has_loc) {
                try writer.print("  at {s} (line {d}, column {d})\n", .{ label, line, column });
            } else {
                try writer.print("  at {s}\n", .{label});
            }
        }

        if (last_context.trace.truncated) {
            try writer.writeAll("  ... (truncated)\n");
        }
    }
}

fn writeContextLine(writer: anytype, prefix: []const u8, include_error_prefix: bool, frame: ContextFrame) !void {
    const path = frame.path.slice();
    const verb: []const u8 = switch (frame.kind) {
        .load => "loading",
        .require => "requiring",
    };
    const error_prefix: []const u8 = if (include_error_prefix) "Error: " else "";
    if (path.len > 0) {
        try writer.print("{s}{s}while {s} {s}\n", .{ prefix, error_prefix, verb, path });
        return;
    }
    try writer.print("{s}{s}while {s}\n", .{ prefix, error_prefix, verb });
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

fn lineColumnFromFileByteIndexBestEffort(path: []const u8, byte_index: usize) ?LineColumn {
    if (supports_host_io) {
        var file = std.fs.cwd().openFile(path, .{}) catch return null;
        defer file.close();

        var buf: [4096]u8 = undefined;
        var remaining: usize = byte_index;

        var line: usize = 1;
        var column: usize = 1;

        while (remaining > 0) {
            const to_read = @min(remaining, buf.len);
            const n = file.read(buf[0..to_read]) catch return null;
            if (n == 0) break;

            for (buf[0..n]) |ch| {
                if (ch == '\n') {
                    line += 1;
                    column = 1;
                    continue;
                }
                column += 1;
            }

            remaining -= n;
        }

        return .{ .line = line, .column = column };
    } else {
        if (path.len == 0 and byte_index == 0) {}
        return null;
    }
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

fn writeReaderError(writer: anytype, prefix: []const u8, message: []const u8, err_any: anyerror) !void {
    const ctx = reader_diagnostics.getReaderErrorContext();
    const matches = if (ctx.err) |ctx_err| ctx_err == err_any else false;
    if (!matches or ctx.line == 0 or ctx.column == 0) {
        try writer.print("{s}Error: {s}\n", .{ prefix, message });
        return;
    }

    const path = ctx.path.buf[0..ctx.path.len];
    if (path.len > 0) {
        try writer.print("{s}Error: {s} ({s}:{d}:{d})\n", .{ prefix, message, path, ctx.line, ctx.column });
        return;
    }
    try writer.print("{s}Error: {s} (line {d}, column {d})\n", .{ prefix, message, ctx.line, ctx.column });
}

fn writeErrorMessage(writer: anytype, prefix: []const u8, err_any: anyerror) !void {
    switch (err_any) {
        error.EmptyInput => try writeReaderError(writer, prefix, "Empty input", err_any),
        error.InvalidKeyword => try writeReaderError(writer, prefix, "Invalid keyword", err_any),
        error.InvalidStringEscape => try writeReaderError(writer, prefix, "Invalid string escape", err_any),
        error.MapMissingValue => try writeReaderError(writer, prefix, "Map missing value", err_any),
        error.MismatchedCloseDelimiter => try writeReaderError(writer, prefix, "Mismatched close delimiter", err_any),
        error.TrailingInput => try writeReaderError(writer, prefix, "Trailing input", err_any),
        error.UnexpectedChar => try writeReaderError(writer, prefix, "Unexpected character", err_any),
        error.UnexpectedCloseDelimiter => try writeReaderError(writer, prefix, "Unexpected close delimiter", err_any),
        error.UnexpectedEof => try writeReaderError(writer, prefix, "Unexpected EOF", err_any),
        error.UnterminatedDelimited => try writeReaderError(writer, prefix, "Unterminated delimiter", err_any),
        error.UnterminatedString => try writeReaderError(writer, prefix, "Unterminated string", err_any),
        error.UnboundSymbol => {
            const symbol = switch (last_context.payload) {
                .unbound_symbol => |value| value.slice(),
                else => "",
            };
            if (symbol.len > 0) {
                try writer.print("{s}Error: Unbound symbol: {s}\n", .{ prefix, symbol });
            } else {
                try writer.print("{s}Error: Unbound symbol\n", .{prefix});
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
                    try writer.print("{s}Error: Wrong number of args for {s}: ", .{ prefix, arity.callee.slice() });
                } else {
                    try writer.print("{s}Error: Wrong number of args: ", .{prefix});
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
                try writer.print("{s}Error: Wrong number of args\n", .{prefix});
            }
        },
        error.ExecNonZeroExit => {
            const exit_code = switch (last_context.payload) {
                .exec_term => |value| value.exit,
                else => null,
            };
            if (exit_code) |code| {
                try writer.print("{s}Error: Command exited with code {d}\n", .{ prefix, code });
            } else {
                try writer.print("{s}Error: Command exited non-zero\n", .{prefix});
            }
        },
        error.ExecSignaled => {
            const signal = switch (last_context.payload) {
                .exec_term => |value| value.signal,
                else => null,
            };
            if (signal) |sig| {
                try writer.print("{s}Error: Command terminated by signal {d}\n", .{ prefix, sig });
            } else {
                try writer.print("{s}Error: Command terminated by signal\n", .{prefix});
            }
        },
        error.ExecFailed => {
            try writer.print("{s}Error: Command execution failed\n", .{prefix});
        },
        error.GlobFailed => {
            const ctx = switch (last_context.payload) {
                .glob => |value| value,
                else => null,
            };
            if (ctx) |glob| {
                const pattern = glob.pattern.slice();
                const message = glob.message.slice();
                if (pattern.len > 0 and message.len > 0) {
                    try writer.print("{s}Error: Glob failed for {s}: {s}\n", .{ prefix, pattern, message });
                } else if (pattern.len > 0) {
                    try writer.print("{s}Error: Glob failed for {s}\n", .{ prefix, pattern });
                } else if (message.len > 0) {
                    try writer.print("{s}Error: Glob failed: {s}\n", .{ prefix, message });
                } else {
                    try writer.print("{s}Error: Glob failed\n", .{prefix});
                }
            } else {
                try writer.print("{s}Error: Glob failed\n", .{prefix});
            }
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
                try writer.print("{s}Error: {s} exceeded max-output-bytes ({d})\n", .{ prefix, stream_name, details.max_output_bytes });
            } else {
                try writer.print("{s}Error: {s}\n", .{ prefix, @errorName(err_any) });
            }
        },
        error.SnapshotMissing, error.SnapshotMismatch => {
            const ctx = switch (last_context.payload) {
                .snapshot => |value| value,
                else => null,
            };

            if (ctx) |snap| {
                try writer.print("{s}Error: Snapshot {s}: :{s}\n", .{
                    prefix,
                    if (snap.kind == .missing) "missing" else "mismatch",
                    snap.key.slice(),
                });
                if (snap.expected.len > 0) {
                    try writer.print("{s}Expected: {s}\n", .{ prefix, snap.expected.slice() });
                }
                if (snap.actual.len > 0) {
                    try writer.print("{s}Actual:   {s}\n", .{ prefix, snap.actual.slice() });
                }
                if (snap.path.len > 0) {
                    try writer.print("{s}Snapshot file: {s}\n", .{ prefix, snap.path.slice() });
                }
                try writer.print("{s}Hint: Run `zsh-lisp test <file> --update-snapshots` to write snapshots.\n", .{prefix});
            } else {
                try writer.print("{s}Error: {s}\n", .{ prefix, @errorName(err_any) });
            }
        },
        error.DivideByZero => try writer.print("{s}Error: Divide by zero\n", .{prefix}),
        error.NotCallable => try writer.print("{s}Error: Value is not callable\n", .{prefix}),
        error.ExpectedString => try writer.print("{s}Error: Expected string\n", .{prefix}),
        error.InvalidSplitDelimiter => try writer.print("{s}Error: Invalid delimiter for string/split (expected non-empty string)\n", .{prefix}),
        error.InvalidShellTemplate => try writer.print("{s}Error: Invalid shell template (use `{{}}` placeholders; escape braces with `{{{{` and `}}}}`)\n", .{prefix}),
        error.ShellTemplateArityMismatch => try writer.print("{s}Error: Shell template placeholder count mismatch\n", .{prefix}),
        error.ExpectedList => try writer.print("{s}Error: Expected list\n", .{prefix}),
        error.ExpectedSymbol => try writer.print("{s}Error: Expected symbol\n", .{prefix}),
        error.ExpectedCollection => try writer.print("{s}Error: Expected collection\n", .{prefix}),
        error.ExpectedSequence => try writer.print("{s}Error: Expected list or vector\n", .{prefix}),
        error.ExpectedVector => try writer.print("{s}Error: Expected vector\n", .{prefix}),
        error.ExpectedMap => try writer.print("{s}Error: Expected map\n", .{prefix}),
        error.ExpectedKeyword => try writer.print("{s}Error: Expected keyword\n", .{prefix}),
        error.ExpectedBoolean => try writer.print("{s}Error: Expected boolean\n", .{prefix}),
        error.ExpectedInteger => try writer.print("{s}Error: Expected integer\n", .{prefix}),
        error.ExpectedNonNegativeInteger => try writer.print("{s}Error: Expected non-negative integer\n", .{prefix}),
        error.ExpectedNumber => try writer.print("{s}Error: Expected number\n", .{prefix}),
        error.ExpectedSignal => try writer.print("{s}Error: Expected signal (integer or keyword)\n", .{prefix}),
        error.ExpectedLambda => try writer.print("{s}Error: Expected function\n", .{prefix}),
        error.ExpectedAtom => try writer.print("{s}Error: Expected atom\n", .{prefix}),
        error.ExpectedEvenBindings => try writer.print("{s}Error: Expected even number of binding forms\n", .{prefix}),
        error.ExpectedEvenKeyValues => try writer.print("{s}Error: Expected even number of key/value forms\n", .{prefix}),
        error.InvalidNsDirective => try writer.print("{s}Error: Invalid `ns` directive (expected `(require ...)` or `(load ...)`)\n", .{prefix}),
        error.CircularRequire => try writer.print("{s}Error: Circular require detected\n", .{prefix}),
        error.MacroExpansionLimit => try writer.print("{s}Error: Macro expansion limit exceeded\n", .{prefix}),
        error.IndexOutOfBounds => try writer.print("{s}Error: Index out of bounds\n", .{prefix}),
        error.DurationTooLarge => try writer.print("{s}Error: Duration too large\n", .{prefix}),
        error.HomeNotFound => try writer.print("{s}Error: Could not determine home directory (set HOME, or USERPROFILE/HOMEDRIVE+HOMEPATH on Windows)\n", .{prefix}),
        error.TildeUserUnsupported => try writer.print("{s}Error: Unsupported ~user path (only ~ and ~/... are supported)\n", .{prefix}),
        error.InvalidPid => try writer.print("{s}Error: Invalid pid\n", .{prefix}),
        error.InvalidSignal => try writer.print("{s}Error: Invalid signal\n", .{prefix}),
        error.UnknownSignal => try writer.print("{s}Error: Unknown signal\n", .{prefix}),
        error.KillUnsupported => try writer.print("{s}Error: kill is unsupported on this platform\n", .{prefix}),
        else => try writer.print("{s}Error: {s}\n", .{ prefix, @errorName(err_any) }),
    }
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

test "writeError computes stack trace locations without in-memory source" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "abc\nfoo\n" });

    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const token = try allocator.dupe(u8, "foo");
    defer allocator.free(token);

    var source_map: SourceMap = .empty;
    defer source_map.deinit(allocator);
    try source_map.put(allocator, .{ .ptr = @intFromPtr(token.ptr), .len = token.len }, .{ .start = 4, .end = 7 });

    clearContext();
    const prev_ctx = setSourceContext(.{
        .source_path = path,
        .source = null,
        .base_offset = 0,
        .source_map = &source_map,
    });
    defer _ = setSourceContext(prev_ctx);

    _ = pushTraceFrame("foo", token);
    const err = failUnboundSymbol("x");
    captureTraceIfEmpty();

    var out = std.io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try writeError(&out.writer, err);

    try std.testing.expect(std.mem.indexOf(u8, out.written(), ":2:1") != null);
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

test "writeError renders load context as a cause chain" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failUnboundSymbol("foo");
    pushFileContext(.load, "lib.zl");

    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings(
        \\Error: while loading lib.zl
        \\Caused by:
        \\  Error: Unbound symbol: foo
        \\
    ,
        out.items,
    );
}

test "writeError renders nested file contexts outer-to-inner" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const err = failUnboundSymbol("foo");
    pushFileContext(.load, "b.zl");
    pushFileContext(.load, "a.zl");

    try writeError(out.writer(), err);
    try std.testing.expectEqualStrings(
        \\Error: while loading a.zl
        \\Caused by:
        \\  while loading b.zl
        \\  Error: Unbound symbol: foo
        \\
    ,
        out.items,
    );
}

const std = @import("std");
const lisp = @import("lisp_wasm.zig");
const shebang = @import("shebang.zig");

const wasm_allocator = std.heap.wasm_allocator;

const default_max_print_capture_bytes: usize = 256 * 1024;
const wasm_source_path = "wasm";

var global_env: ?*lisp.Env = null;
var last_result_len: usize = 0;

pub fn main() void {}

export fn zl_init() u32 {
    if (global_env != null) return 1;
    global_env = lisp.initCoreEnv(wasm_allocator) catch return 0;
    return 1;
}

export fn zl_reset() u32 {
    if (global_env) |env| {
        env.deinit();
        global_env = null;
    }
    global_env = lisp.initCoreEnv(wasm_allocator) catch return 0;
    return 1;
}

export fn zl_last_len() usize {
    return last_result_len;
}

export fn zl_alloc(len: usize) u32 {
    if (len == 0) return 0;
    const buf = wasm_allocator.alloc(u8, len) catch return 0;
    return @intFromPtr(buf.ptr);
}

export fn zl_free(ptr: u32, len: usize) void {
    if (ptr == 0 or len == 0) return;
    const buf = @as([*]u8, @ptrFromInt(ptr))[0..len];
    wasm_allocator.free(buf);
}

export fn zl_eval(ptr: u32, len: usize) u32 {
    const env = ensureEnv() orelse {
        return writeJsonErrorAlloc("failed to initialize runtime") catch 0;
    };

    if (ptr == 0 and len != 0) {
        return writeJsonErrorAlloc("invalid input pointer") catch 0;
    }

    const code = @as([*]const u8, @ptrFromInt(ptr))[0..len];
    const json = evalJsonAlloc(wasm_allocator, env, code, default_max_print_capture_bytes) catch |err| {
        return writeJsonErrorAlloc(@errorName(err)) catch 0;
    };
    last_result_len = json.len;
    return @intFromPtr(json.ptr);
}

fn ensureEnv() ?*lisp.Env {
    if (global_env) |env| return env;
    global_env = lisp.initCoreEnv(wasm_allocator) catch return null;
    return global_env.?;
}

const EvalResponse = struct {
    ok: bool,
    value: ?[]const u8 = null,
    @"error": ?[]const u8 = null,
    stdout: []const u8,
    stderr: []const u8,
    stdout_truncated: bool = false,
    stderr_truncated: bool = false,
    stdout_is_base64: bool = false,
    stderr_is_base64: bool = false,
};

fn evalJsonAlloc(
    allocator: std.mem.Allocator,
    env: *lisp.Env,
    source: []const u8,
    max_print_capture_bytes: usize,
) ![]u8 {
    const stdout_buf = try allocator.alloc(u8, max_print_capture_bytes);
    defer allocator.free(stdout_buf);
    const stderr_buf = try allocator.alloc(u8, max_print_capture_bytes);
    defer allocator.free(stderr_buf);

    var stdout_capture = CappedCapture.init(stdout_buf);
    var stderr_capture = CappedCapture.init(stderr_buf);

    const prev_out = lisp.setStdoutWriter(&stdout_capture.writer);
    defer _ = lisp.setStdoutWriter(prev_out);
    const prev_err = lisp.setStderrWriter(&stderr_capture.writer);
    defer _ = lisp.setStderrWriter(prev_err);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = lisp.setErrorSourceContext(.{
        .source_path = wasm_source_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = lisp.setErrorSourceContext(prev_parse_ctx);

    var parsed = try lisp.readAllWithSourceMap(allocator, parts.rest);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const prev_eval_ctx = lisp.setErrorSourceContext(.{
        .source_path = wasm_source_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = &parsed.source_map,
    });
    defer _ = lisp.setErrorSourceContext(prev_eval_ctx);

    var eval_value: ?lisp.Value = null;
    var eval_err: ?anyerror = null;
    if (evalForms(allocator, env, parsed.forms)) |value| {
        eval_value = value;
    } else |err| {
        eval_err = err;
    }

    if (eval_err) |err| {
        const error_text = try formatErrorAlloc(allocator, err);
        defer allocator.free(error_text);

        const payload: EvalResponse = .{
            .ok = false,
            .@"error" = error_text,
            .stdout = stdout_capture.written(),
            .stderr = stderr_capture.written(),
            .stdout_truncated = stdout_capture.truncated,
            .stderr_truncated = stderr_capture.truncated,
        };
        return try jsonifyAlloc(allocator, payload);
    }

    var value = eval_value.?;
    defer value.deinit(allocator);
    const rendered = try lisp.valueToStringAlloc(allocator, value);
    defer allocator.free(rendered);

    const payload: EvalResponse = .{
        .ok = true,
        .value = rendered,
        .stdout = stdout_capture.written(),
        .stderr = stderr_capture.written(),
        .stdout_truncated = stdout_capture.truncated,
        .stderr_truncated = stderr_capture.truncated,
    };
    return try jsonifyAlloc(allocator, payload);
}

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

fn formatErrorAlloc(allocator: std.mem.Allocator, err: anyerror) std.mem.Allocator.Error![]u8 {
    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    lisp.writeError(&out.writer, err) catch return error.OutOfMemory;
    return try out.toOwnedSlice();
}

fn jsonifyAlloc(allocator: std.mem.Allocator, payload: anytype) std.mem.Allocator.Error![]u8 {
    var out = std.io.Writer.Allocating.init(allocator);
    defer out.deinit();
    std.json.Stringify.value(payload, .{}, &out.writer) catch return error.OutOfMemory;
    return try out.toOwnedSlice();
}

fn writeJsonErrorAlloc(message: []const u8) std.mem.Allocator.Error!u32 {
    const payload: EvalResponse = .{
        .ok = false,
        .@"error" = message,
        .stdout = "",
        .stderr = "",
    };
    const json = try jsonifyAlloc(wasm_allocator, payload);
    last_result_len = json.len;
    return @intFromPtr(json.ptr);
}

const CappedCapture = struct {
    buf: []u8,
    len: usize = 0,
    truncated: bool = false,
    writer: std.io.Writer,

    fn init(buf: []u8) CappedCapture {
        return .{
            .buf = buf,
            .writer = .{
                .vtable = &.{ .drain = drain },
                .buffer = &.{},
            },
        };
    }

    fn written(self: *const CappedCapture) []const u8 {
        return self.buf[0..self.len];
    }

    fn append(self: *CappedCapture, bytes: []const u8) void {
        const remaining = self.buf.len - self.len;
        if (remaining == 0) {
            self.truncated = true;
            return;
        }

        const n = @min(remaining, bytes.len);
        @memcpy(self.buf[self.len..][0..n], bytes[0..n]);
        self.len += n;
        if (n != bytes.len) self.truncated = true;
    }

    fn drain(io_w: *std.io.Writer, data: []const []const u8, splat: usize) std.io.Writer.Error!usize {
        const self: *CappedCapture = @alignCast(@fieldParentPtr("writer", io_w));
        if (data.len == 0) unreachable;

        var consumed: usize = 0;
        if (data.len > 1) {
            for (data[0 .. data.len - 1]) |bytes| {
                consumed += bytes.len;
                self.append(bytes);
            }
        }

        const pattern = data[data.len - 1];
        for (0..splat) |_| {
            consumed += pattern.len;
            self.append(pattern);
        }

        return consumed;
    }
};

const std = @import("std");
const zsh_lisp = @import("zsh_lisp");

const index_html = @embedFile("assets/playground/index.html");
const max_eval_body_bytes: usize = 1024 * 1024;
const default_max_print_capture_bytes: usize = 256 * 1024;

pub const Options = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 0,
};

pub fn serve(allocator: std.mem.Allocator, options: Options) !void {
    var runtime = try zsh_lisp.Runtime.init(allocator);
    defer runtime.deinit();

    const address = try std.net.Address.parseIp(options.host, options.port);
    var server = try address.listen(.{ .reuse_address = true });
    defer server.deinit();

    const actual_port = server.listen_address.getPort();
    try logListening(options.host, actual_port);

    while (true) {
        const conn = server.accept() catch |err| switch (err) {
            error.ConnectionAborted,
            error.ConnectionResetByPeer,
            => continue,
            else => return err,
        };

        handleConnection(allocator, &runtime, conn) catch |err| {
            logConnectionError(err) catch {};
        };
    }
}

fn logListening(host: []const u8, port: u16) !void {
    var stderr_buf: [256]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;
    try stderr.print("playground listening on http://{s}:{d}\n", .{ host, port });
    try stderr.flush();
}

fn logConnectionError(err: anyerror) !void {
    var stderr_buf: [256]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;
    try stderr.print("playground connection error: {s}\n", .{@errorName(err)});
    try stderr.flush();
}

fn handleConnection(
    allocator: std.mem.Allocator,
    runtime: *zsh_lisp.Runtime,
    conn: std.net.Server.Connection,
) !void {
    defer conn.stream.close();

    var in_buf: [16 * 1024]u8 = undefined;
    var in_reader = conn.stream.reader(&in_buf);
    var out_buf: [16 * 1024]u8 = undefined;
    var out_writer = conn.stream.writer(&out_buf);

    var http_server = std.http.Server.init(in_reader.interface(), &out_writer.interface);
    while (true) {
        var req = http_server.receiveHead() catch |err| switch (err) {
            error.HttpConnectionClosing => return,
            error.HttpRequestTruncated => return,
            else => return err,
        };
        handleRequest(allocator, runtime, &req) catch |err| {
            respondText(&req, .internal_server_error, "text/plain; charset=utf-8", "Internal Server Error\n") catch {};
            return err;
        };
    }
}

fn handleRequest(
    allocator: std.mem.Allocator,
    runtime: *zsh_lisp.Runtime,
    req: *std.http.Server.Request,
) !void {
    const path = targetPath(req.head.target);
    if (req.head.method == .GET and std.mem.eql(u8, path, "/")) {
        return respondText(req, .ok, "text/html; charset=utf-8", index_html);
    }

    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/reset")) {
        const next_runtime = try zsh_lisp.Runtime.init(allocator);
        var prev_runtime = runtime.*;
        runtime.* = next_runtime;
        prev_runtime.deinit();
        return respondJson(allocator, req, .ok, .{ .ok = true });
    }

    if (req.head.method == .POST and std.mem.eql(u8, path, "/api/eval")) {
        const body = readBodyAlloc(allocator, req, max_eval_body_bytes) catch |err| switch (err) {
            error.StreamTooLong => return respondEvalError(allocator, req, .payload_too_large, "Request body too large"),
            error.HttpExpectationFailed => return respondEvalError(allocator, req, .expectation_failed, "Expectation Failed"),
            else => return err,
        };
        defer allocator.free(body);

        const parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
            return respondEvalError(allocator, req, .bad_request, "Invalid JSON");
        };
        defer parsed.deinit();

        if (parsed.value != .object) {
            return respondEvalError(allocator, req, .bad_request, "Invalid JSON");
        }
        const code_val = parsed.value.object.get("code") orelse {
            return respondEvalError(allocator, req, .bad_request, "Expected JSON object with string field: code");
        };
        if (code_val != .string) {
            return respondEvalError(allocator, req, .bad_request, "Expected JSON object with string field: code");
        }
        const code = code_val.string;

        var result = try evalAlloc(allocator, runtime, code, default_max_print_capture_bytes);
        defer result.deinit(allocator);

        const payload: EvalResponse = .{
            .ok = result.ok,
            .value = if (result.value) |v| v else null,
            .@"error" = if (result.@"error") |e| e else null,
            .stdout = result.stdout,
            .stderr = result.stderr,
            .stdout_truncated = result.stdout_truncated,
            .stderr_truncated = result.stderr_truncated,
            .stdout_is_base64 = result.stdout_is_base64,
            .stderr_is_base64 = result.stderr_is_base64,
        };
        return respondJson(allocator, req, .ok, payload);
    }

    return respondText(req, .not_found, "text/plain; charset=utf-8", "Not Found\n");
}

fn targetPath(target: []const u8) []const u8 {
    const q = std.mem.indexOfScalar(u8, target, '?') orelse return target;
    return target[0..q];
}

fn respondText(
    req: *std.http.Server.Request,
    status: std.http.Status,
    content_type: []const u8,
    body: []const u8,
) !void {
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = content_type },
        .{ .name = "cache-control", .value = "no-store" },
    };
    try req.respond(body, .{ .status = status, .keep_alive = false, .extra_headers = &headers });
}

fn respondJson(allocator: std.mem.Allocator, req: *std.http.Server.Request, status: std.http.Status, payload: anytype) !void {
    var out = std.io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try std.json.Stringify.value(payload, .{}, &out.writer);

    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = "application/json; charset=utf-8" },
        .{ .name = "cache-control", .value = "no-store" },
    };
    try req.respond(out.written(), .{ .status = status, .keep_alive = false, .extra_headers = &headers });
}

fn respondEvalError(
    allocator: std.mem.Allocator,
    req: *std.http.Server.Request,
    status: std.http.Status,
    message: []const u8,
) !void {
    return respondJson(allocator, req, status, .{
        .ok = false,
        .@"error" = message,
        .stdout = "",
        .stderr = "",
    });
}

fn readBodyAlloc(allocator: std.mem.Allocator, req: *std.http.Server.Request, max_bytes: usize) ![]u8 {
    var body_buf: [8 * 1024]u8 = undefined;
    const reader = req.readerExpectContinue(&body_buf) catch |err| switch (err) {
        error.HttpExpectationFailed => return error.HttpExpectationFailed,
        error.WriteFailed => return error.WriteFailed,
    };
    return try reader.allocRemaining(allocator, std.io.Limit.limited(max_bytes));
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

const EvalResult = struct {
    ok: bool,
    value: ?[]u8,
    @"error": ?[]u8,
    stdout: []u8,
    stderr: []u8,
    stdout_truncated: bool,
    stderr_truncated: bool,
    stdout_is_base64: bool,
    stderr_is_base64: bool,

    fn deinit(self: *EvalResult, allocator: std.mem.Allocator) void {
        if (self.value) |buf| allocator.free(buf);
        if (self.@"error") |buf| allocator.free(buf);
        allocator.free(self.stdout);
        allocator.free(self.stderr);
        self.* = undefined;
    }
};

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

fn evalAlloc(
    allocator: std.mem.Allocator,
    runtime: *zsh_lisp.Runtime,
    code: []const u8,
    max_print_capture_bytes: usize,
) !EvalResult {
    const stdout_buf = try allocator.alloc(u8, max_print_capture_bytes);
    defer allocator.free(stdout_buf);
    const stderr_buf = try allocator.alloc(u8, max_print_capture_bytes);
    defer allocator.free(stderr_buf);

    var stdout_capture = CappedCapture.init(stdout_buf);
    var stderr_capture = CappedCapture.init(stderr_buf);

    const prev_out = zsh_lisp.lisp.setStdoutWriter(&stdout_capture.writer);
    defer _ = zsh_lisp.lisp.setStdoutWriter(prev_out);
    const prev_err = zsh_lisp.lisp.setStderrWriter(&stderr_capture.writer);
    defer _ = zsh_lisp.lisp.setStderrWriter(prev_err);

    var eval_value: ?zsh_lisp.lisp.Value = null;
    var eval_err: ?anyerror = null;
    if (runtime.evalSource(null, code)) |value| {
        eval_value = value;
    } else |err| {
        eval_err = err;
    }

    var stdout_bytes = try allocator.dupe(u8, stdout_capture.written());
    errdefer allocator.free(stdout_bytes);
    var stderr_bytes = try allocator.dupe(u8, stderr_capture.written());
    errdefer allocator.free(stderr_bytes);

    const stdout_encoded = try jsonStringOrBase64(allocator, stdout_bytes);
    stdout_bytes = stdout_encoded.bytes;
    errdefer allocator.free(stdout_bytes);

    const stderr_encoded = try jsonStringOrBase64(allocator, stderr_bytes);
    stderr_bytes = stderr_encoded.bytes;
    errdefer allocator.free(stderr_bytes);

    if (eval_err) |err| {
        const error_text = try runtime.formatErrorAlloc(err);
        errdefer allocator.free(error_text);
        return .{
            .ok = false,
            .value = null,
            .@"error" = error_text,
            .stdout = stdout_bytes,
            .stderr = stderr_bytes,
            .stdout_truncated = stdout_capture.truncated,
            .stderr_truncated = stderr_capture.truncated,
            .stdout_is_base64 = stdout_encoded.is_base64,
            .stderr_is_base64 = stderr_encoded.is_base64,
        };
    }

    var value = eval_value.?;
    defer value.deinit(allocator);
    const rendered = try zsh_lisp.lisp.valueToStringAlloc(allocator, value);
    errdefer allocator.free(rendered);
    return .{
        .ok = true,
        .value = rendered,
        .@"error" = null,
        .stdout = stdout_bytes,
        .stderr = stderr_bytes,
        .stdout_truncated = stdout_capture.truncated,
        .stderr_truncated = stderr_capture.truncated,
        .stdout_is_base64 = stdout_encoded.is_base64,
        .stderr_is_base64 = stderr_encoded.is_base64,
    };
}

const JsonEncodedBytes = struct {
    bytes: []u8,
    is_base64: bool,
};

fn jsonStringOrBase64(allocator: std.mem.Allocator, bytes: []u8) !JsonEncodedBytes {
    if (std.unicode.utf8ValidateSlice(bytes)) return .{ .bytes = bytes, .is_base64 = false };

    const b64 = try base64Alloc(allocator, bytes);
    allocator.free(bytes);
    return .{ .bytes = b64, .is_base64 = true };
}

fn base64Alloc(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const size = encoder.calcSize(bytes.len);
    const buf = try allocator.alloc(u8, size);
    _ = encoder.encode(buf, bytes);
    return buf;
}

test "targetPath strips query string" {
    try std.testing.expectEqualStrings("/", targetPath("/?a=b"));
    try std.testing.expectEqualStrings("/api/eval", targetPath("/api/eval?x=1"));
    try std.testing.expectEqualStrings("/api/eval", targetPath("/api/eval"));
}

test "evalAlloc returns value and captures stdout/stderr" {
    const allocator = std.testing.allocator;

    var runtime = try zsh_lisp.Runtime.init(allocator);
    defer runtime.deinit();

    {
        var result = try evalAlloc(allocator, &runtime, "(+ 1 2)", default_max_print_capture_bytes);
        defer result.deinit(allocator);
        try std.testing.expect(result.ok);
        try std.testing.expectEqualStrings("3", result.value.?);
        try std.testing.expectEqualStrings("", result.stdout);
        try std.testing.expectEqualStrings("", result.stderr);
        try std.testing.expect(!result.stdout_truncated);
        try std.testing.expect(!result.stderr_truncated);
        try std.testing.expect(!result.stdout_is_base64);
        try std.testing.expect(!result.stderr_is_base64);
    }

    {
        var result = try evalAlloc(allocator, &runtime, "(do (println \"hi\") (eprintln \"oops\") nil)", default_max_print_capture_bytes);
        defer result.deinit(allocator);
        try std.testing.expect(result.ok);
        try std.testing.expectEqualStrings("nil", result.value.?);
        try std.testing.expectEqualStrings("hi\n", result.stdout);
        try std.testing.expectEqualStrings("oops\n", result.stderr);
        try std.testing.expect(!result.stdout_truncated);
        try std.testing.expect(!result.stderr_truncated);
        try std.testing.expect(!result.stdout_is_base64);
        try std.testing.expect(!result.stderr_is_base64);
    }
}

test "evalAlloc returns formatted errors" {
    const allocator = std.testing.allocator;

    var runtime = try zsh_lisp.Runtime.init(allocator);
    defer runtime.deinit();

    var result = try evalAlloc(allocator, &runtime, "(+ 1)", default_max_print_capture_bytes);
    defer result.deinit(allocator);
    try std.testing.expect(!result.ok);
    try std.testing.expect(result.@"error" != null);
    try std.testing.expect(result.@"error".?.len != 0);
    try std.testing.expect(!result.stdout_is_base64);
    try std.testing.expect(!result.stderr_is_base64);
}

test "evalAlloc truncates stdout/stderr capture" {
    const allocator = std.testing.allocator;

    var runtime = try zsh_lisp.Runtime.init(allocator);
    defer runtime.deinit();

    var long: [20]u8 = undefined;
    @memset(&long, 'a');
    const code = try std.fmt.allocPrint(allocator, "(println \"{s}\")", .{long[0..]});
    defer allocator.free(code);

    var result = try evalAlloc(allocator, &runtime, code, 8);
    defer result.deinit(allocator);
    try std.testing.expect(result.ok);
    try std.testing.expect(result.stdout_truncated);
    try std.testing.expect(!result.stdout_is_base64);
    try std.testing.expectEqualStrings("aaaaaaaa", result.stdout);
}

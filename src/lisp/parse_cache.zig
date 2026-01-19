const std = @import("std");

const reader = @import("reader.zig");
const MapEntry = @import("value.zig").MapEntry;
const Value = @import("value.zig").Value;

const Span = reader.Span;
const SourceMap = reader.SourceMap;

const cache_magic = "ZLPC";
const cache_version: u32 = 2;
const max_cache_bytes = 64 * 1024 * 1024;

const DecodeError = std.mem.Allocator.Error || error{
    InvalidCache,
    UnexpectedEof,
};

pub const CacheMeta = struct {
    source_len: u64,
    source_mtime: i64,
    base_offset: u32,
};

pub const ReadCachedFileResult = struct {
    forms: []Value,
    source_map: SourceMap,
    base_offset: usize,
};

const WireTag = enum(u8) {
    nil = 0,
    boolean = 1,
    integer = 2,
    float = 3,
    string = 4,
    symbol = 5,
    keyword = 6,
    list = 7,
    vector = 8,
    map = 9,
    set = 10,
};

const TokenDecoding = enum {
    owned,
    /// Borrow token bytes directly from the cache file contents (no per-token allocation/copy).
    ///
    /// The caller must ensure the returned values are deinitialized using an allocator with
    /// no-op `free` semantics (e.g. an arena allocator), since tokens are not individually owned.
    borrowed,
};

pub fn readAllWithSourceMapCached(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: ?[]const u8,
    input: []const u8,
    cache_meta: ?CacheMeta,
    cache_hit_out: ?*bool,
) reader.ReadError!reader.ReadAllWithSourceMapResult {
    return readAllWithSourceMapCachedWithMode(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out, .owned);
}

pub fn readAllWithSourceMapCachedNoCopy(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: ?[]const u8,
    input: []const u8,
    cache_meta: ?CacheMeta,
    cache_hit_out: ?*bool,
) reader.ReadError!reader.ReadAllWithSourceMapResult {
    return readAllWithSourceMapCachedWithMode(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out, .borrowed);
}

fn readAllWithSourceMapCachedWithMode(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: ?[]const u8,
    input: []const u8,
    cache_meta: ?CacheMeta,
    cache_hit_out: ?*bool,
    token_decoding: TokenDecoding,
) reader.ReadError!reader.ReadAllWithSourceMapResult {
    if (cache_hit_out) |out| out.* = false;
    const key_path = cache_key_path orelse return reader.readAllWithSourceMap(allocator, input);

    const source_hash = blake3Hash(input);
    const path_hash = blake3Hash(key_path);

    var cache_dir = openCacheDir(cache_root) catch return reader.readAllWithSourceMap(allocator, input);
    defer cache_dir.close();

    const cache_name = try cacheFileNameAlloc(allocator, path_hash);
    defer allocator.free(cache_name);

    if (readCacheAllocWithMode(allocator, cache_dir, cache_name, source_hash, token_decoding) catch null) |cached| {
        if (cache_hit_out) |out| out.* = true;
        if (cache_meta) |meta| {
            if (cached.meta.source_len != meta.source_len or cached.meta.source_mtime != meta.source_mtime or cached.meta.base_offset != meta.base_offset) {
                const parsed: reader.ReadAllWithSourceMapResult = .{
                    .forms = cached.forms,
                    .source_map = cached.source_map,
                };
                writeCache(cache_dir, cache_name, source_hash, meta, &parsed) catch {};
            }
        }
        return .{ .forms = cached.forms, .source_map = cached.source_map };
    }

    var parsed = try reader.readAllWithSourceMap(allocator, input);
    errdefer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const meta: CacheMeta = cache_meta orelse .{
        .source_len = input.len,
        .source_mtime = 0,
        .base_offset = 0,
    };
    writeCache(cache_dir, cache_name, source_hash, meta, &parsed) catch {};
    return parsed;
}

pub fn readCacheForFileAlloc(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: []const u8,
    source_len: u64,
    source_mtime: i64,
    cache_hit_out: ?*bool,
) std.mem.Allocator.Error!?ReadCachedFileResult {
    return readCacheForFileAllocWithMode(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out, .owned);
}

/// Like `readCacheForFileAlloc`, but avoids allocating/copying token bytes by borrowing slices
/// directly from the cache file contents.
///
/// This is only safe when the caller deinitializes the returned values using an allocator with
/// no-op `free` semantics (e.g. an arena allocator).
pub fn readCacheForFileNoCopyAlloc(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: []const u8,
    source_len: u64,
    source_mtime: i64,
    cache_hit_out: ?*bool,
) std.mem.Allocator.Error!?ReadCachedFileResult {
    return readCacheForFileAllocWithMode(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out, .borrowed);
}

fn readCacheForFileAllocWithMode(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: []const u8,
    source_len: u64,
    source_mtime: i64,
    cache_hit_out: ?*bool,
    token_decoding: TokenDecoding,
) std.mem.Allocator.Error!?ReadCachedFileResult {
    if (cache_hit_out) |out| out.* = false;

    const path_hash = blake3Hash(cache_key_path);

    var cache_dir = openCacheDir(cache_root) catch return null;
    defer cache_dir.close();

    const cache_name = try cacheFileNameAlloc(allocator, path_hash);
    defer allocator.free(cache_name);

    const cached = try readCacheAllocByMetadataWithMode(allocator, cache_dir, cache_name, source_len, source_mtime, token_decoding) orelse return null;

    if (cache_hit_out) |out| out.* = true;
    return .{
        .forms = cached.forms,
        .source_map = cached.source_map,
        .base_offset = @intCast(cached.meta.base_offset),
    };
}

fn openCacheDir(cache_root: std.fs.Dir) !std.fs.Dir {
    const rel_path = ".zsh-lisp/cache/parse";
    try cache_root.makePath(rel_path);
    return try cache_root.openDir(rel_path, .{});
}

fn cacheFileNameAlloc(allocator: std.mem.Allocator, digest: [32]u8) std.mem.Allocator.Error![]u8 {
    const hex = std.fmt.bytesToHex(digest, .lower);
    return std.fmt.allocPrint(allocator, "{s}.zlpc", .{hex[0..]});
}

const CacheContents = struct {
    forms: []Value,
    source_map: SourceMap,
    meta: CacheMeta,
};

const DecodedForms = struct {
    forms: []Value,
    source_map: SourceMap,
};

fn decodeFormsAlloc(
    allocator: std.mem.Allocator,
    r: *BytesReader,
    forms_len: usize,
    token_decoding: TokenDecoding,
) std.mem.Allocator.Error!?DecodedForms {
    var source_map: SourceMap = .empty;
    errdefer source_map.deinit(allocator);

    const forms = allocator.alloc(Value, forms_len) catch |err| {
        source_map.deinit(allocator);
        return err;
    };
    var i: usize = 0;
    errdefer deinitValuesPrefix(allocator, forms, i);

    while (i < forms_len) : (i += 1) {
        forms[i] = readValueAlloc(allocator, r, &source_map, token_decoding) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                deinitValuesPrefix(allocator, forms, i);
                source_map.deinit(allocator);
                return null;
            },
        };
    }

    return .{ .forms = forms, .source_map = source_map };
}

fn readCacheAllocWithMode(
    allocator: std.mem.Allocator,
    cache_dir: std.fs.Dir,
    cache_name: []const u8,
    expected_hash: [32]u8,
    token_decoding: TokenDecoding,
) std.mem.Allocator.Error!?CacheContents {
    const file = cache_dir.openFile(cache_name, .{}) catch return null;
    defer file.close();

    const bytes = file.readToEndAlloc(allocator, max_cache_bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var keep_bytes = false;
    defer if (!keep_bytes) allocator.free(bytes);

    var r: BytesReader = .{ .bytes = bytes };

    const magic = r.readBytes(cache_magic.len) catch return null;
    if (!std.mem.eql(u8, magic, cache_magic)) return null;

    const version = r.readIntLittle(u32) catch return null;
    if (version != cache_version) return null;

    const digest_bytes = r.readBytes(expected_hash.len) catch return null;
    var digest: [32]u8 = undefined;
    std.mem.copyForwards(u8, digest[0..], digest_bytes);
    if (!std.mem.eql(u8, digest[0..], expected_hash[0..])) return null;

    const source_len = r.readIntLittle(u64) catch return null;
    const source_mtime = r.readIntLittle(i64) catch return null;
    const base_offset = r.readIntLittle(u32) catch return null;

    const forms_len_u32 = r.readIntLittle(u32) catch return null;
    const forms_len: usize = @intCast(forms_len_u32);

    const decoded = try decodeFormsAlloc(allocator, &r, forms_len, token_decoding) orelse return null;
    keep_bytes = token_decoding == .borrowed;

    return .{
        .forms = decoded.forms,
        .source_map = decoded.source_map,
        .meta = .{
            .source_len = source_len,
            .source_mtime = source_mtime,
            .base_offset = base_offset,
        },
    };
}

fn readCacheAllocByMetadataWithMode(
    allocator: std.mem.Allocator,
    cache_dir: std.fs.Dir,
    cache_name: []const u8,
    expected_source_len: u64,
    expected_source_mtime: i64,
    token_decoding: TokenDecoding,
) std.mem.Allocator.Error!?CacheContents {
    const file = cache_dir.openFile(cache_name, .{}) catch return null;
    defer file.close();

    const bytes = file.readToEndAlloc(allocator, max_cache_bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var keep_bytes = false;
    defer if (!keep_bytes) allocator.free(bytes);

    var r: BytesReader = .{ .bytes = bytes };

    const magic = r.readBytes(cache_magic.len) catch return null;
    if (!std.mem.eql(u8, magic, cache_magic)) return null;

    const version = r.readIntLittle(u32) catch return null;
    if (version != cache_version) return null;

    _ = r.readBytes(32) catch return null;

    const source_len = r.readIntLittle(u64) catch return null;
    const source_mtime = r.readIntLittle(i64) catch return null;
    const base_offset = r.readIntLittle(u32) catch return null;

    if (source_len != expected_source_len or source_mtime != expected_source_mtime) return null;

    const forms_len_u32 = r.readIntLittle(u32) catch return null;
    const forms_len: usize = @intCast(forms_len_u32);

    const decoded = try decodeFormsAlloc(allocator, &r, forms_len, token_decoding) orelse return null;
    keep_bytes = token_decoding == .borrowed;

    return .{
        .forms = decoded.forms,
        .source_map = decoded.source_map,
        .meta = .{
            .source_len = source_len,
            .source_mtime = source_mtime,
            .base_offset = base_offset,
        },
    };
}

fn writeCache(
    cache_dir: std.fs.Dir,
    cache_name: []const u8,
    digest: [32]u8,
    meta: CacheMeta,
    parsed: *const reader.ReadAllWithSourceMapResult,
) !void {
    var nonce: [8]u8 = undefined;
    std.crypto.random.bytes(&nonce);
    const nonce_hex = std.fmt.bytesToHex(nonce, .lower);

    var tmp_name_buf: [512]u8 = undefined;
    const tmp_name = try std.fmt.bufPrint(&tmp_name_buf, "{s}.{s}.tmp", .{ cache_name, nonce_hex[0..] });

    var file = try cache_dir.createFile(tmp_name, .{ .truncate = true });
    defer file.close();

    var buf: [4096]u8 = undefined;
    var file_writer = file.writer(&buf);
    const w = &file_writer.interface;

    try w.writeAll(cache_magic);
    try writeIntLittle(w, u32, cache_version);
    try w.writeAll(digest[0..]);
    try writeIntLittle(w, u64, meta.source_len);
    try writeIntLittle(w, i64, meta.source_mtime);
    try writeIntLittle(w, u32, meta.base_offset);
    try writeIntLittle(w, u32, @intCast(parsed.forms.len));

    for (parsed.forms) |form| {
        try writeValue(w, &parsed.source_map, form);
    }

    try w.flush();

    cache_dir.deleteFile(cache_name) catch {};
    try cache_dir.rename(tmp_name, cache_name);
}

fn writeValue(w: *std.io.Writer, source_map: *const SourceMap, value: Value) !void {
    switch (value) {
        .nil => try w.writeByte(@intFromEnum(WireTag.nil)),
        .boolean => |b| {
            try w.writeByte(@intFromEnum(WireTag.boolean));
            try w.writeByte(if (b) 1 else 0);
        },
        .integer => |v| {
            try w.writeByte(@intFromEnum(WireTag.integer));
            try writeIntLittle(w, i64, v);
        },
        .float => |v| {
            try w.writeByte(@intFromEnum(WireTag.float));
            const bits: u64 = @bitCast(v);
            try writeIntLittle(w, u64, bits);
        },
        .string => |buf| {
            try w.writeByte(@intFromEnum(WireTag.string));
            try writeToken(w, source_map, buf);
        },
        .symbol => |buf| {
            try w.writeByte(@intFromEnum(WireTag.symbol));
            try writeToken(w, source_map, buf);
        },
        .keyword => |buf| {
            try w.writeByte(@intFromEnum(WireTag.keyword));
            try writeToken(w, source_map, buf);
        },
        .list => |items| {
            try w.writeByte(@intFromEnum(WireTag.list));
            try writeIntLittle(w, u32, @intCast(items.len));
            for (items) |item| try writeValue(w, source_map, item);
        },
        .vector => |items| {
            try w.writeByte(@intFromEnum(WireTag.vector));
            try writeIntLittle(w, u32, @intCast(items.len));
            for (items) |item| try writeValue(w, source_map, item);
        },
        .set => |items| {
            try w.writeByte(@intFromEnum(WireTag.set));
            try writeIntLittle(w, u32, @intCast(items.len));
            for (items) |item| try writeValue(w, source_map, item);
        },
        .map => |entries| {
            try w.writeByte(@intFromEnum(WireTag.map));
            try writeIntLittle(w, u32, @intCast(entries.len));
            for (entries) |entry| {
                try writeValue(w, source_map, entry.key);
                try writeValue(w, source_map, entry.value);
            }
        },
        else => return error.UnsupportedValueInCache,
    }
}

fn writeToken(w: *std.io.Writer, source_map: *const SourceMap, buf: []const u8) !void {
    try writeBytes(w, buf);

    const span: Span = source_map.get(.{ .ptr = @intFromPtr(buf.ptr), .len = buf.len }) orelse .{ .start = 0, .end = 0 };
    try writeIntLittle(w, u32, @intCast(span.start));
    try writeIntLittle(w, u32, @intCast(span.end));
}

fn readValueAlloc(
    allocator: std.mem.Allocator,
    r: *BytesReader,
    source_map: *SourceMap,
    token_decoding: TokenDecoding,
) DecodeError!Value {
    const tag_byte = try r.readByte();
    if (tag_byte > @intFromEnum(WireTag.set)) return error.InvalidCache;
    const tag: WireTag = @enumFromInt(tag_byte);

    return switch (tag) {
        .nil => .nil,
        .boolean => .{ .boolean = (try r.readByte()) != 0 },
        .integer => .{ .integer = try r.readIntLittle(i64) },
        .float => blk: {
            const bits = try r.readIntLittle(u64);
            const f: f64 = @bitCast(bits);
            break :blk .{ .float = f };
        },
        .string => .{ .string = try readToken(allocator, r, source_map, token_decoding) },
        .symbol => .{ .symbol = try readToken(allocator, r, source_map, token_decoding) },
        .keyword => .{ .keyword = try readToken(allocator, r, source_map, token_decoding) },
        .list => .{ .list = try readValuesAlloc(allocator, r, source_map, token_decoding) },
        .vector => .{ .vector = try readValuesAlloc(allocator, r, source_map, token_decoding) },
        .set => .{ .set = try readValuesAlloc(allocator, r, source_map, token_decoding) },
        .map => .{ .map = try readEntriesAlloc(allocator, r, source_map, token_decoding) },
    };
}

fn readValuesAlloc(
    allocator: std.mem.Allocator,
    r: *BytesReader,
    source_map: *SourceMap,
    token_decoding: TokenDecoding,
) DecodeError![]Value {
    const len_u32 = try r.readIntLittle(u32);
    const len: usize = @intCast(len_u32);

    const out = try allocator.alloc(Value, len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*v| v.deinit(allocator);
        allocator.free(out);
    }

    while (i < len) : (i += 1) {
        out[i] = try readValueAlloc(allocator, r, source_map, token_decoding);
    }

    return out;
}

fn readEntriesAlloc(
    allocator: std.mem.Allocator,
    r: *BytesReader,
    source_map: *SourceMap,
    token_decoding: TokenDecoding,
) DecodeError![]MapEntry {
    const len_u32 = try r.readIntLittle(u32);
    const len: usize = @intCast(len_u32);

    const out = try allocator.alloc(MapEntry, len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(out);
    }

    while (i < len) : (i += 1) {
        var key = try readValueAlloc(allocator, r, source_map, token_decoding);
        errdefer key.deinit(allocator);
        const value = try readValueAlloc(allocator, r, source_map, token_decoding);
        out[i] = .{ .key = key, .value = value };
    }

    return out;
}

fn readToken(allocator: std.mem.Allocator, r: *BytesReader, source_map: *SourceMap, token_decoding: TokenDecoding) DecodeError![]u8 {
    return switch (token_decoding) {
        .owned => readTokenAlloc(allocator, r, source_map),
        .borrowed => readTokenBorrowed(allocator, r, source_map),
    };
}

fn readTokenAlloc(allocator: std.mem.Allocator, r: *BytesReader, source_map: *SourceMap) DecodeError![]u8 {
    const token_bytes = try readBytesAlloc(allocator, r);
    errdefer allocator.free(token_bytes);

    const start = try r.readIntLittle(u32);
    const end = try r.readIntLittle(u32);
    try source_map.put(allocator, .{ .ptr = @intFromPtr(token_bytes.ptr), .len = token_bytes.len }, .{
        .start = @intCast(start),
        .end = @intCast(end),
    });
    return token_bytes;
}

fn readTokenBorrowed(allocator: std.mem.Allocator, r: *BytesReader, source_map: *SourceMap) DecodeError![]u8 {
    const token_bytes = try readBytesBorrowed(r);
    const start = try r.readIntLittle(u32);
    const end = try r.readIntLittle(u32);
    try source_map.put(allocator, .{ .ptr = @intFromPtr(token_bytes.ptr), .len = token_bytes.len }, .{
        .start = @intCast(start),
        .end = @intCast(end),
    });
    return token_bytes;
}

fn writeBytes(w: *std.io.Writer, buf: []const u8) !void {
    try writeIntLittle(w, u32, @intCast(buf.len));
    try w.writeAll(buf);
}

fn readBytesAlloc(allocator: std.mem.Allocator, r: *BytesReader) DecodeError![]u8 {
    const len_u32 = try r.readIntLittle(u32);
    const len: usize = @intCast(len_u32);
    const bytes = try r.readBytes(len);
    return try allocator.dupe(u8, bytes);
}

fn readBytesBorrowed(r: *BytesReader) DecodeError![]u8 {
    const len_u32 = try r.readIntLittle(u32);
    const len: usize = @intCast(len_u32);
    const bytes = try r.readBytes(len);
    return @constCast(bytes);
}

fn writeIntLittle(w: *std.io.Writer, comptime T: type, value: T) !void {
    var buf: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, buf[0..], value, .little);
    try w.writeAll(buf[0..]);
}

const BytesReader = struct {
    bytes: []const u8,
    index: usize = 0,

    fn readByte(self: *BytesReader) DecodeError!u8 {
        if (self.index >= self.bytes.len) return error.UnexpectedEof;
        const out = self.bytes[self.index];
        self.index += 1;
        return out;
    }

    fn readBytes(self: *BytesReader, len: usize) DecodeError![]const u8 {
        if (len > self.bytes.len - self.index) return error.UnexpectedEof;
        const out = self.bytes[self.index .. self.index + len];
        self.index += len;
        return out;
    }

    fn readIntLittle(self: *BytesReader, comptime T: type) DecodeError!T {
        const buf = try self.readBytes(@sizeOf(T));
        return std.mem.readInt(T, buf[0..@sizeOf(T)], .little);
    }
};

fn blake3Hash(bytes: []const u8) [32]u8 {
    var hasher = std.crypto.hash.Blake3.init(.{});
    hasher.update(bytes);
    var out: [32]u8 = undefined;
    hasher.final(&out);
    return out;
}

fn deinitValuesPrefix(allocator: std.mem.Allocator, values: []Value, len: usize) void {
    for (values[0..len]) |*item| item.deinit(allocator);
    allocator.free(values);
}

test "readAllWithSourceMapCached writes and reads cache with spans" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = "(foo 1)\n(bar)";

    var hit = false;
    var parsed1 = try readAllWithSourceMapCached(allocator, tmp.dir, "main.zl", input, null, &hit);
    try std.testing.expect(!hit);
    defer {
        for (parsed1.forms) |*form| form.deinit(allocator);
        allocator.free(parsed1.forms);
        parsed1.source_map.deinit(allocator);
    }

    hit = false;
    var parsed2 = try readAllWithSourceMapCached(allocator, tmp.dir, "main.zl", input, null, &hit);
    try std.testing.expect(hit);
    defer {
        for (parsed2.forms) |*form| form.deinit(allocator);
        allocator.free(parsed2.forms);
        parsed2.source_map.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 2), parsed2.forms.len);

    const foo = parsed2.forms[0].list[0].symbol;
    const foo_span = parsed2.source_map.get(.{ .ptr = @intFromPtr(foo.ptr), .len = foo.len });
    try std.testing.expect(foo_span != null);
    try std.testing.expectEqual(@as(usize, 1), foo_span.?.start);
    try std.testing.expectEqual(@as(usize, 4), foo_span.?.end);

    const bar = parsed2.forms[1].list[0].symbol;
    const bar_span = parsed2.source_map.get(.{ .ptr = @intFromPtr(bar.ptr), .len = bar.len });
    try std.testing.expect(bar_span != null);
    try std.testing.expectEqual(@as(usize, 9), bar_span.?.start);
    try std.testing.expectEqual(@as(usize, 12), bar_span.?.end);
}

test "readAllWithSourceMapCachedNoCopy reads cache under arena allocator" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = "(foo 1)\n(bar)";

    {
        var hit = false;
        var parsed = try readAllWithSourceMapCached(allocator, tmp.dir, "main.zl", input, null, &hit);
        try std.testing.expect(!hit);
        defer {
            for (parsed.forms) |*form| form.deinit(allocator);
            allocator.free(parsed.forms);
            parsed.source_map.deinit(allocator);
        }
    }

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    var hit = false;
    const parsed = try readAllWithSourceMapCachedNoCopy(arena_allocator, tmp.dir, "main.zl", input, null, &hit);
    try std.testing.expect(hit);

    try std.testing.expectEqual(@as(usize, 2), parsed.forms.len);
    try std.testing.expect(std.meta.activeTag(parsed.forms[0]) == .list);
    try std.testing.expect(std.meta.activeTag(parsed.forms[1]) == .list);
}

test "readAllWithSourceMapCached updates cache metadata on hash hit" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = "(foo 1)\n(bar)";

    var parsed1 = try readAllWithSourceMapCached(allocator, tmp.dir, "main.zl", input, .{
        .source_len = 123,
        .source_mtime = 1,
        .base_offset = 0,
    }, null);
    defer {
        for (parsed1.forms) |*form| form.deinit(allocator);
        allocator.free(parsed1.forms);
        parsed1.source_map.deinit(allocator);
    }

    var parsed2 = try readAllWithSourceMapCached(allocator, tmp.dir, "main.zl", input, .{
        .source_len = 456,
        .source_mtime = 2,
        .base_offset = 0,
    }, null);
    defer {
        for (parsed2.forms) |*form| form.deinit(allocator);
        allocator.free(parsed2.forms);
        parsed2.source_map.deinit(allocator);
    }

    var cached = try readCacheForFileAlloc(allocator, tmp.dir, "main.zl", 456, 2, null) orelse return error.TestExpectedCacheHit;
    defer {
        for (cached.forms) |*form| form.deinit(allocator);
        allocator.free(cached.forms);
        cached.source_map.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 2), cached.forms.len);
}

const std = @import("std");
const Value = @import("value.zig").Value;
const MapEntry = @import("value.zig").MapEntry;
const reader_diagnostics = @import("reader_diagnostics.zig");

pub const ReadError = std.mem.Allocator.Error || error{
    EmptyInput,
    InvalidKeyword,
    InvalidStringEscape,
    MapMissingValue,
    MismatchedCloseDelimiter,
    TrailingInput,
    UnexpectedChar,
    UnexpectedCloseDelimiter,
    UnexpectedEof,
    UnterminatedDelimited,
    UnterminatedString,
};

pub const Span = struct {
    start: usize,
    end: usize,
};

pub const SpanKey = struct {
    ptr: usize,
    len: usize,
};

pub const SourceMap = std.AutoHashMapUnmanaged(SpanKey, Span);

pub const Reader = struct {
    input: []const u8,
    index: usize = 0,
    line: usize = 1,
    column: usize = 1,
    saw_comment: bool = false,
    source_map: ?*SourceMap = null,

    pub fn init(input: []const u8) Reader {
        return .{ .input = input };
    }

    pub fn initWithSourceMap(input: []const u8, source_map: *SourceMap) Reader {
        return .{ .input = input, .source_map = source_map };
    }

    pub fn location(self: Reader) Location {
        return .{ .index = self.index, .line = self.line, .column = self.column };
    }

    pub fn readNext(self: *Reader, allocator: std.mem.Allocator) ReadError!?Value {
        reader_diagnostics.clearReaderErrorContext();
        self.skipTrivia();
        if (self.eof()) return null;
        return self.readForm(allocator) catch |err| {
            const loc = self.location();
            reader_diagnostics.captureReaderError(err, loc.index, loc.line, loc.column);
            return err;
        };
    }

    pub fn readNextForFmt(self: *Reader, allocator: std.mem.Allocator) ReadError!?ReadFmtItem {
        reader_diagnostics.clearReaderErrorContext();

        while (self.peek()) |ch| {
            if (!std.ascii.isWhitespace(ch)) break;
            _ = self.advance();
        }

        if (self.eof()) return null;

        if (self.peek() == ';') {
            const start = self.index;
            _ = self.advance();
            while (self.peek()) |ch| {
                if (ch == '\n') break;
                _ = self.advance();
            }
            var end = self.index;
            if (end > start and self.input[end - 1] == '\r') end -= 1;
            if (self.peek() == '\n') _ = self.advance();

            return .{ .comment = self.input[start..end] };
        }

        const next = self.readForm(allocator) catch |err| {
            const loc = self.location();
            reader_diagnostics.captureReaderError(err, loc.index, loc.line, loc.column);
            return err;
        };
        return .{ .form = next };
    }

    fn eof(self: Reader) bool {
        return self.index >= self.input.len;
    }

    fn peek(self: Reader) ?u8 {
        if (self.eof()) return null;
        return self.input[self.index];
    }

    fn advance(self: *Reader) ?u8 {
        if (self.eof()) return null;
        const ch = self.input[self.index];
        self.index += 1;
        if (ch == '\n') {
            self.line += 1;
            self.column = 1;
        } else {
            self.column += 1;
        }
        return ch;
    }

    fn skipTrivia(self: *Reader) void {
        while (self.peek()) |ch| {
            if (std.ascii.isWhitespace(ch)) {
                _ = self.advance();
                continue;
            }
            if (ch == ';') {
                self.saw_comment = true;
                _ = self.advance();
                while (self.peek()) |c2| {
                    _ = self.advance();
                    if (c2 == '\n') break;
                }
                continue;
            }
            break;
        }
    }

    fn readForm(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        const ch = self.peek() orelse return error.UnexpectedEof;
        return switch (ch) {
            '(' => self.readDelimited(allocator, .list, ')'),
            '[' => self.readDelimited(allocator, .vector, ']'),
            '{' => self.readMap(allocator),
            '#' => self.readDispatch(allocator),
            '"' => self.readString(allocator),
            '\'' => self.readQuote(allocator),
            ')', ']', '}' => error.UnexpectedCloseDelimiter,
            else => self.readAtom(allocator),
        };
    }

    fn recordSpan(self: *Reader, allocator: std.mem.Allocator, buf: []const u8, start: usize, end: usize) !void {
        const map = self.source_map orelse return;
        try map.put(allocator, .{ .ptr = @intFromPtr(buf.ptr), .len = buf.len }, .{ .start = start, .end = end });
    }

    fn readDispatch(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        if (self.index + 1 < self.input.len and self.input[self.index + 1] == '{') return self.readSet(allocator);
        return self.readAtom(allocator);
    }

    fn readDelimited(self: *Reader, allocator: std.mem.Allocator, kind: DelimitedKind, closer: u8) ReadError!Value {
        _ = self.advance();
        var items = std.array_list.Managed(Value).init(allocator);
        errdefer {
            for (items.items) |*item| item.deinit(allocator);
            items.deinit();
        }

        while (true) {
            self.skipTrivia();
            const ch = self.peek() orelse return error.UnterminatedDelimited;
            if (ch == closer) {
                _ = self.advance();
                break;
            }
            if (ch == ')' or ch == ']' or ch == '}') return error.MismatchedCloseDelimiter;
            {
                var form = try self.readForm(allocator);
                errdefer form.deinit(allocator);
                try items.append(form);
            }
        }

        const owned = try items.toOwnedSlice();
        return switch (kind) {
            .list => .{ .list = owned },
            .vector => .{ .vector = owned },
            .set => .{ .set = owned },
        };
    }

    fn readSet(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        _ = self.advance(); // '#'
        if (self.peek() != '{') return error.UnexpectedChar;
        var parsed = try self.readDelimited(allocator, .set, '}');
        errdefer parsed.deinit(allocator);

        const items = switch (parsed) {
            .set => |set_items| set_items,
            else => unreachable,
        };
        parsed = .nil;

        errdefer {
            for (items) |*item| item.deinit(allocator);
            allocator.free(items);
        }

        var unique = std.array_list.Managed(Value).init(allocator);
        errdefer {
            for (unique.items) |*item| item.deinit(allocator);
            unique.deinit();
        }

        for (items) |*item| {
            if (setContainsValue(unique.items, item.*)) {
                item.deinit(allocator);
                item.* = .nil;
                continue;
            }
            try unique.append(item.*);
            item.* = .nil;
        }

        allocator.free(items);
        return .{ .set = try unique.toOwnedSlice() };
    }

    fn readMap(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        _ = self.advance();
        var entries = std.array_list.Managed(MapEntry).init(allocator);
        errdefer {
            for (entries.items) |*entry| {
                entry.key.deinit(allocator);
                entry.value.deinit(allocator);
            }
            entries.deinit();
        }

        while (true) {
            self.skipTrivia();
            const ch = self.peek() orelse return error.UnterminatedDelimited;
            if (ch == '}') {
                _ = self.advance();
                break;
            }
            if (ch == ')' or ch == ']') return error.MismatchedCloseDelimiter;

            {
                var key = try self.readForm(allocator);
                errdefer key.deinit(allocator);
                self.skipTrivia();
                if (self.peek() == null or self.peek() == '}') return error.MapMissingValue;

                var value = try self.readForm(allocator);
                errdefer value.deinit(allocator);
                if (findEntryIndex(entries.items, key)) |idx| {
                    entries.items[idx].value.deinit(allocator);
                    entries.items[idx].value = value;

                    key.deinit(allocator);
                } else {
                    try entries.append(.{ .key = key, .value = value });
                }
            }
        }

        return .{ .map = try entries.toOwnedSlice() };
    }

    fn readQuote(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        _ = self.advance();
        self.skipTrivia();
        var form = try self.readForm(allocator);
        errdefer form.deinit(allocator);

        const sym_buf = try allocator.dupe(u8, "quote");
        errdefer allocator.free(sym_buf);

        const elems = try allocator.alloc(Value, 2);
        elems[0] = .{ .symbol = sym_buf };
        elems[1] = form;
        return .{ .list = elems };
    }

    fn readString(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        const start_index = self.index;
        _ = self.advance();
        var out = std.array_list.Managed(u8).init(allocator);
        errdefer out.deinit();

        while (true) {
            const ch = self.advance() orelse return error.UnterminatedString;
            switch (ch) {
                '"' => break,
                '\\' => {
                    const esc = self.advance() orelse return error.UnterminatedString;
                    const mapped: u8 = switch (esc) {
                        'n' => '\n',
                        'r' => '\r',
                        't' => '\t',
                        '\\' => '\\',
                        '"' => '"',
                        else => return error.InvalidStringEscape,
                    };
                    try out.append(mapped);
                },
                else => try out.append(ch),
            }
        }

        const owned = try out.toOwnedSlice();
        errdefer allocator.free(owned);
        try self.recordSpan(allocator, owned, start_index, self.index);
        return .{ .string = owned };
    }

    fn readAtom(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        const start = self.index;
        while (self.peek()) |ch| {
            if (isDelimiter(ch)) break;
            _ = self.advance();
        }
        const token = self.input[start..self.index];
        if (token.len == 0) return error.UnexpectedChar;
        const end = self.index;

        if (std.mem.eql(u8, token, "nil")) return .nil;
        if (std.mem.eql(u8, token, "true")) return .{ .boolean = true };
        if (std.mem.eql(u8, token, "false")) return .{ .boolean = false };

        if (token[0] == ':') {
            if (token.len == 1) return error.InvalidKeyword;
            const owned = try allocator.dupe(u8, token[1..]);
            errdefer allocator.free(owned);
            try self.recordSpan(allocator, owned, start, end);
            return .{ .keyword = owned };
        }

        if (parseNumber(token)) |num| return num.toValue();

        const owned = try allocator.dupe(u8, token);
        errdefer allocator.free(owned);
        try self.recordSpan(allocator, owned, start, end);
        return .{ .symbol = owned };
    }
};

pub const Location = struct {
    index: usize,
    line: usize,
    column: usize,
};

pub fn readOne(allocator: std.mem.Allocator, input: []const u8) ReadError!Value {
    var reader = Reader.init(input);
    var value = (try reader.readNext(allocator)) orelse {
        reader_diagnostics.captureReaderError(error.EmptyInput, 0, 1, 1);
        return error.EmptyInput;
    };
    errdefer value.deinit(allocator);
    if (try reader.readNext(allocator)) |extra| {
        var tmp = extra;
        tmp.deinit(allocator);
        const loc = reader.location();
        reader_diagnostics.captureReaderError(error.TrailingInput, loc.index, loc.line, loc.column);
        return error.TrailingInput;
    }
    return value;
}

fn setContainsValue(items: []const Value, needle: Value) bool {
    for (items) |item| {
        if (Value.eql(item, needle)) return true;
    }
    return false;
}

fn findEntryIndex(entries: []const MapEntry, needle: Value) ?usize {
    for (entries, 0..) |entry, idx| {
        if (Value.eql(entry.key, needle)) return idx;
    }
    return null;
}

pub fn readAll(allocator: std.mem.Allocator, input: []const u8) ReadError![]Value {
    const result = try readAllWithMeta(allocator, input);
    return result.forms;
}

pub const ReadAllResult = struct {
    forms: []Value,
    saw_comment: bool,
};

pub fn readAllWithMeta(allocator: std.mem.Allocator, input: []const u8) ReadError!ReadAllResult {
    var reader = Reader.init(input);
    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }
    while (true) {
        var next = try reader.readNext(allocator) orelse break;
        errdefer next.deinit(allocator);
        try out.append(next);
    }
    return .{
        .forms = try out.toOwnedSlice(),
        .saw_comment = reader.saw_comment,
    };
}

pub const ReadFmtItem = union(enum) {
    form: Value,
    comment: []const u8,
};

pub const ReadAllForFmtResult = struct {
    items: []ReadFmtItem,
    saw_comment_in_form: bool,
};

pub fn readAllForFmt(allocator: std.mem.Allocator, input: []const u8) ReadError!ReadAllForFmtResult {
    var reader = Reader.init(input);

    var out = std.array_list.Managed(ReadFmtItem).init(allocator);
    errdefer {
        for (out.items) |*item| {
            switch (item.*) {
                .comment => {},
                .form => |*form| form.deinit(allocator),
            }
        }
        out.deinit();
    }

    while (true) {
        const next = try reader.readNextForFmt(allocator) orelse break;
        errdefer switch (next) {
            .comment => {},
            .form => |form| {
                var tmp = form;
                tmp.deinit(allocator);
            },
        };
        try out.append(next);
    }

    return .{
        .items = try out.toOwnedSlice(),
        .saw_comment_in_form = reader.saw_comment,
    };
}

pub const ReadAllWithSourceMapResult = struct {
    forms: []Value,
    source_map: SourceMap,
};

pub fn readAllWithSourceMap(allocator: std.mem.Allocator, input: []const u8) ReadError!ReadAllWithSourceMapResult {
    var source_map: SourceMap = .empty;
    errdefer source_map.deinit(allocator);

    var reader = Reader.initWithSourceMap(input, &source_map);

    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    while (true) {
        var next = try reader.readNext(allocator) orelse break;
        errdefer next.deinit(allocator);
        try out.append(next);
    }

    return .{
        .forms = try out.toOwnedSlice(),
        .source_map = source_map,
    };
}

const DelimitedKind = enum { list, vector, set };

fn isDelimiter(ch: u8) bool {
    return std.ascii.isWhitespace(ch) or ch == '(' or ch == ')' or ch == '[' or ch == ']' or ch == '{' or ch == '}' or ch == '"' or ch == '\'' or ch == ';';
}

const ParsedNumber = union(enum) {
    integer: i64,
    float: f64,

    fn toValue(self: ParsedNumber) Value {
        return switch (self) {
            .integer => |v| .{ .integer = v },
            .float => |v| .{ .float = v },
        };
    }
};

fn parseNumber(token: []const u8) ?ParsedNumber {
    if (token.len == 0) return null;

    const start: usize = if (token[0] == '-' or token[0] == '+') 1 else 0;
    if (start == token.len) return null;

    var is_int = true;
    for (token[start..]) |ch| {
        if (!std.ascii.isDigit(ch)) {
            is_int = false;
            break;
        }
    }
    if (is_int) {
        return .{ .integer = std.fmt.parseInt(i64, token, 10) catch return null };
    }

    const has_float_hint = std.mem.indexOfScalar(u8, token, '.') != null or std.mem.indexOfAny(u8, token, "eE") != null;
    if (!has_float_hint) return null;
    return .{ .float = std.fmt.parseFloat(f64, token) catch return null };
}

test "readOne parses list, numbers, strings, and symbols" {
    const allocator = std.testing.allocator;
    var v = try readOne(allocator, "(echo 1 \"hi\")");
    defer v.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(v) == .list);
    try std.testing.expectEqual(@as(usize, 3), v.list.len);
    try std.testing.expect(std.mem.eql(u8, v.list[0].symbol, "echo"));
    try std.testing.expectEqual(@as(i64, 1), v.list[1].integer);
    try std.testing.expect(std.mem.eql(u8, v.list[2].string, "hi"));
}

test "readOne parses quote sugar" {
    const allocator = std.testing.allocator;
    var v = try readOne(allocator, "'a");
    defer v.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(v) == .list);
    try std.testing.expectEqual(@as(usize, 2), v.list.len);
    try std.testing.expect(std.mem.eql(u8, v.list[0].symbol, "quote"));
    try std.testing.expect(std.mem.eql(u8, v.list[1].symbol, "a"));
}

test "readOne parses vector and map" {
    const allocator = std.testing.allocator;
    var vec = try readOne(allocator, "[1 2 3]");
    defer vec.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(vec) == .vector);
    try std.testing.expectEqual(@as(usize, 3), vec.vector.len);
    try std.testing.expectEqual(@as(i64, 2), vec.vector[1].integer);

    var map = try readOne(allocator, "{:a 1 :b 2}");
    defer map.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(map) == .map);
    try std.testing.expectEqual(@as(usize, 2), map.map.len);
    try std.testing.expect(std.mem.eql(u8, map.map[0].key.keyword, "a"));
    try std.testing.expectEqual(@as(i64, 2), map.map[1].value.integer);

    var set = try readOne(allocator, "#{1 2 3}");
    defer set.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(set) == .set);
    try std.testing.expectEqual(@as(usize, 3), set.set.len);
    try std.testing.expectEqual(@as(i64, 2), set.set[1].integer);
}

test "readOne dedupes set elements and map keys" {
    const allocator = std.testing.allocator;

    var set = try readOne(allocator, "#{1 1 2}");
    defer set.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(set) == .set);
    try std.testing.expectEqual(@as(usize, 2), set.set.len);
    try std.testing.expectEqual(@as(i64, 1), set.set[0].integer);
    try std.testing.expectEqual(@as(i64, 2), set.set[1].integer);

    var map = try readOne(allocator, "{:a 1 :a 2}");
    defer map.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(map) == .map);
    try std.testing.expectEqual(@as(usize, 1), map.map.len);
    try std.testing.expect(std.mem.eql(u8, map.map[0].key.keyword, "a"));
    try std.testing.expectEqual(@as(i64, 2), map.map[0].value.integer);
}

test "readOne skips comments and whitespace" {
    const allocator = std.testing.allocator;
    var v = try readOne(allocator, " ; hello\n 42 ; bye\n");
    defer v.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), v.integer);
}

test "readAllWithSourceMap records symbol spans" {
    const allocator = std.testing.allocator;

    var parsed = try readAllWithSourceMap(allocator, "(foo 1)\n(bar)");
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    try std.testing.expectEqual(@as(usize, 2), parsed.forms.len);

    const foo = parsed.forms[0].list[0].symbol;
    const foo_span = parsed.source_map.get(.{ .ptr = @intFromPtr(foo.ptr), .len = foo.len });
    try std.testing.expect(foo_span != null);
    try std.testing.expectEqual(@as(usize, 1), foo_span.?.start);
    try std.testing.expectEqual(@as(usize, 4), foo_span.?.end);

    const bar = parsed.forms[1].list[0].symbol;
    const bar_span = parsed.source_map.get(.{ .ptr = @intFromPtr(bar.ptr), .len = bar.len });
    try std.testing.expect(bar_span != null);
    try std.testing.expectEqual(@as(usize, 9), bar_span.?.start);
    try std.testing.expectEqual(@as(usize, 12), bar_span.?.end);
}

test "readAllWithSourceMap records string spans including quotes" {
    const allocator = std.testing.allocator;

    var parsed = try readAllWithSourceMap(allocator, "\"hi\"");
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const s = parsed.forms[0].string;
    const span = parsed.source_map.get(.{ .ptr = @intFromPtr(s.ptr), .len = s.len });
    try std.testing.expect(span != null);
    try std.testing.expectEqual(@as(usize, 0), span.?.start);
    try std.testing.expectEqual(@as(usize, 4), span.?.end);
}

test "reader fuzz (random bytes) does not crash" {
    const allocator = std.testing.allocator;

    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();

    const interesting = "#[](){}\"'\\\\; \n\t\r0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ:-+*/=_.";
    const iterations: usize = 500;
    const max_len: usize = 256;

    for (0..iterations) |_| {
        const len = random.uintLessThan(usize, max_len);
        const input = try allocator.alloc(u8, len);
        defer allocator.free(input);

        for (input) |*b| {
            const use_interesting = random.uintLessThan(u8, 10) < 8;
            b.* = if (use_interesting)
                interesting[random.uintLessThan(usize, interesting.len)]
            else
                random.int(u8);
        }

        var reader = Reader.init(input);
        while (true) {
            const before = reader.index;
            const next_opt = reader.readNext(allocator) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => break,
            };
            if (next_opt == null) break;

            var next = next_opt.?;
            next.deinit(allocator);

            try std.testing.expect(reader.index > before);
        }
    }

    reader_diagnostics.clearReaderErrorContext();
}

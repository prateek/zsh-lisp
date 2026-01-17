const std = @import("std");
const Value = @import("value.zig").Value;
const MapEntry = @import("value.zig").MapEntry;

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

pub const Reader = struct {
    input: []const u8,
    index: usize = 0,
    line: usize = 1,
    column: usize = 1,

    pub fn init(input: []const u8) Reader {
        return .{ .input = input };
    }

    pub fn location(self: Reader) Location {
        return .{ .index = self.index, .line = self.line, .column = self.column };
    }

    pub fn readNext(self: *Reader, allocator: std.mem.Allocator) ReadError!?Value {
        self.skipTrivia();
        if (self.eof()) return null;
        return try self.readForm(allocator);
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

        return .{ .string = try out.toOwnedSlice() };
    }

    fn readAtom(self: *Reader, allocator: std.mem.Allocator) ReadError!Value {
        const start = self.index;
        while (self.peek()) |ch| {
            if (isDelimiter(ch)) break;
            _ = self.advance();
        }
        const token = self.input[start..self.index];
        if (token.len == 0) return error.UnexpectedChar;

        if (std.mem.eql(u8, token, "nil")) return .nil;
        if (std.mem.eql(u8, token, "true")) return .{ .boolean = true };
        if (std.mem.eql(u8, token, "false")) return .{ .boolean = false };

        if (token[0] == ':') {
            if (token.len == 1) return error.InvalidKeyword;
            return .{ .keyword = try allocator.dupe(u8, token[1..]) };
        }

        if (parseNumber(token)) |num| return num.toValue();

        return .{ .symbol = try allocator.dupe(u8, token) };
    }
};

pub const Location = struct {
    index: usize,
    line: usize,
    column: usize,
};

pub fn readOne(allocator: std.mem.Allocator, input: []const u8) ReadError!Value {
    var reader = Reader.init(input);
    var value = (try reader.readNext(allocator)) orelse return error.EmptyInput;
    errdefer value.deinit(allocator);
    if (try reader.readNext(allocator)) |extra| {
        var tmp = extra;
        tmp.deinit(allocator);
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
    var reader = Reader.init(input);
    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }
    while (true) {
        {
            var next = try reader.readNext(allocator) orelse break;
            errdefer next.deinit(allocator);
            try out.append(next);
        }
    }
    return out.toOwnedSlice();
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

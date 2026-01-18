const std = @import("std");

pub const SourceHint = struct {
    path: ?[]const u8 = null,
    base_line_offset: usize = 0,
};

pub const ReaderErrorContext = struct {
    err: ?anyerror = null,
    index: usize = 0,
    line: usize = 0,
    column: usize = 0,
    path: ShortString = .{},
};

const ShortString = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,

    fn set(self: *ShortString, value: []const u8) void {
        self.len = @min(value.len, self.buf.len);
        std.mem.copyForwards(u8, self.buf[0..self.len], value[0..self.len]);
    }
};

threadlocal var active_source_hint: SourceHint = .{};
threadlocal var last_reader_error: ReaderErrorContext = .{};

pub fn setSourceHint(hint: SourceHint) SourceHint {
    const prev = active_source_hint;
    active_source_hint = hint;
    return prev;
}

pub fn getReaderErrorContext() ReaderErrorContext {
    return last_reader_error;
}

pub fn clearReaderErrorContext() void {
    last_reader_error = .{};
}

pub fn captureReaderError(err: anyerror, index: usize, line: usize, column: usize) void {
    const hint = active_source_hint;

    last_reader_error = .{
        .err = err,
        .index = index,
        .line = line + hint.base_line_offset,
        .column = column,
        .path = .{},
    };

    if (hint.path) |path| {
        last_reader_error.path.set(path);
    }
}

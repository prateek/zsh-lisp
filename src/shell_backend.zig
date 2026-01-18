//! Shell backend abstractions (zsh-first).
const std = @import("std");

pub const ShellBackend = union(enum) {
    zsh: ZshBackend,
    bash: BashBackend,

    pub fn execPrefixLen(self: ShellBackend) usize {
        return switch (self) {
            .zsh => |b| b.execPrefixLen(),
            .bash => |b| b.execPrefixLen(),
        };
    }

    pub fn execArgvLen(self: ShellBackend, args_len: usize) usize {
        return switch (self) {
            .zsh => |b| b.execArgvLen(args_len),
            .bash => |b| b.execArgvLen(args_len),
        };
    }

    pub fn writeExecPrefix(self: ShellBackend, argv: [][]const u8) usize {
        return switch (self) {
            .zsh => |b| b.writeExecPrefix(argv),
            .bash => |b| b.writeExecPrefix(argv),
        };
    }
};

pub const ZshBackend = struct {
    bin: []const u8 = "zsh",
    rc: bool = false,
    pipefail: bool = true,

    pub fn execPrefixLen(self: ZshBackend) usize {
        const no_rc_len: usize = if (self.rc) 0 else 1;
        const pipefail_len: usize = if (self.pipefail) 2 else 0;
        return 1 + no_rc_len + pipefail_len + 1;
    }

    pub fn execArgvLen(self: ZshBackend, args_len: usize) usize {
        // Prefix + cmdline + $0 + args...
        return self.execPrefixLen() + 2 + args_len;
    }

    pub fn writeExecPrefix(self: ZshBackend, argv: [][]const u8) usize {
        std.debug.assert(argv.len >= self.execPrefixLen());

        var i: usize = 0;
        argv[i] = self.bin;
        i += 1;

        if (!self.rc) {
            argv[i] = "-f";
            i += 1;
        }

        if (self.pipefail) {
            argv[i] = "-o";
            argv[i + 1] = "pipefail";
            i += 2;
        }

        argv[i] = "-c";
        i += 1;

        return i;
    }
};

pub const BashBackend = struct {
    bin: []const u8 = "bash",
    rc: bool = false,
    pipefail: bool = true,

    pub fn execPrefixLen(self: BashBackend) usize {
        const no_rc_len: usize = if (self.rc) 0 else 2;
        const pipefail_len: usize = if (self.pipefail) 2 else 0;
        return 1 + no_rc_len + pipefail_len + 1;
    }

    pub fn execArgvLen(self: BashBackend, args_len: usize) usize {
        // Prefix + cmdline + $0 + args...
        return self.execPrefixLen() + 2 + args_len;
    }

    pub fn writeExecPrefix(self: BashBackend, argv: [][]const u8) usize {
        std.debug.assert(argv.len >= self.execPrefixLen());

        var i: usize = 0;
        argv[i] = self.bin;
        i += 1;

        if (!self.rc) {
            argv[i] = "--noprofile";
            argv[i + 1] = "--norc";
            i += 2;
        }

        if (self.pipefail) {
            argv[i] = "-o";
            argv[i + 1] = "pipefail";
            i += 2;
        }

        argv[i] = "-c";
        i += 1;

        return i;
    }
};

test "ZshBackend.writeExecPrefix uses -f by default" {
    const allocator = std.testing.allocator;

    const backend: ZshBackend = .{};
    const argv = try allocator.alloc([]const u8, backend.execArgvLen(0));
    defer allocator.free(argv);

    const prefix_len = backend.writeExecPrefix(argv);
    const expected = [_][]const u8{ "zsh", "-f", "-o", "pipefail", "-c" };
    try std.testing.expectEqual(@as(usize, expected.len), prefix_len);
    try std.testing.expectEqualSlices([]const u8, expected[0..], argv[0..prefix_len]);
}

test "ZshBackend.writeExecPrefix omits -f when rc=true" {
    const allocator = std.testing.allocator;

    const backend: ZshBackend = .{ .rc = true };
    const argv = try allocator.alloc([]const u8, backend.execArgvLen(0));
    defer allocator.free(argv);

    const prefix_len = backend.writeExecPrefix(argv);
    const expected = [_][]const u8{ "zsh", "-o", "pipefail", "-c" };
    try std.testing.expectEqual(@as(usize, expected.len), prefix_len);
    try std.testing.expectEqualSlices([]const u8, expected[0..], argv[0..prefix_len]);
}

test "BashBackend.writeExecPrefix uses --noprofile and --norc by default" {
    const allocator = std.testing.allocator;

    const backend: BashBackend = .{};
    const argv = try allocator.alloc([]const u8, backend.execArgvLen(0));
    defer allocator.free(argv);

    const prefix_len = backend.writeExecPrefix(argv);
    const expected = [_][]const u8{ "bash", "--noprofile", "--norc", "-o", "pipefail", "-c" };
    try std.testing.expectEqual(@as(usize, expected.len), prefix_len);
    try std.testing.expectEqualSlices([]const u8, expected[0..], argv[0..prefix_len]);
}

test "BashBackend.writeExecPrefix omits --noprofile/--norc when rc=true" {
    const allocator = std.testing.allocator;

    const backend: BashBackend = .{ .rc = true };
    const argv = try allocator.alloc([]const u8, backend.execArgvLen(0));
    defer allocator.free(argv);

    const prefix_len = backend.writeExecPrefix(argv);
    const expected = [_][]const u8{ "bash", "-o", "pipefail", "-c" };
    try std.testing.expectEqual(@as(usize, expected.len), prefix_len);
    try std.testing.expectEqualSlices([]const u8, expected[0..], argv[0..prefix_len]);
}

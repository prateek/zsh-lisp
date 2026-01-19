const std = @import("std");
const builtin = @import("builtin");
const shebang = @import("../shebang.zig");
const Value = @import("value.zig").Value;
const readAll = @import("reader.zig").readAll;

pub const DiagnosticKind = enum {
    unbound_symbol,
    unused_local,
    unreachable_form,
    suspicious_exec,
    suspicious_exec_arg,
    suspicious_pipe,
    suspicious_pipe_arg,
    unsafe_shell_exec,
    unchecked_exit,
};

pub const Diagnostic = struct {
    kind: DiagnosticKind,
    symbol: []const u8,
};

pub const CheckError = std.mem.Allocator.Error;

const max_import_bytes = 16 * 1024 * 1024;

pub fn checkForms(allocator: std.mem.Allocator, forms: []const Value) CheckError![]Diagnostic {
    return checkFormsWithSourcePath(allocator, forms, null);
}

pub fn checkFormsWithSourcePath(allocator: std.mem.Allocator, forms: []const Value, source_path: ?[]const u8) CheckError![]Diagnostic {
    var diags = std.array_list.Managed(Diagnostic).init(allocator);
    errdefer diags.deinit();

    var promised = std.array_list.Managed([]const u8).init(allocator);
    defer promised.deinit();

    var promised_used = std.array_list.Managed(bool).init(allocator);
    defer promised_used.deinit();

    var owned_names = std.array_list.Managed([]u8).init(allocator);
    defer {
        for (owned_names.items) |buf| allocator.free(buf);
        owned_names.deinit();
    }

    var scope = Scope.init(allocator, null);
    defer scope.deinit();
    try scope.defineCore();

    var namespace_aliases = std.array_list.Managed(Checker.NamespaceAlias).init(allocator);
    defer namespace_aliases.deinit();

    var checker: Checker = .{
        .allocator = allocator,
        .diags = &diags,
        .promised = &promised,
        .promised_used = &promised_used,
        .owned_names = &owned_names,
        .namespace_aliases = &namespace_aliases,
    };

    try checker.preloadLoadOrRequire(&scope, source_path, forms);

    for (forms) |form| {
        try checker.checkValue(&scope, form, 0);
    }

    return diags.toOwnedSlice();
}

const Checker = struct {
    const NamespaceAlias = struct {
        from_ns: []const u8,
        alias: []const u8,
        target_ns: []const u8,
    };

    allocator: std.mem.Allocator,
    diags: *std.array_list.Managed(Diagnostic),
    promised: *std.array_list.Managed([]const u8),
    promised_used: *std.array_list.Managed(bool),
    owned_names: *std.array_list.Managed([]u8),
    namespace_aliases: *std.array_list.Managed(NamespaceAlias),
    current_ns: ?[]const u8 = null,

    fn qualifiedNameOwned(self: *Checker, name: []const u8) CheckError![]const u8 {
        if (std.mem.indexOfScalar(u8, name, '/') != null) return name;
        const ns = self.current_ns orelse return name;
        return self.internOwnedQualifiedName(ns, name);
    }

    fn internOwnedString(self: *Checker, text: []const u8) CheckError![]const u8 {
        const owned = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(owned);
        try self.owned_names.append(owned);
        return owned;
    }

    fn internOwnedQualifiedName(self: *Checker, ns: []const u8, name: []const u8) CheckError![]const u8 {
        const owned = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ ns, name });
        errdefer self.allocator.free(owned);
        try self.owned_names.append(owned);
        return owned;
    }

    fn preloadLoadOrRequire(self: *Checker, scope: *Scope, source_path: ?[]const u8, forms: []const Value) CheckError!void {
        const path = source_path orelse return;

        var base_dir = std.fs.path.dirname(path) orelse ".";
        var base_dir_buf: ?[]u8 = null;
        defer if (base_dir_buf) |buf| self.allocator.free(buf);

        if (!std.fs.path.isAbsolute(base_dir)) {
            base_dir_buf = try self.realpathAllocOrNull(base_dir);
            if (base_dir_buf) |abs| base_dir = abs;
        }

        var visited: std.StringHashMapUnmanaged(void) = .empty;
        defer visited.deinit(self.allocator);

        const root = scope.root();
        for (forms) |form| {
            try self.preloadFromValue(root, &visited, base_dir, form);
        }
    }

    fn preloadFromValue(
        self: *Checker,
        scope: *Scope,
        visited: *std.StringHashMapUnmanaged(void),
        base_dir: []const u8,
        value: Value,
    ) CheckError!void {
        switch (value) {
            .list => |items| {
                if (items.len == 0) return;

                const head_sym = switch (items[0]) {
                    .symbol => |sym| sym,
                    else => null,
                };

                if (head_sym) |sym| {
                    if (std.mem.eql(u8, sym, "quote")) return;

                    if (isLoadOrRequireHead(sym)) {
                        try self.preloadFromLoadOrRequireList(scope, visited, base_dir, items);
                        return;
                    }
                }

                for (items) |item| try self.preloadFromValue(scope, visited, base_dir, item);
            },
            .vector => |items| {
                for (items) |item| try self.preloadFromValue(scope, visited, base_dir, item);
            },
            .map => |entries| {
                for (entries) |entry| {
                    try self.preloadFromValue(scope, visited, base_dir, entry.key);
                    try self.preloadFromValue(scope, visited, base_dir, entry.value);
                }
            },
            .set => |items| {
                for (items) |item| try self.preloadFromValue(scope, visited, base_dir, item);
            },
            else => {},
        }
    }

    fn isLoadOrRequireHead(sym: []const u8) bool {
        return std.mem.eql(u8, sym, "load") or std.mem.eql(u8, sym, "require");
    }

    const LoadSpec = struct {
        path: []const u8,
        owned: ?[]u8,

        fn deinit(self: LoadSpec, allocator: std.mem.Allocator) void {
            if (self.owned) |buf| allocator.free(buf);
        }
    };

    fn moduleSymbolToPathAlloc(allocator: std.mem.Allocator, sym: []const u8) CheckError![]u8 {
        const has_ext = std.mem.endsWith(u8, sym, ".zl");
        const extra_len: usize = if (has_ext) 0 else ".zl".len;
        const ext_dot_index: usize = if (has_ext) sym.len - ".zl".len else 0;

        var out = try allocator.alloc(u8, sym.len + extra_len);
        errdefer allocator.free(out);

        const sep = std.fs.path.sep;
        for (sym, 0..) |c, i| {
            const is_extension_dot = has_ext and c == '.' and i == ext_dot_index;
            const is_sep = c == '/' or c == '\\' or (c == '.' and !is_extension_dot);
            out[i] = if (is_sep) sep else c;
        }

        if (!has_ext) @memcpy(out[sym.len..], ".zl");
        return out;
    }

    fn loadSpecFromValue(self: *Checker, value: Value) CheckError!?LoadSpec {
        const unquoted = unquoteOnce(value);
        return switch (unquoted) {
            .string => |s| .{ .path = s, .owned = null },
            .symbol => |sym| blk: {
                const buf = try moduleSymbolToPathAlloc(self.allocator, sym);
                break :blk .{ .path = buf, .owned = buf };
            },
            else => null,
        };
    }

    fn realpathAllocOrNull(self: *Checker, path: []const u8) CheckError!?[]u8 {
        const out = std.fs.cwd().realpathAlloc(self.allocator, path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        return out;
    }

    fn resolveDepsPathAlloc(self: *Checker, start_dir: []const u8, path: []const u8) CheckError!?[]u8 {
        var current_dir = start_dir;
        while (true) {
            const candidate = try std.fs.path.join(self.allocator, &[_][]const u8{ current_dir, ".zsh-lisp", "deps", path });
            defer self.allocator.free(candidate);

            if (try self.realpathAllocOrNull(candidate)) |resolved| return resolved;

            const parent_dir = std.fs.path.dirname(current_dir) orelse break;
            if (std.mem.eql(u8, parent_dir, current_dir)) break;
            current_dir = parent_dir;
        }

        return null;
    }

    fn resolveLoadPathFromEnvAlloc(self: *Checker, path: []const u8) CheckError!?[]u8 {
        const load_path = std.process.getEnvVarOwned(self.allocator, "ZSH_LISP_PATH") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.EnvironmentVariableNotFound => return null,
            else => return null,
        };
        defer self.allocator.free(load_path);

        const delimiter: u8 = if (builtin.os.tag == .windows) ';' else ':';
        var it = std.mem.splitScalar(u8, load_path, delimiter);
        while (it.next()) |segment| {
            const trimmed = std.mem.trim(u8, segment, " \t\r\n");
            if (trimmed.len == 0) continue;

            const joined = try std.fs.path.join(self.allocator, &[_][]const u8{ trimmed, path });
            defer self.allocator.free(joined);

            if (try self.realpathAllocOrNull(joined)) |resolved| return resolved;
        }

        return null;
    }

    fn resolveLoadPathAlloc(self: *Checker, base_dir: []const u8, path: []const u8) CheckError!?[]u8 {
        if (std.fs.path.isAbsolute(path)) {
            return self.realpathAllocOrNull(path);
        }

        const joined = try std.fs.path.join(self.allocator, &[_][]const u8{ base_dir, path });
        defer self.allocator.free(joined);

        if (try self.realpathAllocOrNull(joined)) |resolved| return resolved;
        if (try self.resolveDepsPathAlloc(base_dir, path)) |resolved| return resolved;
        if (try self.resolveLoadPathFromEnvAlloc(path)) |resolved| return resolved;

        return self.realpathAllocOrNull(path);
    }

    fn preloadFromLoadOrRequireList(
        self: *Checker,
        scope: *Scope,
        visited: *std.StringHashMapUnmanaged(void),
        base_dir: []const u8,
        items: []const Value,
    ) CheckError!void {
        if (items.len < 2) return;

        const spec = try self.loadSpecFromValue(items[1]) orelse return;
        defer spec.deinit(self.allocator);

        const resolved_path = try self.resolveLoadPathAlloc(base_dir, spec.path) orelse return;
        var keep_resolved_path = false;
        defer if (!keep_resolved_path) self.allocator.free(resolved_path);

        if (visited.getEntry(resolved_path)) |_| return;

        try visited.put(self.allocator, resolved_path, {});
        try self.owned_names.append(resolved_path);
        keep_resolved_path = true;

        const module_dir = std.fs.path.dirname(resolved_path) orelse base_dir;
        try self.loadModuleExports(scope, visited, module_dir, resolved_path);
    }

    fn loadModuleExports(
        self: *Checker,
        scope: *Scope,
        visited: *std.StringHashMapUnmanaged(void),
        base_dir: []const u8,
        module_path: []const u8,
    ) CheckError!void {
        const source = std.fs.cwd().readFileAlloc(self.allocator, module_path, max_import_bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return,
        };
        defer self.allocator.free(source);

        const parts = shebang.splitShebang(source);
        const forms = readAll(self.allocator, parts.rest) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return,
        };
        defer {
            for (forms) |*form| form.deinit(self.allocator);
            self.allocator.free(forms);
        }

        try self.defineModuleExports(scope, forms);

        for (forms) |form| {
            try self.preloadFromValue(scope, visited, base_dir, form);
        }
    }

    fn isModuleDefHead(head: []const u8) bool {
        return std.mem.eql(u8, head, "def!") or std.mem.eql(u8, head, "defmacro!") or std.mem.eql(u8, head, "deftest");
    }

    fn defineModuleExports(self: *Checker, scope: *Scope, forms: []const Value) CheckError!void {
        var module_ns: ?[]const u8 = null;

        for (forms) |form| {
            const items = switch (form) {
                .list => |list_items| list_items,
                else => continue,
            };
            if (items.len == 0) continue;

            const head = switch (items[0]) {
                .symbol => |sym| sym,
                else => continue,
            };

            if (std.mem.eql(u8, head, "ns")) {
                if (items.len < 2) continue;
                module_ns = switch (items[1]) {
                    .symbol => |sym| sym,
                    else => null,
                };
                continue;
            }

            if (!isModuleDefHead(head)) continue;
            if (items.len < 2) continue;

            const raw_name = switch (items[1]) {
                .symbol => |sym| sym,
                else => continue,
            };

            const owned_name = if (std.mem.indexOfScalar(u8, raw_name, '/') != null)
                try self.internOwnedString(raw_name)
            else if (module_ns) |ns|
                try self.internOwnedQualifiedName(ns, raw_name)
            else
                try self.internOwnedString(raw_name);

            try scope.define(owned_name, .{});
        }
    }

    fn qualifiedLookupAlloc(self: *Checker, name: []const u8) CheckError!?[]u8 {
        if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
        const ns = self.current_ns orelse return null;
        return try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ ns, name });
    }

    fn moduleSymbolFromValue(value: Value) ?[]const u8 {
        const unquoted = unquoteOnce(value);
        return switch (unquoted) {
            .symbol => |sym| sym,
            else => null,
        };
    }

    fn recordRequireAliases(self: *Checker, items: []const Value) CheckError!void {
        if (items.len < 4) return;
        const from_ns = self.current_ns orelse "";
        const target_ns = moduleSymbolFromValue(items[1]) orelse return;

        var i: usize = 2;
        while (i + 1 < items.len) {
            const key = switch (items[i]) {
                .keyword => |kw| kw,
                else => break,
            };
            if (!std.mem.eql(u8, key, "as")) break;

            const alias = switch (items[i + 1]) {
                .symbol => |sym| sym,
                else => break,
            };

            try self.namespace_aliases.append(.{
                .from_ns = from_ns,
                .alias = alias,
                .target_ns = target_ns,
            });
            i += 2;
        }
    }

    fn namespaceAliasTarget(self: *Checker, from_ns: []const u8, alias: []const u8) ?[]const u8 {
        var i = self.namespace_aliases.items.len;
        while (i > 0) {
            i -= 1;
            const entry = self.namespace_aliases.items[i];
            if (!std.mem.eql(u8, entry.from_ns, from_ns)) continue;
            if (!std.mem.eql(u8, entry.alias, alias)) continue;
            return entry.target_ns;
        }
        return null;
    }

    fn aliasedLookupAlloc(self: *Checker, name: []const u8) CheckError!?[]u8 {
        const slash_idx = std.mem.indexOfScalar(u8, name, '/') orelse return null;
        const alias = name[0..slash_idx];
        const member = name[slash_idx + 1 ..];
        if (alias.len == 0 or member.len == 0) return null;

        const from_ns = self.current_ns orelse "";
        const target_ns = self.namespaceAliasTarget(from_ns, alias) orelse return null;
        return try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ target_ns, member });
    }

    fn markUsedOrPromised(self: *Checker, scope: *Scope, name: []const u8, realized: usize) bool {
        if (self.markPromisedUsed(name, realized)) return true;
        return scope.markUsed(name);
    }

    fn isDefinedOrPromised(self: *Checker, scope: *Scope, name: []const u8, realized: usize) bool {
        if (self.promisedIndex(name, realized) != null) return true;

        var current: ?*Scope = scope;
        while (current) |s| {
            if (s.bindings.getPtr(name) != null) return true;
            current = s.parent;
        }

        return false;
    }

    fn pushPromised(self: *Checker, name: []const u8) CheckError!usize {
        const previous_len = self.promised.items.len;
        try self.promised.append(name);
        try self.promised_used.append(false);
        return previous_len;
    }

    fn popPromised(self: *Checker, previous_len: usize) void {
        self.promised.items = self.promised.items[0..previous_len];
        self.promised_used.items = self.promised_used.items[0..previous_len];
    }

    fn promisedIndex(self: *Checker, name: []const u8, realized: usize) ?usize {
        const limit = @min(realized, self.promised.items.len);
        var idx: usize = limit;
        while (idx > 0) {
            idx -= 1;
            if (std.mem.eql(u8, self.promised.items[idx], name)) return idx;
        }
        return null;
    }

    fn markPromisedUsed(self: *Checker, name: []const u8, realized: usize) bool {
        const idx = self.promisedIndex(name, realized) orelse return false;
        self.promised_used.items[idx] = true;
        return true;
    }

    fn defineBinding(self: *Checker, scope: *Scope, name: []const u8, diagnose_unused: bool, promised_idx: ?usize) CheckError!void {
        const used = if (promised_idx) |idx| self.promised_used.items[idx] else false;
        try scope.define(name, .{ .used = used, .diagnose_unused = diagnose_unused });
    }

    fn reportUnusedLocals(self: *Checker, scope: *Scope) CheckError!void {
        var it = scope.bindings.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            const binding = entry.value_ptr.*;
            if (!binding.diagnose_unused) continue;
            if (binding.used) continue;
            if (ignoredUnusedName(name)) continue;
            try self.diags.append(.{ .kind = .unused_local, .symbol = name });
        }
    }

    fn checkValue(self: *Checker, scope: *Scope, value: Value, realized: usize) CheckError!void {
        switch (value) {
            .nil, .boolean, .integer, .float, .string, .keyword, .builtin, .lambda, .macro, .atom => {},
            .symbol => |name| {
                if (self.markUsedOrPromised(scope, name, realized)) return;

                if (std.mem.indexOfScalar(u8, name, '/') != null) {
                    if (try self.aliasedLookupAlloc(name)) |aliased| {
                        defer self.allocator.free(aliased);
                        if (self.markUsedOrPromised(scope, aliased, realized)) return;
                    }
                    try self.diags.append(.{ .kind = .unbound_symbol, .symbol = name });
                    return;
                }

                if (try self.qualifiedLookupAlloc(name)) |qualified| {
                    defer self.allocator.free(qualified);
                    if (self.markUsedOrPromised(scope, qualified, realized)) return;
                }

                try self.diags.append(.{ .kind = .unbound_symbol, .symbol = name });
            },
            .list => |items| try self.checkList(scope, items, realized),
            .vector => |items| {
                for (items) |item| try self.checkValue(scope, item, realized);
            },
            .map => |entries| {
                for (entries) |entry| {
                    try self.checkValue(scope, entry.key, realized);
                    try self.checkValue(scope, entry.value, realized);
                }
            },
            .set => |items| {
                for (items) |item| try self.checkValue(scope, item, realized);
            },
        }
    }

    fn checkList(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len == 0) return;

        const head_sym = switch (items[0]) {
            .symbol => |sym| sym,
            else => null,
        };

        if (head_sym) |sym| {
            if (std.mem.eql(u8, sym, "exec")) try self.checkExec(items);
            if (std.mem.eql(u8, sym, "pipe")) try self.checkPipe(items);
            if (std.mem.eql(u8, sym, "quote")) return;
            if (std.mem.eql(u8, sym, "if")) return self.checkIf(scope, items, realized);
            if (std.mem.eql(u8, sym, "and")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "or")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "do")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "ns")) return self.checkNs(scope, items, realized);
            if (std.mem.eql(u8, sym, "load")) return self.checkLoadOrRequire(scope, items, realized);
            if (std.mem.eql(u8, sym, "require")) return self.checkLoadOrRequire(scope, items, realized);
            if (std.mem.eql(u8, sym, "with-exec-stub")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "with-pipe-stub")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "with-exec")) return self.checkDo(scope, items, realized);
            if (std.mem.eql(u8, sym, "def!")) return self.checkDef(scope, items, realized);
            if (std.mem.eql(u8, sym, "set!")) return self.checkSetBang(scope, items, realized);
            if (std.mem.eql(u8, sym, "let*")) return self.checkLet(scope, items, realized);
            if (std.mem.eql(u8, sym, "fn*")) return self.checkFn(scope, items, realized, .delayed);
            if (std.mem.eql(u8, sym, "defmacro!")) return self.checkDefmacro(scope, items, realized);
            if (std.mem.eql(u8, sym, "deftest")) return self.checkDeftest(scope, items, realized);
            if (std.mem.eql(u8, sym, "use-fixtures")) return self.checkUseFixtures(scope, items, realized);
            if (std.mem.eql(u8, sym, "snapshot")) return self.checkSnapshot(scope, items, realized);
            if (std.mem.eql(u8, sym, "macroexpand")) return self.checkMacroexpand(scope, items, realized);
            if (std.mem.eql(u8, sym, "run-tests")) return;
        }

        const op = items[0];
        if (fnLiteralList(op)) |fn_items| {
            try self.checkFn(scope, fn_items, realized, .immediate_call);
        } else {
            try self.checkValue(scope, op, realized);
        }

        for (items[1..]) |arg| {
            try self.checkValue(scope, arg, realized);
        }
    }

    fn checkExec(self: *Checker, items: []const Value) CheckError!void {
        if (items.len < 2) return;

        const exec_symbol = switch (items[0]) {
            .symbol => |sym| sym,
            else => return,
        };

        var cmd_index: usize = 1;
        var shell_mode: ?bool = false;
        var unchecked_exit_symbol: ?[]const u8 = null;

        switch (items[1]) {
            .map => |options| {
                cmd_index = 2;
                for (options) |entry| {
                    const key_name = switch (entry.key) {
                        .keyword => |kw| kw,
                        else => continue,
                    };
                    if (std.mem.eql(u8, key_name, "check")) {
                        switch (entry.value) {
                            .boolean => |b| {
                                if (!b) unchecked_exit_symbol = key_name;
                            },
                            else => {},
                        }
                        continue;
                    }

                    if (!std.mem.eql(u8, key_name, "shell")) continue;

                    shell_mode = switch (entry.value) {
                        .nil => false,
                        .boolean => |b| b,
                        else => null,
                    };
                    if (shell_mode == null) break;
                }
            },
            else => {},
        }

        if (unchecked_exit_symbol) |sym| {
            try self.diags.append(.{ .kind = .unchecked_exit, .symbol = sym });
        }
        if (shell_mode == null) return;
        if (cmd_index >= items.len) return;

        const cmd_value = items[cmd_index];
        if (shell_mode.? == true) {
            switch (cmd_value) {
                .string => return,
                else => {},
            }

            if (isSafeShellTemplate(cmd_value)) return;

            const symbol = diagnosticSymbolForValue(cmd_value) orelse exec_symbol;
            try self.diags.append(.{ .kind = .unsafe_shell_exec, .symbol = symbol });
            return;
        }

        const cmd_str = switch (cmd_value) {
            .string => |s| s,
            else => return,
        };

        if (looksLikeShellCommandline(cmd_str)) {
            try self.diags.append(.{ .kind = .suspicious_exec, .symbol = cmd_str });
            return;
        }

        for (items[cmd_index..]) |arg| {
            const arg_str = switch (arg) {
                .string => |s| s,
                else => continue,
            };
            if (!looksLikeShellExpansionArg(arg_str)) continue;
            try self.diags.append(.{ .kind = .suspicious_exec_arg, .symbol = arg_str });
            return;
        }
    }

    fn checkPipe(self: *Checker, items: []const Value) CheckError!void {
        if (items.len < 2) return;

        var stage_start: usize = 1;
        switch (items[1]) {
            .map => |options| {
                stage_start = 2;
                for (options) |entry| {
                    const key_name = switch (entry.key) {
                        .keyword => |kw| kw,
                        else => continue,
                    };
                    if (!std.mem.eql(u8, key_name, "check")) continue;

                    switch (entry.value) {
                        .boolean => |b| {
                            if (!b) try self.diags.append(.{ .kind = .unchecked_exit, .symbol = key_name });
                        },
                        else => {},
                    }
                }
            },
            else => {},
        }

        if (stage_start >= items.len) return;

        for (items[stage_start..]) |stage| {
            const stage_value = unquoteOnce(stage);
            const stage_items = stageItems(stage_value) orelse continue;
            if (stage_items.len == 0) continue;

            switch (stage_items[0]) {
                .string => |cmd| {
                    const has_shell_metachar = std.mem.indexOfAny(u8, cmd, "|;&><\n\r") != null;
                    if (has_shell_metachar or (stage_items.len == 1 and looksLikeShellCommandline(cmd))) {
                        try self.diags.append(.{ .kind = .suspicious_pipe, .symbol = cmd });
                        return;
                    }
                },
                else => {},
            }

            for (stage_items) |arg| {
                const arg_str = switch (arg) {
                    .string => |s| s,
                    else => continue,
                };
                if (!looksLikeShellExpansionArg(arg_str)) continue;
                try self.diags.append(.{ .kind = .suspicious_pipe_arg, .symbol = arg_str });
                return;
            }
        }
    }

    fn unquoteOnce(value: Value) Value {
        const list_items = switch (value) {
            .list => |items| items,
            else => return value,
        };
        if (list_items.len != 2) return value;

        const head = switch (list_items[0]) {
            .symbol => |sym| sym,
            else => return value,
        };
        if (!std.mem.eql(u8, head, "quote")) return value;

        return list_items[1];
    }

    fn isSafeShellTemplate(value: Value) bool {
        const list_items = switch (value) {
            .list => |items| items,
            else => return false,
        };
        if (list_items.len < 2) return false;

        const head = switch (list_items[0]) {
            .symbol => |sym| sym,
            else => return false,
        };
        if (!std.mem.eql(u8, head, "shell/template")) return false;

        return switch (list_items[1]) {
            .string => true,
            else => false,
        };
    }

    fn stageItems(value: Value) ?[]const Value {
        return switch (value) {
            .vector => |v| v,
            .list => |v| v,
            else => null,
        };
    }

    fn diagnosticSymbolForValue(value: Value) ?[]const u8 {
        return switch (value) {
            .symbol => |sym| if (std.mem.eql(u8, sym, "quote")) null else sym,
            .string => |s| s,
            .keyword => |kw| kw,
            .list => |items| {
                for (items) |item| {
                    if (diagnosticSymbolForValue(item)) |sym| return sym;
                }
                return null;
            },
            .vector => |items| {
                for (items) |item| {
                    if (diagnosticSymbolForValue(item)) |sym| return sym;
                }
                return null;
            },
            .set => |items| {
                for (items) |item| {
                    if (diagnosticSymbolForValue(item)) |sym| return sym;
                }
                return null;
            },
            .map => |entries| {
                for (entries) |entry| {
                    if (diagnosticSymbolForValue(entry.key)) |sym| return sym;
                    if (diagnosticSymbolForValue(entry.value)) |sym| return sym;
                }
                return null;
            },
            else => null,
        };
    }

    fn checkIf(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 2) return;

        const if_symbol = switch (items[0]) {
            .symbol => |sym| sym,
            else => return,
        };

        const cond = items[1];
        try self.checkValue(scope, cond, realized);

        const truthy = ifCondTruthiness(cond) orelse {
            if (items.len >= 3) try self.checkValue(scope, items[2], realized);
            if (items.len >= 4) try self.checkValue(scope, items[3], realized);
            return;
        };

        if (truthy) {
            if (items.len >= 3) try self.checkValue(scope, items[2], realized);
            if (items.len >= 4) {
                const symbol = diagnosticSymbolForValue(items[3]) orelse if_symbol;
                try self.diags.append(.{ .kind = .unreachable_form, .symbol = symbol });
            }
            return;
        }

        if (items.len >= 3) {
            const symbol = diagnosticSymbolForValue(items[2]) orelse if_symbol;
            try self.diags.append(.{ .kind = .unreachable_form, .symbol = symbol });
        }
        if (items.len >= 4) try self.checkValue(scope, items[3], realized);
    }

    fn checkDo(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        for (items[1..]) |form| try self.checkValue(scope, form, realized);
    }

    fn checkLoadOrRequire(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len <= 2) return;

        const head = switch (items[0]) {
            .symbol => |sym| sym,
            else => return,
        };
        if (std.mem.eql(u8, head, "require")) {
            try self.recordRequireAliases(items);
            return;
        }

        for (items[2..]) |form| try self.checkValue(scope, form, realized);
    }

    fn checkNs(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 2) return;
        self.current_ns = switch (items[1]) {
            .symbol => |sym| sym,
            else => null,
        };

        for (items[2..]) |form| {
            const directive_items = switch (form) {
                .list => |list_items| list_items,
                else => continue,
            };
            if (directive_items.len == 0) continue;

            const head = switch (directive_items[0]) {
                .symbol => |sym| sym,
                else => continue,
            };
            if (!std.mem.eql(u8, head, "load") and !std.mem.eql(u8, head, "require")) continue;

            try self.checkValue(scope, form, realized);
        }
    }

    fn checkMacroexpand(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 2) return;
        try self.checkValue(scope, items[1], realized);
    }

    fn checkUseFixtures(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 2) return;
        try self.checkValue(scope, items[1], realized);
    }

    fn checkSnapshot(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        for (items[1..]) |arg| try self.checkValue(scope, arg, realized);
    }

    fn checkSetBang(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 3) return;

        const name = switch (items[1]) {
            .symbol => |sym| sym,
            else => return,
        };

        var bound = self.isDefinedOrPromised(scope, name, realized);
        if (!bound) {
            if (std.mem.indexOfScalar(u8, name, '/') != null) {
                if (try self.aliasedLookupAlloc(name)) |aliased| {
                    defer self.allocator.free(aliased);
                    bound = self.isDefinedOrPromised(scope, aliased, realized);
                }
            } else {
                if (try self.qualifiedLookupAlloc(name)) |qualified| {
                    defer self.allocator.free(qualified);
                    bound = self.isDefinedOrPromised(scope, qualified, realized);
                }
            }
        }

        if (!bound) {
            try self.diags.append(.{ .kind = .unbound_symbol, .symbol = name });
        }

        try self.checkValue(scope, items[2], realized);
    }

    fn checkDef(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 3) return;

        const raw_name = switch (items[1]) {
            .symbol => |sym| sym,
            else => return,
        };
        const name = try self.qualifiedNameOwned(raw_name);

        const promised_idx = try self.pushPromised(name);
        defer self.popPromised(promised_idx);

        try self.checkValue(scope, items[2], realized);
        try self.defineBinding(scope, name, false, promised_idx);
    }

    fn checkDefmacro(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 3) return;

        const raw_name = switch (items[1]) {
            .symbol => |sym| sym,
            else => return,
        };
        const name = try self.qualifiedNameOwned(raw_name);

        const promised_idx = try self.pushPromised(name);
        defer self.popPromised(promised_idx);

        try self.checkValue(scope, items[2], realized);
        try self.defineBinding(scope, name, false, promised_idx);
    }

    fn checkDeftest(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        _ = realized;
        if (items.len < 3) return;

        const raw_name = switch (items[1]) {
            .symbol => |sym| sym,
            else => return,
        };
        const name = try self.qualifiedNameOwned(raw_name);

        const promised_idx = try self.pushPromised(name);
        defer self.popPromised(promised_idx);

        var test_scope = Scope.init(self.allocator, scope);
        defer test_scope.deinit();
        try self.checkFnBody(&test_scope, items[2..], self.promised.items.len);

        try self.defineBinding(scope.root(), name, false, promised_idx);
    }

    const FnBodyMode = enum {
        delayed,
        immediate_call,
    };

    fn checkFn(self: *Checker, scope: *Scope, items: []const Value, realized: usize, mode: FnBodyMode) CheckError!void {
        if (items.len < 3) return;

        const params_vec = switch (items[1]) {
            .vector => |vec| vec,
            else => return,
        };

        var fn_scope = Scope.init(self.allocator, scope);
        defer fn_scope.deinit();

        for (params_vec) |param| {
            const name = switch (param) {
                .symbol => |sym| sym,
                else => continue,
            };
            try self.defineBinding(&fn_scope, name, true, null);
        }

        const body_realized = switch (mode) {
            .delayed => self.promised.items.len,
            .immediate_call => realized,
        };

        try self.checkFnBody(&fn_scope, items[2..], body_realized);
        try self.reportUnusedLocals(&fn_scope);
    }

    fn checkLet(self: *Checker, scope: *Scope, items: []const Value, realized: usize) CheckError!void {
        if (items.len < 3) return;

        const bindings = switch (items[1]) {
            .vector => |vec| vec,
            else => return,
        };

        var child = Scope.init(self.allocator, scope);
        defer child.deinit();

        var i: usize = 0;
        while (i + 1 < bindings.len) : (i += 2) {
            const name = switch (bindings[i]) {
                .symbol => |sym| sym,
                else => continue,
            };

            const promised_idx = try self.pushPromised(name);
            defer self.popPromised(promised_idx);

            try self.checkValue(&child, bindings[i + 1], realized);
            try self.defineBinding(&child, name, true, promised_idx);
        }

        for (items[2..]) |form| try self.checkValue(&child, form, realized);
        try self.reportUnusedLocals(&child);
    }

    fn checkFnBody(self: *Checker, scope: *Scope, body: []const Value, realized: usize) CheckError!void {
        for (body) |form| try self.checkValue(scope, form, realized);
    }
};

fn fnLiteralList(value: Value) ?[]const Value {
    const items = switch (value) {
        .list => |list_items| list_items,
        else => return null,
    };
    if (items.len == 0) return null;
    return switch (items[0]) {
        .symbol => |sym| if (std.mem.eql(u8, sym, "fn*")) items else null,
        else => null,
    };
}

fn ignoredUnusedName(name: []const u8) bool {
    return name.len > 0 and name[0] == '_';
}

fn isFalseyValue(value: Value) bool {
    return switch (value) {
        .nil => true,
        .boolean => |b| !b,
        else => false,
    };
}

fn ifCondTruthiness(value: Value) ?bool {
    return switch (value) {
        .nil => false,
        .boolean => |b| b,
        .integer, .float, .string, .keyword, .vector, .map, .set => true,
        .symbol => null,
        .list => |items| {
            if (items.len != 2) return null;
            const head = switch (items[0]) {
                .symbol => |sym| sym,
                else => return null,
            };
            if (!std.mem.eql(u8, head, "quote")) return null;
            return !isFalseyValue(items[1]);
        },
        .builtin, .lambda, .macro, .atom => true,
    };
}

fn looksLikeShellCommandline(cmd: []const u8) bool {
    if (std.mem.indexOfAny(u8, cmd, "|;&><\n\r") != null) return true;

    const split_at = std.mem.indexOfAny(u8, cmd, " \t") orelse return false;
    if (std.mem.startsWith(u8, cmd, "./") or std.mem.startsWith(u8, cmd, "../")) return true;

    const first_word = cmd[0..split_at];
    if (std.mem.indexOfScalar(u8, first_word, '/') == null) return true;

    const rest = std.mem.trimLeft(u8, cmd[split_at..], " \t");
    const second_split_at = std.mem.indexOfAny(u8, rest, " \t") orelse rest.len;
    const second_word = rest[0..second_split_at];
    if (std.mem.indexOfScalar(u8, second_word, '/') != null) return false;

    return true;
}

fn looksLikeShellExpansionArg(arg: []const u8) bool {
    if (arg.len == 0) return false;
    if (arg[0] == '~') return true;
    if (std.mem.indexOfAny(u8, arg, "*?") != null) return true;

    const open = std.mem.indexOfScalar(u8, arg, '[') orelse return false;
    const close = std.mem.indexOfScalarPos(u8, arg, open + 1, ']') orelse return false;
    const inner = arg[(open + 1)..close];
    if (std.mem.indexOfScalar(u8, inner, '-') != null) return true;
    if (std.mem.indexOfAny(u8, inner, "!^") != null) return true;
    return false;
}

const Binding = struct {
    used: bool = false,
    diagnose_unused: bool = false,
};

const Scope = struct {
    allocator: std.mem.Allocator,
    parent: ?*Scope,
    bindings: std.StringHashMapUnmanaged(Binding) = .empty,

    fn init(allocator: std.mem.Allocator, parent: ?*Scope) Scope {
        return .{
            .allocator = allocator,
            .parent = parent,
            .bindings = .empty,
        };
    }

    fn deinit(self: *Scope) void {
        self.bindings.deinit(self.allocator);
        self.bindings = .empty;
    }

    fn root(self: *Scope) *Scope {
        var current: *Scope = self;
        while (current.parent) |p| current = p;
        return current;
    }

    fn markUsed(self: *Scope, name: []const u8) bool {
        var current: ?*Scope = self;
        while (current) |scope| {
            if (scope.bindings.getPtr(name)) |binding| {
                binding.used = true;
                return true;
            }
            current = scope.parent;
        }
        return false;
    }

    fn define(self: *Scope, name: []const u8, binding: Binding) !void {
        try self.bindings.put(self.allocator, name, binding);
    }

    fn defineCore(self: *Scope) !void {
        const core = [_][]const u8{
            "+",
            "-",
            "*",
            "/",
            "=",
            "atom",
            "deref",
            "reset!",
            "swap!",
            "inc",
            "dec",
            "not",
            "exec-parallel",
            "count",
            "first",
            "rest",
            "nth",
            "get",
            "assoc",
            "dissoc",
            "conj",
            "map",
            "filter",
            "reduce",
            "apply",
            "str",
            "pr-str",
            "string/split",
            "string/join",
            "print",
            "println",
            "eprint",
            "eprintln",
            "json/parse",
            "json/stringify",
            "slurp",
            "spit",
            "path/join",
            "path/dirname",
            "path/basename",
            "path/exists?",
            "path/expand-user",
            "time/now-ms",
            "time/sleep-ms",
            "env/get",
            "shell/quote",
            "shell/template",
            "zsh/glob",
            "exec",
            "pipe",
            "kill",
            "wait",
            "is",
            "list",
            "*args*",
        };
        for (core) |name| try self.define(name, .{});
    }
};

test "checkForms reports unbound symbol" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(+ 1 2)\n(foo 1)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unbound_symbol, diags[0].kind);
    try std.testing.expectEqualStrings("foo", diags[0].symbol);
}

test "checkForms treats set! as a special form" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(let* [x 1] (set! x 2) x)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms treats and/or as special forms" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(do (and true false) (or nil 1))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms reports unbound symbol for set! target" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(set! x 1)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unbound_symbol, diags[0].kind);
    try std.testing.expectEqualStrings("x", diags[0].symbol);
}

test "checkForms ignores quoted forms" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(quote (foo bar))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms treats core builtins as defined" {
    const allocator = std.testing.allocator;
    const forms = try readAll(
        allocator,
        "(do (count []) (first [1]) (rest [1 2]) (nth [1 2] 0) (get {:a 1} :a) (assoc {:a 1} :b 2) (dissoc {:a 1} :a) (conj [1] 2) (map (fn* [x] x) [1]) (str \"a\" 1) (pr-str \"a\" 1) (slurp \"a\") (spit \"a\" \"b\") (path/join \"a\" \"b\") (path/dirname \"a\") (path/basename \"a\") (path/exists? \"a\") (path/expand-user \"a\") (env/get \"HOME\") (kill 1234))",
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands load/require special forms" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(do (load \"foo.zl\") (require \"bar.zl\"))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms ignores load/require module symbols" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(do (load foo.bar) (require foo.baz))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands with-exec-stub special form" {
    const allocator = std.testing.allocator;
    const forms = try readAll(
        allocator,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :out \"ok\\n\"}} (exec \"/does/not/exist\"))",
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands with-pipe-stub special form" {
    const allocator = std.testing.allocator;
    const forms = try readAll(
        allocator,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 0}} (pipe [\"/does/not/exist\"] [\"cat\"]))",
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands with-exec special form" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(with-exec {:cwd \"/tmp\"} (exec \"/bin/echo\" \"hi\"))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands use-fixtures special form" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(do (use-fixtures {:before-each (fn* [] 1)}) (deftest t (is true)))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands snapshot special form" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(do (deftest t (snapshot :answer 42)) (run-tests))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands let* scoping and recursion" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(let* [f (fn* [] (f))]
        \\  (f))
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms flags self-reference in let* value expression" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(let* [x x] x)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqualStrings("x", diags[0].symbol);
}

test "checkForms treats fn* literal calls as immediate" {
    const allocator = std.testing.allocator;
    const forms = try readAll(allocator, "(def! f ((fn* [] (f))))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqualStrings("f", diags[0].symbol);
}

test "checkForms flags unused let* binding" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(let* [x 1] 2)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unused_local, diags[0].kind);
    try std.testing.expectEqualStrings("x", diags[0].symbol);
}

test "checkForms flags unused fn* parameter" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(fn* [x] 1)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unused_local, diags[0].kind);
    try std.testing.expectEqualStrings("x", diags[0].symbol);
}

test "checkForms does not flag unused names prefixed with underscore" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(let* [_x 1] 2)");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms treats promised references as uses" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(let* [x (fn* [] x)]
        \\  1)
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms treats promised uses as scoped to a single binding" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(let* [x (fn* [] x)]
        \\  1)
        \\(let* [x 1]
        \\  2)
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unused_local, diags[0].kind);
    try std.testing.expectEqualStrings("x", diags[0].symbol);
}

test "checkForms treats promised uses as shadowing outer bindings" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(let* [x 0]
        \\  x
        \\  (let* [x (fn* [] x)]
        \\    1))
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms understands ns-qualified global defs" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(ns foo)
        \\(def! a 1)
        \\(+ a 1)
        \\foo/a
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms flags unreachable if branches when condition is constant" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(if true 1 (foo))
        \\(if false (bar) 2)
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 2), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unreachable_form, diags[0].kind);
    try std.testing.expectEqualStrings("foo", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.unreachable_form, diags[1].kind);
    try std.testing.expectEqualStrings("bar", diags[1].symbol);
}

test "checkForms flags suspicious exec commandlines without :shell" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(exec "echo hello")
        \\(exec "echo hello | sed 's/hello/world/'")
        \\(exec "/usr/bin/env python script.py")
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 3), diags.len);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec, diags[0].kind);
    try std.testing.expectEqualStrings("echo hello", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec, diags[1].kind);
    try std.testing.expectEqualStrings("echo hello | sed 's/hello/world/'", diags[1].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec, diags[2].kind);
    try std.testing.expectEqualStrings("/usr/bin/env python script.py", diags[2].symbol);
}

test "checkForms does not flag exec argv calls or :shell exec" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(exec "echo" "hello")
        \\(exec {:shell true} "echo hello | sed 's/hello/world/'")
        \\(exec "/Applications/My Tool.app/Contents/MacOS/Tool" "--version")
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms flags suspicious exec argv args that look like shell expansions" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(exec "ls" "*.zig")
        \\(exec "echo" "[a-z].txt")
        \\(exec "~/bin/tool" "--version")
        \\(exec "cat" "~/.zshrc")
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 4), diags.len);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec_arg, diags[0].kind);
    try std.testing.expectEqualStrings("*.zig", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec_arg, diags[1].kind);
    try std.testing.expectEqualStrings("[a-z].txt", diags[1].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec_arg, diags[2].kind);
    try std.testing.expectEqualStrings("~/bin/tool", diags[2].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec_arg, diags[3].kind);
    try std.testing.expectEqualStrings("~/.zshrc", diags[3].symbol);
}

test "checkForms flags suspicious exec even when args include slashes" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(exec \"git -C /tmp status\")");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.suspicious_exec, diags[0].kind);
    try std.testing.expectEqualStrings("git -C /tmp status", diags[0].symbol);
}

test "checkForms flags suspicious pipe stages that look like shell commandlines" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(pipe ["echo hello"] ["cat"])
        \\(pipe ["echo hello | sed 's/hello/world/'"] ["cat"])
        \\(pipe '("echo hello") ["cat"])
        \\(pipe ["/tmp/tool --flag"] ["cat"])
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 4), diags.len);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe, diags[0].kind);
    try std.testing.expectEqualStrings("echo hello", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe, diags[1].kind);
    try std.testing.expectEqualStrings("echo hello | sed 's/hello/world/'", diags[1].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe, diags[2].kind);
    try std.testing.expectEqualStrings("echo hello", diags[2].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe, diags[3].kind);
    try std.testing.expectEqualStrings("/tmp/tool --flag", diags[3].symbol);
}

test "checkForms flags suspicious pipe argv args that look like shell expansions" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(pipe ["ls" "*.zig"] ["cat"])
        \\(pipe ["echo" "[a-z].txt"] ["cat"])
        \\(pipe ["~/bin/tool" "--version"] ["cat"])
        \\(pipe ["cat" "~/.zshrc"] ["wc" "-l"])
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 4), diags.len);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe_arg, diags[0].kind);
    try std.testing.expectEqualStrings("*.zig", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe_arg, diags[1].kind);
    try std.testing.expectEqualStrings("[a-z].txt", diags[1].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe_arg, diags[2].kind);
    try std.testing.expectEqualStrings("~/bin/tool", diags[2].symbol);
    try std.testing.expectEqual(DiagnosticKind.suspicious_pipe_arg, diags[3].kind);
    try std.testing.expectEqualStrings("~/.zshrc", diags[3].symbol);
}

test "checkForms does not flag normal pipe argv stages" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(pipe ["echo" "hello"] ["cat"])
        \\(pipe ["git" "-C" "/tmp" "status"] ["cat"])
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms flags unsafe :shell exec when command is computed" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(def! mk (fn* [] "echo hi"))
        \\(exec {:shell true} (mk))
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unsafe_shell_exec, diags[0].kind);
    try std.testing.expectEqualStrings("mk", diags[0].symbol);
}

test "checkForms allows :shell exec when command is built with shell/template" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(exec {:shell true} (shell/template \"echo {}\" \"hi\"))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkForms flags :shell exec when shell/template call is quoted" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(exec {:shell true} '(shell/template \"echo {}\" \"hi\"))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unsafe_shell_exec, diags[0].kind);
    try std.testing.expectEqualStrings("shell/template", diags[0].symbol);
}

test "checkForms still flags :shell exec when shell/template template is computed" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(def! tmpl (fn* [] "echo {}"))
        \\(exec {:shell true} (shell/template (tmpl) "hi"))
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unsafe_shell_exec, diags[0].kind);
    try std.testing.expectEqualStrings("shell/template", diags[0].symbol);
}

test "checkForms unsafe :shell exec diagnostic avoids synthetic quote symbol" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(exec {:shell true} '(mk))");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unsafe_shell_exec, diags[0].kind);
    try std.testing.expectEqualStrings("mk", diags[0].symbol);
}

test "checkForms flags :check false for exec and pipe" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator,
        \\(exec {:check false} "echo")
        \\(pipe {:check false} ["echo"] ["cat"])
    );
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 2), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unchecked_exit, diags[0].kind);
    try std.testing.expectEqualStrings("check", diags[0].symbol);
    try std.testing.expectEqual(DiagnosticKind.unchecked_exit, diags[1].kind);
    try std.testing.expectEqualStrings("check", diags[1].symbol);
}

test "checkForms flags :check false even when :shell is non-boolean" {
    const allocator = std.testing.allocator;

    const forms = try readAll(allocator, "(exec {:shell \"nope\" :check false} \"echo\")");
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkForms(allocator, forms);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 1), diags.len);
    try std.testing.expectEqual(DiagnosticKind.unchecked_exit, diags[0].kind);
    try std.testing.expectEqualStrings("check", diags[0].symbol);
}

test "checkFormsWithSourcePath treats defs from required modules as bound" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! baz (fn* [x] x))
        ,
    });

    const main_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "main.zl" });
    defer allocator.free(main_path);

    const main_source =
        \\(require foo.bar)
        \\(foo.bar/baz 1)
    ;
    const forms = try readAll(allocator, main_source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkFormsWithSourcePath(allocator, forms, main_path);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkFormsWithSourcePath resolves require :as namespace aliases" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! baz (fn* [x] x))
        ,
    });

    const main_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "main.zl" });
    defer allocator.free(main_path);

    const main_source =
        \\(ns user)
        \\(require foo.bar :as fb)
        \\(fb/baz 1)
    ;
    const forms = try readAll(allocator, main_source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkFormsWithSourcePath(allocator, forms, main_path);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

test "checkFormsWithSourcePath resolves require :as aliases declared in ns" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! baz (fn* [x] x))
        ,
    });

    const main_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "main.zl" });
    defer allocator.free(main_path);

    const main_source =
        \\(ns user (require foo.bar :as fb))
        \\(fb/baz 1)
    ;
    const forms = try readAll(allocator, main_source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkFormsWithSourcePath(allocator, forms, main_path);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "checkFormsWithSourcePath resolves required modules under $ZSH_LISP_PATH" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    if (!builtin.link_libc) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env_var_name: [:0]const u8 = "ZSH_LISP_PATH";

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("app");
    try tmp.dir.makePath("libroot/foo");
    try tmp.dir.writeFile(.{
        .sub_path = "libroot/foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! meaning 42)
        ,
    });

    const app_abs = try tmp.dir.realpathAlloc(allocator, "app");
    defer allocator.free(app_abs);
    const libroot_abs = try tmp.dir.realpathAlloc(allocator, "libroot");
    defer allocator.free(libroot_abs);

    var prev_z: ?[:0]u8 = null;
    defer if (prev_z) |z| allocator.free(z);

    const prev_owned = std.process.getEnvVarOwned(allocator, env_var_name[0..env_var_name.len]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EnvironmentVariableNotFound => null,
        else => null,
    };
    if (prev_owned) |buf| {
        defer allocator.free(buf);
        prev_z = try allocator.dupeZ(u8, buf);
    }

    defer {
        if (prev_z) |z| {
            _ = setenv(env_var_name.ptr, z.ptr, 1);
        } else {
            _ = unsetenv(env_var_name.ptr);
        }
    }

    const libroot_z = try allocator.dupeZ(u8, libroot_abs);
    defer allocator.free(libroot_z);

    try std.testing.expectEqual(@as(c_int, 0), setenv(env_var_name.ptr, libroot_z.ptr, 1));

    const main_path = try std.fs.path.join(allocator, &[_][]const u8{ app_abs, "main.zl" });
    defer allocator.free(main_path);

    const main_source =
        \\(require foo.bar)
        \\foo.bar/meaning
    ;
    const forms = try readAll(allocator, main_source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = try checkFormsWithSourcePath(allocator, forms, main_path);
    defer allocator.free(diags);

    try std.testing.expectEqual(@as(usize, 0), diags.len);
}

const builtin_mod = @import("builtin");
const supports_host_io = !builtin_mod.target.cpu.arch.isWasm();

const std = @import("std");
const shebang = @import("../shebang.zig");
const shell_backend = if (supports_host_io) @import("../shell_backend.zig") else struct {};
const parse_cache = if (supports_host_io) @import("parse_cache.zig") else struct {};
const reader = @import("reader.zig");
const errors = @import("errors.zig");
const printer = @import("printer.zig");
const Env = @import("env.zig").Env;
const MapEntry = @import("value.zig").MapEntry;
const Atom = @import("value.zig").Atom;
const Lambda = @import("value.zig").Lambda;
const Value = @import("value.zig").Value;

const prelude_cache_key_path = "zsh-lisp:prelude";
const prelude_source = @embedFile("../assets/prelude.zl");

const test_registry_name = "__zsh_lisp_tests__";
const fixtures_binding_name = "__zsh_lisp_fixtures__";
const namespace_binding_name = "__zsh_lisp_ns__";
const namespace_aliases_binding_name = "__zsh_lisp_ns_aliases__";
const load_dir_binding_name = "__zsh_lisp_load_dir__";
const require_set_binding_name = "__zsh_lisp_required__";
const require_loading_set_binding_name = "__zsh_lisp_requiring__";
const snapshot_file_binding_name = "__zsh_lisp_snapshot_file__";
const snapshots_binding_name = "__zsh_lisp_snapshots__";
const update_snapshots_binding_name = "__zsh_lisp_update_snapshots__";
const snapshots_used_binding_name = "__zsh_lisp_snapshots_used__";
const max_load_bytes = 16 * 1024 * 1024;

const ExecContext = struct {
    cwd: ?[]const u8 = null,
    env_entries: ?[]const MapEntry = null,
    trace: ?bool = null,
    prev: ?*const ExecContext = null,
};

threadlocal var active_exec_context: ?*const ExecContext = null;
threadlocal var active_exec_stub: ?[]const MapEntry = null;
threadlocal var active_pipe_stub: ?[]const MapEntry = null;
threadlocal var active_exec_pipe_protocol_mode: bool = false;
threadlocal var active_parse_cache_token_borrowed: bool = false;
threadlocal var active_tiered_compile_after_calls: usize = 0;
threadlocal var active_trace_writer: ?*std.io.Writer = null;
threadlocal var active_stdout_writer: ?*std.io.Writer = null;
threadlocal var active_stderr_writer: ?*std.io.Writer = null;

pub fn setTraceWriter(writer: ?*std.io.Writer) ?*std.io.Writer {
    const prev = active_trace_writer;
    active_trace_writer = writer;
    return prev;
}

pub fn setStdoutWriter(writer: ?*std.io.Writer) ?*std.io.Writer {
    const prev = active_stdout_writer;
    active_stdout_writer = writer;
    return prev;
}

pub fn setStderrWriter(writer: ?*std.io.Writer) ?*std.io.Writer {
    const prev = active_stderr_writer;
    active_stderr_writer = writer;
    return prev;
}

pub fn setExecPipeProtocolMode(enabled: bool) bool {
    const prev = active_exec_pipe_protocol_mode;
    active_exec_pipe_protocol_mode = enabled;
    return prev;
}

pub fn setParseCacheBorrowTokens(enabled: bool) bool {
    const prev = active_parse_cache_token_borrowed;
    active_parse_cache_token_borrowed = enabled;
    return prev;
}

pub fn getTieredCompileAfterCalls() usize {
    return active_tiered_compile_after_calls;
}

pub fn setTieredCompileAfterCalls(after_calls: usize) usize {
    const prev = active_tiered_compile_after_calls;
    active_tiered_compile_after_calls = after_calls;
    return prev;
}

fn readCacheForFileAllocMaybeNoCopy(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: []const u8,
    source_len: u64,
    source_mtime: i64,
    cache_hit_out: ?*bool,
) std.mem.Allocator.Error!?parse_cache.ReadCachedFileResult {
    if (active_parse_cache_token_borrowed) {
        return parse_cache.readCacheForFileNoCopyAlloc(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out);
    }
    return parse_cache.readCacheForFileAlloc(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out);
}

fn readCacheForFileCompiledAllocMaybeNoCopy(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: []const u8,
    source_len: u64,
    source_mtime: i64,
    cache_hit_out: ?*bool,
) std.mem.Allocator.Error!?parse_cache.ReadCachedFileCompiledResult {
    if (active_parse_cache_token_borrowed) {
        return parse_cache.readCacheForFileNoCopyCompiledAlloc(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out);
    }
    return parse_cache.readCacheForFileCompiledAlloc(allocator, cache_root, cache_key_path, source_len, source_mtime, cache_hit_out);
}

fn readAllWithSourceMapCachedMaybeNoCopy(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: ?[]const u8,
    input: []const u8,
    cache_meta: ?parse_cache.CacheMeta,
    cache_hit_out: ?*bool,
) reader.ReadError!reader.ReadAllWithSourceMapResult {
    if (active_parse_cache_token_borrowed) {
        return parse_cache.readAllWithSourceMapCachedNoCopy(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out);
    }
    return parse_cache.readAllWithSourceMapCached(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out);
}

fn readAllWithSourceMapCachedCompiledMaybeNoCopy(
    allocator: std.mem.Allocator,
    cache_root: std.fs.Dir,
    cache_key_path: ?[]const u8,
    input: []const u8,
    cache_meta: ?parse_cache.CacheMeta,
    cache_hit_out: ?*bool,
) reader.ReadError!parse_cache.ReadAllWithSourceMapCachedCompiledResult {
    if (active_parse_cache_token_borrowed) {
        return parse_cache.readAllWithSourceMapCachedNoCopyCompiled(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out);
    }
    return parse_cache.readAllWithSourceMapCachedCompiled(allocator, cache_root, cache_key_path, input, cache_meta, cache_hit_out);
}

fn loadPrelude(allocator: std.mem.Allocator, env: *Env) anyerror!void {
    if (prelude_source.len == 0) return;

    const root = rootEnv(env);
    var prev_ns: Value = .nil;
    var had_prev_ns = false;
    if (root.get(namespace_binding_name)) |ns_value| {
        prev_ns = try ns_value.clone(allocator);
        had_prev_ns = true;
    }
    defer prev_ns.deinit(allocator);
    errdefer restoreNamespaceAfterLoadBestEffort(allocator, root, had_prev_ns, prev_ns);

    if (builtin_mod.target.cpu.arch.isWasm()) {
        const prev_parse_ctx = errors.setSourceContext(.{
            .source_path = prelude_cache_key_path,
            .source = prelude_source,
            .base_offset = 0,
            .source_map = null,
        });
        defer _ = errors.setSourceContext(prev_parse_ctx);

        var parsed = try reader.readAllWithSourceMap(allocator, prelude_source);
        defer {
            for (parsed.forms) |*form| form.deinit(allocator);
            allocator.free(parsed.forms);
            parsed.source_map.deinit(allocator);
        }

        const prev_eval_ctx = errors.setSourceContext(.{
            .source_path = prelude_cache_key_path,
            .source = prelude_source,
            .base_offset = 0,
            .source_map = &parsed.source_map,
        });
        defer _ = errors.setSourceContext(prev_eval_ctx);

        var out = try evalFormsCompiled(allocator, env, parsed.forms);
        out.deinit(allocator);

        try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
        return;
    }

    const prev_parse_ctx = errors.setSourceContext(.{
        .source_path = prelude_cache_key_path,
        .source = prelude_source,
        .base_offset = 0,
        .source_map = null,
    });
    defer _ = errors.setSourceContext(prev_parse_ctx);

    var parsed = try readAllWithSourceMapCachedCompiledMaybeNoCopy(
        allocator,
        std.fs.cwd(),
        prelude_cache_key_path,
        prelude_source,
        .{
            .source_len = @intCast(prelude_source.len),
            .source_mtime = 0,
            .base_offset = 0,
        },
        null,
    );
    defer {
        if (parsed.compiled_forms) |compiled| parse_cache.deinitCompiledExprs(allocator, compiled);

        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const prev_eval_ctx = errors.setSourceContext(.{
        .source_path = prelude_cache_key_path,
        .source = prelude_source,
        .base_offset = 0,
        .source_map = &parsed.source_map,
    });
    defer _ = errors.setSourceContext(prev_eval_ctx);

    var out = if (parsed.compiled_forms) |compiled|
        try evalCompiledForms(allocator, env, compiled)
    else
        try evalFormsCompiled(allocator, env, parsed.forms);
    out.deinit(allocator);

    try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
}

pub fn initCoreEnv(allocator: std.mem.Allocator) !*Env {
    const env = try Env.create(allocator, null);
    errdefer env.deinit();

    const BuiltinFn = *const fn (allocator: std.mem.Allocator, args: []const Value) anyerror!Value;
    const CoreBuiltin = struct {
        name: []const u8,
        func: BuiltinFn,
    };
    const core_builtins_portable = [_]CoreBuiltin{
        .{ .name = "+", .func = builtinAdd },
        .{ .name = "-", .func = builtinSub },
        .{ .name = "*", .func = builtinMul },
        .{ .name = "/", .func = builtinDiv },
        .{ .name = "=", .func = builtinEql },
        .{ .name = "atom", .func = builtinAtom },
        .{ .name = "deref", .func = builtinDeref },
        .{ .name = "reset!", .func = builtinResetBang },
        .{ .name = "swap!", .func = builtinSwapBang },
        .{ .name = "count", .func = builtinCount },
        .{ .name = "first", .func = builtinFirst },
        .{ .name = "rest", .func = builtinRest },
        .{ .name = "nth", .func = builtinNth },
        .{ .name = "get", .func = builtinGet },
        .{ .name = "assoc", .func = builtinAssoc },
        .{ .name = "dissoc", .func = builtinDissoc },
        .{ .name = "conj", .func = builtinConj },
        .{ .name = "map", .func = builtinMap },
        .{ .name = "filter", .func = builtinFilter },
        .{ .name = "reduce", .func = builtinReduce },
        .{ .name = "apply", .func = builtinApply },
        .{ .name = "str", .func = builtinStr },
        .{ .name = "pr-str", .func = builtinPrStr },
        .{ .name = "string/split", .func = builtinStringSplit },
        .{ .name = "string/join", .func = builtinStringJoin },
        .{ .name = "print", .func = builtinPrint },
        .{ .name = "println", .func = builtinPrintln },
        .{ .name = "eprint", .func = builtinEprint },
        .{ .name = "eprintln", .func = builtinEprintln },
        .{ .name = "json/parse", .func = builtinJsonParse },
        .{ .name = "json/stringify", .func = builtinJsonStringify },
        .{ .name = "path/join", .func = builtinPathJoin },
        .{ .name = "path/dirname", .func = builtinPathDirname },
        .{ .name = "path/basename", .func = builtinPathBasename },
        .{ .name = "shell/quote", .func = builtinShellQuote },
        .{ .name = "shell/template", .func = builtinShellTemplate },
        .{ .name = "is", .func = builtinIs },
        .{ .name = "list", .func = builtinList },
    };

    const core_builtins_host = if (supports_host_io) [_]CoreBuiltin{
        .{ .name = "slurp", .func = builtinSlurp },
        .{ .name = "spit", .func = builtinSpit },
        .{ .name = "path/exists?", .func = builtinPathExists },
        .{ .name = "path/expand-user", .func = builtinPathExpandUser },
        .{ .name = "time/now-ms", .func = builtinTimeNowMs },
        .{ .name = "time/sleep-ms", .func = builtinTimeSleepMs },
        .{ .name = "env/get", .func = builtinEnvGet },
        .{ .name = "zsh/glob", .func = builtinZshGlob },
        .{ .name = "exec", .func = builtinExec },
        .{ .name = "pipe", .func = builtinPipe },
        .{ .name = "kill", .func = builtinKill },
        .{ .name = "wait", .func = builtinWait },
    } else [_]CoreBuiltin{};

    try env.ensureTotalCapacity(core_builtins_portable.len + core_builtins_host.len + 1);
    inline for (core_builtins_portable) |builtin_item| {
        try env.setOwnedStatic(builtin_item.name, .{ .builtin = builtin_item.func });
    }

    inline for (core_builtins_host) |builtin_item| {
        try env.setOwnedStatic(builtin_item.name, .{ .builtin = builtin_item.func });
    }

    const args_items = try allocator.alloc(Value, 0);
    try env.setOwnedStatic("*args*", .{ .vector = args_items });

    try loadPrelude(allocator, env);

    return env;
}

pub fn setLoadDirFromPath(allocator: std.mem.Allocator, env: *Env, path: []const u8) anyerror!void {
    const root = rootEnv(env);
    const abs_path = try std.fs.cwd().realpathAlloc(allocator, path);
    defer allocator.free(abs_path);

    const dir = std.fs.path.dirname(abs_path) orelse return error.InvalidPath;
    try setLoadDirOwned(allocator, root, dir);
}

pub fn eval(allocator: std.mem.Allocator, env: *Env, form: Value) anyerror!Value {
    errors.clearContext();
    return switch (form) {
        .nil, .boolean, .integer, .float, .builtin => form,
        .lambda => |ptr| blk: {
            ptr.retain();
            break :blk .{ .lambda = ptr };
        },
        .macro => |ptr| blk: {
            ptr.retain();
            break :blk .{ .macro = ptr };
        },
        .atom => |ptr| blk: {
            ptr.retain();
            break :blk .{ .atom = ptr };
        },
        .string, .keyword => try form.clone(allocator),
        .symbol => |name| {
            const bound = try resolveSymbol(allocator, env, name) orelse {
                const pushed = errors.pushTraceFrame(name, name);
                defer if (pushed) errors.popTraceFrame();
                errdefer errors.captureTraceIfEmpty();
                return errors.failUnboundSymbol(name);
            };
            return try bound.clone(allocator);
        },
        .list => |items| try evalList(allocator, env, items),
        .vector => |items| .{ .vector = try evalValues(allocator, env, items) },
        .map => |entries| .{ .map = try evalEntries(allocator, env, entries) },
        .set => |items| .{ .set = try evalSetValues(allocator, env, items) },
    };
}

fn evalList(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len == 0) return .{ .list = try allocator.alloc(Value, 0) };

    const head_token: ?[]const u8 = switch (items[0]) {
        .symbol => |sym| sym,
        else => null,
    };
    const head_label = head_token orelse "<call>";
    const pushed = errors.pushTraceFrame(head_label, head_token);
    defer if (pushed) errors.popTraceFrame();
    errdefer errors.captureTraceIfEmpty();

    if (isSymbol(items[0], "quote")) return evalQuote(allocator, items);
    if (isSymbol(items[0], "if")) return evalIf(allocator, env, items);
    if (isSymbol(items[0], "and")) return evalAnd(allocator, env, items);
    if (isSymbol(items[0], "or")) return evalOr(allocator, env, items);
    if (isSymbol(items[0], "do")) return evalDo(allocator, env, items);
    if (isSymbol(items[0], "ns")) return evalNs(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "load")) return evalLoad(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "require")) return evalRequire(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "with-exec-stub")) return evalWithExecStub(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "with-pipe-stub")) return evalWithPipeStub(allocator, env, items);
    if (isSymbol(items[0], "with-exec")) return evalWithExec(allocator, env, items);
    if (isSymbol(items[0], "def!")) return evalDef(allocator, env, items);
    if (isSymbol(items[0], "set!")) return evalSetBang(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "deftest")) return evalDeftest(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "use-fixtures")) return evalUseFixtures(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "snapshot")) return evalSnapshot(allocator, env, items);
    if (isSymbol(items[0], "defmacro!")) return evalDefmacro(allocator, env, items);
    if (isSymbol(items[0], "let*")) return evalLet(allocator, env, items);
    if (isSymbol(items[0], "fn*")) return evalFn(allocator, env, items);
    if (isSymbol(items[0], "macroexpand")) return evalMacroExpand(allocator, env, items);
    if (supports_host_io and isSymbol(items[0], "run-tests")) return evalRunTests(allocator, env, items);

    var op = try eval(allocator, env, items[0]);
    defer op.deinit(allocator);

    switch (op) {
        .macro => |func| {
            var expanded = try callLambda(allocator, null, func, items[1..]);
            defer expanded.deinit(allocator);
            return eval(allocator, env, expanded);
        },
        else => {},
    }

    const args = try evalValues(allocator, env, items[1..]);
    defer deinitValues(allocator, args);

    return switch (op) {
        .builtin => |func| try func(allocator, args),
        .lambda => |func| try callLambda(allocator, null, func, args),
        else => error.NotCallable,
    };
}

fn evalQuote(allocator: std.mem.Allocator, items: []const Value) anyerror!Value {
    if (items.len != 2) return errors.failExpectedArity("quote", 1, 1, items.len - 1);
    return items[1].clone(allocator);
}

fn evalIf(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3 or items.len > 4) return errors.failExpectedArity("if", 2, 3, items.len - 1);

    const cond_truthy: ?bool = switch (items[1]) {
        .nil => false,
        .boolean => |b| b,
        .integer, .float, .string, .keyword => true,
        else => null,
    };
    if (cond_truthy) |truthy| {
        if (truthy) return eval(allocator, env, items[2]);
        if (items.len == 4) return eval(allocator, env, items[3]);
        return .nil;
    }

    var cond = try eval(allocator, env, items[1]);
    defer cond.deinit(allocator);

    if (isTruthy(cond)) return eval(allocator, env, items[2]);
    if (items.len == 4) return eval(allocator, env, items[3]);
    return .nil;
}

fn evalAnd(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    var result: Value = .{ .boolean = true };
    errdefer result.deinit(allocator);
    if (items.len == 1) return result;

    for (items[1..]) |form| {
        const next = try eval(allocator, env, form);
        if (!isTruthy(next)) {
            result.deinit(allocator);
            return next;
        }
        result.deinit(allocator);
        result = next;
    }

    return result;
}

fn evalOr(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    var result: Value = .nil;
    errdefer result.deinit(allocator);
    if (items.len == 1) return result;

    for (items[1..]) |form| {
        const next = try eval(allocator, env, form);
        if (isTruthy(next)) {
            result.deinit(allocator);
            return next;
        }
        result.deinit(allocator);
        result = next;
    }

    return result;
}

fn evalDo(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    return evalForms(allocator, env, items[1..]);
}

fn evalNs(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 2) return errors.failExpectedArity("ns", 1, null, items.len - 1);

    const ns_name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    const root = rootEnv(env);
    try root.set(namespace_binding_name, .{ .symbol = ns_name });

    for (items[2..]) |directive| {
        const directive_items = switch (directive) {
            .list => |list_items| list_items,
            else => return error.ExpectedList,
        };
        if (directive_items.len == 0) return error.ExpectedList;

        const head = switch (directive_items[0]) {
            .symbol => |sym| sym,
            else => return error.ExpectedSymbol,
        };
        const is_valid_directive = std.mem.eql(u8, head, "require") or std.mem.eql(u8, head, "load");
        if (!is_valid_directive) return error.InvalidNsDirective;

        var out = try eval(allocator, env, directive);
        defer out.deinit(allocator);
    }

    return items[1].clone(allocator);
}

const LoadSpec = struct {
    path: []const u8,
    owned: ?[]u8,

    fn deinit(self: LoadSpec, allocator: std.mem.Allocator) void {
        if (self.owned) |buf| allocator.free(buf);
    }
};

fn moduleSymbolToPathAlloc(allocator: std.mem.Allocator, sym: []const u8) anyerror![]u8 {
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

fn loadSpecFromSymbol(allocator: std.mem.Allocator, sym: []const u8) anyerror!LoadSpec {
    const buf = try moduleSymbolToPathAlloc(allocator, sym);
    return .{ .path = buf, .owned = buf };
}

fn loadSpecFromValue(allocator: std.mem.Allocator, value: Value) anyerror!LoadSpec {
    switch (value) {
        .string => |s| return .{ .path = s, .owned = null },
        .symbol => |sym| return loadSpecFromSymbol(allocator, sym),
        .list => |items| {
            if (items.len == 2 and isSymbol(items[0], "quote")) {
                switch (items[1]) {
                    .string => |s| return .{ .path = s, .owned = null },
                    .symbol => |sym| return loadSpecFromSymbol(allocator, sym),
                    else => {},
                }
            }
        },
        else => {},
    }

    return error.ExpectedString;
}

fn moduleSymbolFromValue(value: Value) ?[]const u8 {
    return switch (value) {
        .symbol => |sym| sym,
        .list => |items| blk: {
            if (items.len == 2 and isSymbol(items[0], "quote")) {
                switch (items[1]) {
                    .symbol => |sym| break :blk sym,
                    else => {},
                }
            }
            break :blk null;
        },
        else => null,
    };
}

fn parseRequireAlias(items: []const Value) anyerror!?[]const u8 {
    var alias: ?[]const u8 = null;
    var i: usize = 2;
    while (i < items.len) {
        const key = switch (items[i]) {
            .keyword => |kw| kw,
            else => return error.ExpectedKeyword,
        };

        if (std.mem.eql(u8, key, "as")) {
            if (i + 1 >= items.len) return error.ExpectedSymbol;
            alias = switch (items[i + 1]) {
                .symbol => |sym| sym,
                else => return error.ExpectedSymbol,
            };
            i += 2;
            continue;
        }

        return error.UnknownOption;
    }
    return alias;
}

fn evalLoad(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 2) return errors.failExpectedArity("load", 1, 1, items.len - 1);

    const load_spec = try loadSpecFromValue(allocator, items[1]);
    defer load_spec.deinit(allocator);

    const root = rootEnv(env);
    var prev_ns: Value = .nil;
    var had_prev_ns = false;
    if (root.get(namespace_binding_name)) |ns_value| {
        prev_ns = try ns_value.clone(allocator);
        had_prev_ns = true;
    }
    defer prev_ns.deinit(allocator);
    errdefer restoreNamespaceAfterLoadBestEffort(allocator, root, had_prev_ns, prev_ns);

    var prev_load_dir: Value = .nil;
    var had_prev_load_dir = false;
    if (root.get(load_dir_binding_name)) |dir_value| {
        prev_load_dir = try dir_value.clone(allocator);
        had_prev_load_dir = true;
    }
    defer prev_load_dir.deinit(allocator);
    errdefer restoreLoadDirAfterLoadBestEffort(allocator, root, had_prev_load_dir, prev_load_dir);

    const resolved_path = resolveLoadPathAlloc(allocator, root, load_spec.path) catch |err| {
        errors.pushFileContext(.load, load_spec.path);
        return err;
    };
    defer allocator.free(resolved_path);
    errdefer errors.pushFileContext(.load, resolved_path);

    const resolved_dir = std.fs.path.dirname(resolved_path) orelse return error.InvalidPath;
    try setLoadDirOwned(allocator, root, resolved_dir);

    const stat = try std.fs.cwd().statFile(resolved_path);
    const mtime: i64 = @intCast(stat.mtime);
    const cached_opt = try readCacheForFileCompiledAllocMaybeNoCopy(allocator, std.fs.cwd(), resolved_path, stat.size, mtime, null);
    if (cached_opt) |cached_const| {
        var cached = cached_const;
        const skip_cached_cleanup = active_parse_cache_token_borrowed;
        defer {
            if (!skip_cached_cleanup) {
                if (cached.compiled_forms) |compiled| parse_cache.deinitCompiledExprs(allocator, compiled);
                for (cached.forms) |*form| form.deinit(allocator);
                allocator.free(cached.forms);
                cached.source_map.deinit(allocator);
            }
        }

        const prev_ctx = errors.setSourceContext(.{
            .source_path = resolved_path,
            .source = null,
            .base_offset = cached.base_offset,
            .source_map = &cached.source_map,
        });
        defer _ = errors.setSourceContext(prev_ctx);

        var out = if (cached.compiled_forms) |compiled|
            try evalCompiledForms(allocator, root, compiled)
        else
            try evalFormsCompiled(allocator, root, cached.forms);
        errdefer out.deinit(allocator);

        try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
        try restoreLoadDirAfterLoad(allocator, root, had_prev_load_dir, &prev_load_dir);

        return out;
    }

    const source = try std.fs.cwd().readFileAlloc(allocator, resolved_path, max_load_bytes);
    defer allocator.free(source);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = errors.setSourceContext(.{
        .source_path = resolved_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = errors.setSourceContext(prev_parse_ctx);

    var cache_hit = false;
    var parsed = try readAllWithSourceMapCachedMaybeNoCopy(allocator, std.fs.cwd(), resolved_path, parts.rest, .{
        .source_len = @intCast(source.len),
        .source_mtime = mtime,
        .base_offset = @intCast(base_offset),
    }, &cache_hit);
    const skip_cleanup = active_parse_cache_token_borrowed and cache_hit;
    defer {
        if (!skip_cleanup) parsed.source_map.deinit(allocator);
    }
    const prev_ctx = errors.setSourceContext(.{
        .source_path = resolved_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = &parsed.source_map,
    });
    defer _ = errors.setSourceContext(prev_ctx);

    const forms = parsed.forms;
    defer {
        if (!skip_cleanup) {
            for (forms) |*form| form.deinit(allocator);
            allocator.free(forms);
        }
    }

    var out = try evalFormsCompiled(allocator, root, forms);
    errdefer out.deinit(allocator);

    try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
    try restoreLoadDirAfterLoad(allocator, root, had_prev_load_dir, &prev_load_dir);

    return out;
}

fn evalRequire(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 2) return errors.failExpectedArity("require", 1, null, items.len - 1);

    const alias = try parseRequireAlias(items);
    const target_ns: ?[]const u8 = if (alias != null) moduleSymbolFromValue(items[1]) orelse return error.ExpectedSymbol else null;

    const load_spec = try loadSpecFromValue(allocator, items[1]);
    defer load_spec.deinit(allocator);

    const root = rootEnv(env);
    const resolved_path = resolveLoadPathAlloc(allocator, root, load_spec.path) catch |err| {
        errors.pushFileContext(.require, load_spec.path);
        return err;
    };
    defer allocator.free(resolved_path);
    errdefer errors.pushFileContext(.require, resolved_path);

    if (isAlreadyRequired(root, resolved_path)) {
        if (alias) |name| {
            const from_ns = currentNamespace(env) orelse "";
            try setNamespaceAlias(allocator, root, from_ns, name, target_ns.?);
        }
        return .nil;
    }

    if (isAlreadyRequiring(root, resolved_path)) return error.CircularRequire;

    const existing_require_loading_set = root.get(require_loading_set_binding_name);

    var prev_require_loading_set: Value = .nil;
    var had_prev_require_loading_set = false;
    if (existing_require_loading_set) |v| {
        prev_require_loading_set = try v.clone(allocator);
        had_prev_require_loading_set = true;
    }
    defer prev_require_loading_set.deinit(allocator);
    errdefer restoreRequireLoadingSetAfterLoad(allocator, root, had_prev_require_loading_set, &prev_require_loading_set) catch {};

    {
        const updated_set = try appendStringToSetValueAlloc(allocator, existing_require_loading_set, resolved_path);
        try root.setOwned(require_loading_set_binding_name, updated_set);
    }

    var prev_ns: Value = .nil;
    var had_prev_ns = false;
    if (root.get(namespace_binding_name)) |ns_value| {
        prev_ns = try ns_value.clone(allocator);
        had_prev_ns = true;
    }
    defer prev_ns.deinit(allocator);
    var restore_ns_on_error = true;
    errdefer if (restore_ns_on_error) restoreNamespaceAfterLoadBestEffort(allocator, root, had_prev_ns, prev_ns);

    var prev_load_dir: Value = .nil;
    var had_prev_load_dir = false;
    if (root.get(load_dir_binding_name)) |dir_value| {
        prev_load_dir = try dir_value.clone(allocator);
        had_prev_load_dir = true;
    }
    defer prev_load_dir.deinit(allocator);
    var restore_load_dir_on_error = true;
    errdefer if (restore_load_dir_on_error) restoreLoadDirAfterLoadBestEffort(allocator, root, had_prev_load_dir, prev_load_dir);

    const resolved_dir = std.fs.path.dirname(resolved_path) orelse return error.InvalidPath;
    try setLoadDirOwned(allocator, root, resolved_dir);

    const stat = try std.fs.cwd().statFile(resolved_path);
    const mtime: i64 = @intCast(stat.mtime);
    const cached_opt = try readCacheForFileCompiledAllocMaybeNoCopy(allocator, std.fs.cwd(), resolved_path, stat.size, mtime, null);
    if (cached_opt) |cached_const| {
        var cached = cached_const;
        const skip_cached_cleanup = active_parse_cache_token_borrowed;
        defer {
            if (!skip_cached_cleanup) {
                if (cached.compiled_forms) |compiled| parse_cache.deinitCompiledExprs(allocator, compiled);
                for (cached.forms) |*form| form.deinit(allocator);
                allocator.free(cached.forms);
                cached.source_map.deinit(allocator);
            }
        }

        const prev_ctx = errors.setSourceContext(.{
            .source_path = resolved_path,
            .source = null,
            .base_offset = cached.base_offset,
            .source_map = &cached.source_map,
        });
        defer _ = errors.setSourceContext(prev_ctx);

        var out = if (cached.compiled_forms) |compiled|
            try evalCompiledForms(allocator, root, compiled)
        else
            try evalFormsCompiled(allocator, root, cached.forms);
        defer out.deinit(allocator);

        if (alias) |name| {
            const from_ns = valueNameBytes(prev_ns) orelse "";
            try setNamespaceAlias(allocator, root, from_ns, name, target_ns.?);
        }

        try restoreLoadDirAfterLoad(allocator, root, had_prev_load_dir, &prev_load_dir);
        restore_load_dir_on_error = false;
        try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
        restore_ns_on_error = false;

        const existing_require_set = root.get(require_set_binding_name);
        const updated_set = try appendStringToSetValueAlloc(allocator, existing_require_set, resolved_path);
        try root.setOwned(require_set_binding_name, updated_set);

        try restoreRequireLoadingSetAfterLoad(allocator, root, had_prev_require_loading_set, &prev_require_loading_set);

        return .nil;
    }

    const source = try std.fs.cwd().readFileAlloc(allocator, resolved_path, max_load_bytes);
    defer allocator.free(source);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = errors.setSourceContext(.{
        .source_path = resolved_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = errors.setSourceContext(prev_parse_ctx);

    var cache_hit = false;
    var parsed = try readAllWithSourceMapCachedMaybeNoCopy(allocator, std.fs.cwd(), resolved_path, parts.rest, .{
        .source_len = @intCast(source.len),
        .source_mtime = mtime,
        .base_offset = @intCast(base_offset),
    }, &cache_hit);
    const skip_cleanup = active_parse_cache_token_borrowed and cache_hit;
    defer {
        if (!skip_cleanup) parsed.source_map.deinit(allocator);
    }
    const prev_ctx = errors.setSourceContext(.{
        .source_path = resolved_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = &parsed.source_map,
    });
    defer _ = errors.setSourceContext(prev_ctx);

    const forms = parsed.forms;
    defer {
        if (!skip_cleanup) {
            for (forms) |*form| form.deinit(allocator);
            allocator.free(forms);
        }
    }

    var out = try evalFormsCompiled(allocator, root, forms);
    defer out.deinit(allocator);

    if (alias) |name| {
        const from_ns = valueNameBytes(prev_ns) orelse "";
        try setNamespaceAlias(allocator, root, from_ns, name, target_ns.?);
    }

    try restoreLoadDirAfterLoad(allocator, root, had_prev_load_dir, &prev_load_dir);
    restore_load_dir_on_error = false;
    try restoreNamespaceAfterLoad(allocator, root, had_prev_ns, &prev_ns);
    restore_ns_on_error = false;

    const existing_require_set = root.get(require_set_binding_name);
    const updated_set = try appendStringToSetValueAlloc(allocator, existing_require_set, resolved_path);
    try root.setOwned(require_set_binding_name, updated_set);

    try restoreRequireLoadingSetAfterLoad(allocator, root, had_prev_require_loading_set, &prev_require_loading_set);

    return .nil;
}

fn evalWithExecStub(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("with-exec-stub", 2, null, items.len - 1);

    var stubs_value = try eval(allocator, env, items[1]);
    defer stubs_value.deinit(allocator);

    const prev_stub = active_exec_stub;
    active_exec_stub = switch (stubs_value) {
        .map => |entries| entries,
        .nil => null,
        else => return error.ExpectedMap,
    };
    defer active_exec_stub = prev_stub;

    return evalFormsCompiled(allocator, env, items[2..]);
}

fn evalWithPipeStub(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("with-pipe-stub", 2, null, items.len - 1);

    var stubs_value = try eval(allocator, env, items[1]);
    defer stubs_value.deinit(allocator);

    const prev_stub = active_pipe_stub;
    active_pipe_stub = switch (stubs_value) {
        .map => |entries| entries,
        .nil => null,
        else => return error.ExpectedMap,
    };
    defer active_pipe_stub = prev_stub;

    return evalFormsCompiled(allocator, env, items[2..]);
}

fn applyWithExecOpts(ctx: *ExecContext, opts_entries: []const MapEntry) anyerror!void {
    for (opts_entries) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => return error.ExpectedKeyword,
        };

        if (std.mem.eql(u8, key, "cwd")) {
            ctx.cwd = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "env")) {
            ctx.env_entries = switch (entry.value) {
                .map => |entries| entries,
                else => return error.ExpectedMap,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "trace")) {
            ctx.trace = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        return error.UnknownOption;
    }
}

fn evalWithExec(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("with-exec", 2, null, items.len - 1);

    var opts_value = try eval(allocator, env, items[1]);
    defer opts_value.deinit(allocator);

    const opts_entries = switch (opts_value) {
        .map => |entries| entries,
        .nil => &[_]MapEntry{},
        else => return error.ExpectedMap,
    };

    const prev = active_exec_context;
    var ctx: ExecContext = .{ .prev = prev };
    try applyWithExecOpts(&ctx, opts_entries);

    active_exec_context = &ctx;
    defer active_exec_context = prev;

    return evalFormsCompiled(allocator, env, items[2..]);
}

fn evalDef(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return errors.failExpectedArity("def!", 2, 2, items.len - 1);

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    const name_buf = try qualifiedNameAlloc(allocator, env, name);
    defer if (name_buf) |buf| allocator.free(buf);
    const qualified_name = name_buf orelse name;

    var value = try eval(allocator, env, items[2]);
    errdefer value.deinit(allocator);
    try env.set(qualified_name, value);
    return value;
}

fn evalSetBang(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return errors.failExpectedArity("set!", 2, 2, items.len - 1);

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    var target = try resolveSetBangTarget(allocator, env, name) orelse return errors.failUnboundSymbol(name);
    defer target.deinit(allocator);

    var value = try eval(allocator, env, items[2]);
    errdefer value.deinit(allocator);
    try target.env.set(target.name, value);
    return value;
}

const TestFixtures = struct {
    before_each: ?Value = null,
    after_each: ?Value = null,
};

const OwnedTestFixtures = struct {
    before_each: ?Value = null,
    after_each: ?Value = null,

    fn deinit(self: *OwnedTestFixtures, allocator: std.mem.Allocator) void {
        if (self.before_each) |*callable| callable.deinit(allocator);
        if (self.after_each) |*callable| callable.deinit(allocator);
        self.* = .{};
    }
};

fn parseTestFixtures(value: Value) anyerror!TestFixtures {
    if (value == .nil) return .{};

    const entries = switch (value) {
        .map => |map_entries| map_entries,
        else => return error.ExpectedMap,
    };

    var fixtures: TestFixtures = .{};
    for (entries) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => return error.ExpectedKeyword,
        };

        const fixture_value: ?Value = switch (entry.value) {
            .nil => null,
            .lambda, .builtin => entry.value,
            else => return error.NotCallable,
        };

        if (std.mem.eql(u8, key, "before-each")) {
            fixtures.before_each = fixture_value;
            continue;
        }
        if (std.mem.eql(u8, key, "after-each")) {
            fixtures.after_each = fixture_value;
            continue;
        }

        return error.UnknownOption;
    }

    return fixtures;
}

fn ownedTestFixtures(allocator: std.mem.Allocator, root: *Env) anyerror!OwnedTestFixtures {
    const fixtures = try parseTestFixtures(root.get(fixtures_binding_name) orelse .nil);

    var owned: OwnedTestFixtures = .{};
    errdefer owned.deinit(allocator);

    if (fixtures.before_each) |callable| {
        owned.before_each = try callable.clone(allocator);
    }
    if (fixtures.after_each) |callable| {
        owned.after_each = try callable.clone(allocator);
    }

    return owned;
}

fn callCallable0Discard(allocator: std.mem.Allocator, callable: Value) anyerror!void {
    var out = switch (callable) {
        .lambda => |func| try callLambda(allocator, null, func, &.{}),
        .builtin => |func| try func(allocator, &.{}),
        else => return error.NotCallable,
    };
    out.deinit(allocator);
}

fn evalDeftest(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("deftest", 2, null, items.len - 1);

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    const name_buf = try qualifiedNameAlloc(allocator, env, name);
    defer if (name_buf) |buf| allocator.free(buf);
    const qualified_name = name_buf orelse name;

    const captured_env: *anyopaque = @ptrCast(env);
    const lambda = try Lambda.create(allocator, captured_env, envRetainOpaque, envReleaseOpaque, &.{}, items[2..]);

    var fn_value: Value = .{ .lambda = lambda };
    errdefer fn_value.deinit(allocator);

    const root = rootEnv(env);
    try root.set(qualified_name, fn_value);
    try registerTest(allocator, root, qualified_name);

    return fn_value;
}

fn evalUseFixtures(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 2) return errors.failExpectedArity("use-fixtures", 1, 1, items.len - 1);

    var fixtures_value = try eval(allocator, env, items[1]);
    errdefer fixtures_value.deinit(allocator);

    _ = try parseTestFixtures(fixtures_value);

    const root = rootEnv(env);
    try root.setOwned(fixtures_binding_name, fixtures_value);
    fixtures_value = .nil;

    return .nil;
}

fn evalSnapshot(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return errors.failExpectedArity("snapshot", 2, 2, items.len - 1);

    var key_value = try eval(allocator, env, items[1]);
    defer key_value.deinit(allocator);

    const key_name = switch (key_value) {
        .keyword => |kw| kw,
        else => return error.ExpectedKeyword,
    };

    var actual_value = try eval(allocator, env, items[2]);
    defer actual_value.deinit(allocator);

    if (!snapshotValueSupported(actual_value)) return error.SnapshotUnsupportedValue;

    const root = rootEnv(env);

    const snapshot_file_value = root.get(snapshot_file_binding_name) orelse return error.SnapshotNotConfigured;
    const snapshot_file = switch (snapshot_file_value) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const update_value = root.get(update_snapshots_binding_name);
    const update_snapshots = if (update_value) |v| switch (v) {
        .boolean => |b| b,
        .nil => false,
        else => return error.ExpectedBoolean,
    } else false;

    const snapshots_value = root.get(snapshots_binding_name) orelse return error.SnapshotNotConfigured;
    const snapshot_entries: []const MapEntry = switch (snapshots_value) {
        .map => |entries| entries,
        else => return error.ExpectedMap,
    };

    try root.set(snapshots_used_binding_name, .{ .boolean = true });

    if (findEntryIndex(snapshot_entries, key_value)) |idx| {
        const expected_value = snapshot_entries[idx].value;
        if (Value.eql(expected_value, actual_value)) return .{ .boolean = true };

        if (!update_snapshots) {
            const actual_str = try printer.valueToStringAlloc(allocator, actual_value);
            defer allocator.free(actual_str);
            const expected_str = try printer.valueToStringAlloc(allocator, expected_value);
            defer allocator.free(expected_str);
            return errors.failSnapshotMismatch(key_name, snapshot_file, expected_str, actual_str);
        }
    } else if (!update_snapshots) {
        const actual_str = try printer.valueToStringAlloc(allocator, actual_value);
        defer allocator.free(actual_str);
        return errors.failSnapshotMissing(key_name, snapshot_file, actual_str);
    }

    const updated = try snapshotMapUpsertAlloc(allocator, snapshot_entries, key_value, actual_value);
    try root.setOwned(snapshots_binding_name, updated);
    return .{ .boolean = true };
}

fn evalDefmacro(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return errors.failExpectedArity("defmacro!", 2, 2, items.len - 1);

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    const name_buf = try qualifiedNameAlloc(allocator, env, name);
    defer if (name_buf) |buf| allocator.free(buf);
    const qualified_name = name_buf orelse name;

    var fn_value = try eval(allocator, env, items[2]);
    errdefer fn_value.deinit(allocator);

    const lambda = switch (fn_value) {
        .lambda => |ptr| ptr,
        else => return error.ExpectedLambda,
    };
    fn_value = .nil;

    var macro_value: Value = .{ .macro = lambda };
    errdefer macro_value.deinit(allocator);
    try env.set(qualified_name, macro_value);
    return macro_value;
}

fn evalLet(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("let*", 2, null, items.len - 1);

    const bindings = switch (items[1]) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };
    if (bindings.len % 2 != 0) return error.ExpectedEvenBindings;

    var current = try Env.create(allocator, env);
    defer current.deinit();

    var i: usize = 0;
    while (i < bindings.len) : (i += 2) {
        const name = switch (bindings[i]) {
            .symbol => |sym| sym,
            else => return error.ExpectedSymbol,
        };

        var value = try eval(allocator, current, bindings[i + 1]);
        defer value.deinit(allocator);

        const next = try Env.create(allocator, current);
        errdefer next.deinit();
        try next.set(name, value);

        const prev = current;
        current = next;
        prev.deinit();
    }

    return evalForms(allocator, current, items[2..]);
}

fn evalMacroExpand(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 2) return errors.failExpectedArity("macroexpand", 1, 1, items.len - 1);
    return macroExpandAll(allocator, env, items[1]);
}

fn macroExpandAll(allocator: std.mem.Allocator, env: *Env, form: Value) anyerror!Value {
    const max_expansions: usize = 1000;

    var current = try form.clone(allocator);
    errdefer current.deinit(allocator);

    var expansions: usize = 0;
    while (true) {
        const list_items = switch (current) {
            .list => |items| items,
            else => break,
        };
        if (list_items.len == 0) break;

        const head = list_items[0];
        const head_sym = switch (head) {
            .symbol => |sym| sym,
            else => break,
        };
        if (isSpecialFormHead(head)) break;

        const bound = try resolveSymbol(allocator, env, head_sym) orelse break;
        const func = switch (bound) {
            .macro => |ptr| ptr,
            else => break,
        };

        var expanded = try callLambda(allocator, null, func, list_items[1..]);
        errdefer expanded.deinit(allocator);

        current.deinit(allocator);
        current = expanded;
        expanded = .nil;

        expansions += 1;
        if (expansions > max_expansions) return error.MacroExpansionLimit;
    }

    return current;
}

fn evalForms(allocator: std.mem.Allocator, env: *Env, forms: []const Value) anyerror!Value {
    var last: Value = .nil;
    errdefer last.deinit(allocator);

    for (forms) |form| {
        const next = try eval(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }

    return last;
}

pub fn evalFormsCompiled(allocator: std.mem.Allocator, env: *Env, forms: []const Value) anyerror!Value {
    if (forms.len == 0) return .nil;

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const compiled = try compileExprSlice(arena.allocator(), forms);
    return evalCompiledForms(allocator, env, compiled);
}

/// Compiles `forms` for reuse with `evalCompiledForms`.
///
/// The returned compiled expressions borrow slices (and sometimes pointers) from the input `forms`, so callers
/// must keep `forms` alive and at stable addresses for as long as the compiled result is used.
pub fn compileForms(allocator: std.mem.Allocator, forms: []const Value) std.mem.Allocator.Error!Lambda.Compiled {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const compiled_body = try compileExprSlice(arena.allocator(), forms);
    return .{
        .arena = arena,
        .body = compiled_body,
    };
}

fn compileLambdaBody(func: *Lambda) std.mem.Allocator.Error!void {
    if (func.compiled != null) return;

    const allocator = func.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    const compiled_body = try compileExprSlice(a, func.body);

    func.compiled = .{
        .arena = arena,
        .body = compiled_body,
    };
}

fn compileExprSlice(allocator: std.mem.Allocator, items: []const Value) std.mem.Allocator.Error![]Lambda.CompiledExpr {
    const out = try allocator.alloc(Lambda.CompiledExpr, items.len);
    for (items, 0..) |_, i| out[i] = try compileExpr(allocator, &items[i]);
    return out;
}

fn listKindSupportsCompiledEval(kind: Lambda.ListKind) bool {
    return switch (kind) {
        .call, .quote, .if_, .and_, .or_, .do, .def, .let_, .set_bang, .with_exec => true,
        .with_exec_stub, .with_pipe_stub => supports_host_io,
        else => false,
    };
}

fn compileExpr(allocator: std.mem.Allocator, value: *const Value) std.mem.Allocator.Error!Lambda.CompiledExpr {
    return switch (value.*) {
        .nil => .nil,
        .boolean => |b| .{ .boolean = b },
        .integer => |v| .{ .integer = v },
        .float => |v| .{ .float = v },
        .string => |buf| .{ .string = buf },
        .symbol => |buf| .{ .symbol = buf },
        .keyword => |buf| .{ .keyword = buf },
        .list => |items| blk: {
            const kind = compileListKind(items);
            if (!listKindSupportsCompiledEval(kind)) break :blk .{ .raw = value };

            const head_token: ?[]const u8 = if (items.len == 0) null else switch (items[0]) {
                .symbol => |sym| sym,
                else => null,
            };

            const compiled_items: []Lambda.CompiledExpr = if (kind == .quote)
                @constCast(&[_]Lambda.CompiledExpr{})
            else
                try compileExprSlice(allocator, items);

            break :blk .{
                .list = .{
                    .kind = kind,
                    .items = items,
                    .compiled_items = compiled_items,
                    .head_token = head_token,
                },
            };
        },
        .vector => |items| blk: {
            break :blk .{ .vector = try compileExprSlice(allocator, items) };
        },
        .set => |items| blk: {
            break :blk .{ .set = try compileExprSlice(allocator, items) };
        },
        .map => |entries| blk: {
            const out = try allocator.alloc(Lambda.CompiledMapEntry, entries.len);
            for (entries, 0..) |entry, i| {
                out[i] = .{
                    .key = try compileExpr(allocator, &entry.key),
                    .value = try compileExpr(allocator, &entry.value),
                };
            }
            break :blk .{ .map = out };
        },
        else => .{ .raw = value },
    };
}

fn compileListKind(items: []const Value) Lambda.ListKind {
    if (items.len == 0) return .call;
    const head = switch (items[0]) {
        .symbol => |sym| sym,
        else => return .call,
    };

    if (std.mem.eql(u8, head, "quote")) return .quote;
    if (std.mem.eql(u8, head, "if")) return .if_;
    if (std.mem.eql(u8, head, "and")) return .and_;
    if (std.mem.eql(u8, head, "or")) return .or_;
    if (std.mem.eql(u8, head, "do")) return .do;
    if (std.mem.eql(u8, head, "ns")) return .ns;
    if (std.mem.eql(u8, head, "load")) return .load;
    if (std.mem.eql(u8, head, "require")) return .require;
    if (std.mem.eql(u8, head, "with-exec-stub")) return .with_exec_stub;
    if (std.mem.eql(u8, head, "with-pipe-stub")) return .with_pipe_stub;
    if (std.mem.eql(u8, head, "with-exec")) return .with_exec;
    if (std.mem.eql(u8, head, "def!")) return .def;
    if (std.mem.eql(u8, head, "set!")) return .set_bang;
    if (std.mem.eql(u8, head, "deftest")) return .deftest;
    if (std.mem.eql(u8, head, "use-fixtures")) return .use_fixtures;
    if (std.mem.eql(u8, head, "snapshot")) return .snapshot;
    if (std.mem.eql(u8, head, "defmacro!")) return .defmacro;
    if (std.mem.eql(u8, head, "let*")) return .let_;
    if (std.mem.eql(u8, head, "fn*")) return .fn_;
    if (std.mem.eql(u8, head, "macroexpand")) return .macroexpand;
    if (std.mem.eql(u8, head, "run-tests")) return .run_tests;

    return .call;
}

pub fn evalCompiledForms(allocator: std.mem.Allocator, env: *Env, forms: []const Lambda.CompiledExpr) anyerror!Value {
    var last: Value = .nil;
    errdefer last.deinit(allocator);

    for (forms) |form| {
        const next = try evalCompiled(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }

    return last;
}

fn evalCompiled(allocator: std.mem.Allocator, env: *Env, form: Lambda.CompiledExpr) anyerror!Value {
    errors.clearContext();
    return switch (form) {
        .nil => .nil,
        .boolean => |b| .{ .boolean = b },
        .integer => |v| .{ .integer = v },
        .float => |v| .{ .float = v },
        .string => |buf| blk: {
            const owned = try allocator.dupe(u8, buf);
            errors.propagateSpanForClone(allocator, buf, owned);
            break :blk .{ .string = owned };
        },
        .keyword => |buf| blk: {
            const owned = try allocator.dupe(u8, buf);
            errors.propagateSpanForClone(allocator, buf, owned);
            break :blk .{ .keyword = owned };
        },
        .symbol => |name| {
            const bound = try resolveSymbol(allocator, env, name) orelse {
                const pushed = errors.pushTraceFrame(name, name);
                defer if (pushed) errors.popTraceFrame();
                errdefer errors.captureTraceIfEmpty();
                return errors.failUnboundSymbol(name);
            };
            return try bound.clone(allocator);
        },
        .list => |list| try evalCompiledList(allocator, env, &list),
        .vector => |items| .{ .vector = try evalCompiledValues(allocator, env, items) },
        .map => |entries| .{ .map = try evalCompiledEntries(allocator, env, entries) },
        .set => |items| .{ .set = try evalCompiledSetValues(allocator, env, items) },
        .raw => |value_ptr| try eval(allocator, env, value_ptr.*),
    };
}

fn evalCompiledList(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len == 0) return .{ .list = try allocator.alloc(Value, 0) };

    const compiled = listKindSupportsCompiledEval(list.kind);
    if (!compiled) return eval(allocator, env, .{ .list = @constCast(list.items) });

    const head_token = list.head_token;
    const head_label = head_token orelse "<call>";
    const pushed = errors.pushTraceFrame(head_label, head_token);
    defer if (pushed) errors.popTraceFrame();
    errdefer errors.captureTraceIfEmpty();

    return switch (list.kind) {
        .quote => try evalQuote(allocator, list.items),
        .if_ => try evalIfCompiled(allocator, env, list),
        .and_ => try evalAndCompiled(allocator, env, list),
        .or_ => try evalOrCompiled(allocator, env, list),
        .do => try evalDoCompiled(allocator, env, list),
        .def => try evalDefCompiled(allocator, env, list),
        .set_bang => try evalSetBangCompiled(allocator, env, list),
        .let_ => try evalLetCompiled(allocator, env, list),
        .with_exec => try evalWithExecCompiled(allocator, env, list),
        .with_exec_stub => try evalWithExecStubCompiled(allocator, env, list),
        .with_pipe_stub => try evalWithPipeStubCompiled(allocator, env, list),
        .call => try evalCallCompiled(allocator, env, list),
        else => unreachable,
    };
}

fn evalIfCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len < 3 or list.items.len > 4) return errors.failExpectedArity("if", 2, 3, list.items.len - 1);

    const cond_truthy: ?bool = switch (list.compiled_items[1]) {
        .nil => false,
        .boolean => |b| b,
        .integer, .float, .string, .keyword => true,
        else => null,
    };
    if (cond_truthy) |truthy| {
        if (truthy) return evalCompiled(allocator, env, list.compiled_items[2]);
        if (list.items.len == 4) return evalCompiled(allocator, env, list.compiled_items[3]);
        return .nil;
    }

    var cond = try evalCompiled(allocator, env, list.compiled_items[1]);
    defer cond.deinit(allocator);

    if (isTruthy(cond)) return evalCompiled(allocator, env, list.compiled_items[2]);
    if (list.items.len == 4) return evalCompiled(allocator, env, list.compiled_items[3]);
    return .nil;
}

fn evalAndCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    var result: Value = .{ .boolean = true };
    errdefer result.deinit(allocator);
    if (list.items.len == 1) return result;

    for (list.compiled_items[1..]) |form| {
        const next = try evalCompiled(allocator, env, form);
        if (!isTruthy(next)) {
            result.deinit(allocator);
            return next;
        }
        result.deinit(allocator);
        result = next;
    }

    return result;
}

fn evalOrCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    var result: Value = .nil;
    errdefer result.deinit(allocator);
    if (list.items.len == 1) return result;

    for (list.compiled_items[1..]) |form| {
        const next = try evalCompiled(allocator, env, form);
        if (isTruthy(next)) {
            result.deinit(allocator);
            return next;
        }
        result.deinit(allocator);
        result = next;
    }

    return result;
}

fn evalDoCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    return evalCompiledForms(allocator, env, list.compiled_items[1..]);
}

fn evalDefCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len != 3) return errors.failExpectedArity("def!", 2, 2, list.items.len - 1);

    const name = switch (list.items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    const name_buf = try qualifiedNameAlloc(allocator, env, name);
    defer if (name_buf) |buf| allocator.free(buf);
    const qualified_name = name_buf orelse name;

    var value = try evalCompiled(allocator, env, list.compiled_items[2]);
    errdefer value.deinit(allocator);
    try env.set(qualified_name, value);
    return value;
}

fn evalSetBangCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len != 3) return errors.failExpectedArity("set!", 2, 2, list.items.len - 1);

    const name = switch (list.items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    var target = try resolveSetBangTarget(allocator, env, name) orelse return errors.failUnboundSymbol(name);
    defer target.deinit(allocator);

    var value = try evalCompiled(allocator, env, list.compiled_items[2]);
    errdefer value.deinit(allocator);
    try target.env.set(target.name, value);
    return value;
}

fn evalLetCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len < 3) return errors.failExpectedArity("let*", 2, null, list.items.len - 1);

    const bindings_raw = switch (list.items[1]) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };
    if (bindings_raw.len % 2 != 0) return error.ExpectedEvenBindings;

    const bindings_compiled = switch (list.compiled_items[1]) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };

    var current = try Env.create(allocator, env);
    defer current.deinit();

    var i: usize = 0;
    while (i < bindings_raw.len) : (i += 2) {
        const name = switch (bindings_raw[i]) {
            .symbol => |sym| sym,
            else => return error.ExpectedSymbol,
        };

        var value = try evalCompiled(allocator, current, bindings_compiled[i + 1]);
        defer value.deinit(allocator);

        const next = try Env.create(allocator, current);
        errdefer next.deinit();
        try next.set(name, value);

        const prev = current;
        current = next;
        prev.deinit();
    }

    return evalCompiledForms(allocator, current, list.compiled_items[2..]);
}

fn evalWithExecCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len < 3) return errors.failExpectedArity("with-exec", 2, null, list.items.len - 1);

    var opts_value = try evalCompiled(allocator, env, list.compiled_items[1]);
    defer opts_value.deinit(allocator);

    const opts_entries = switch (opts_value) {
        .map => |entries| entries,
        .nil => &[_]MapEntry{},
        else => return error.ExpectedMap,
    };

    const prev = active_exec_context;
    var ctx: ExecContext = .{ .prev = prev };
    try applyWithExecOpts(&ctx, opts_entries);

    active_exec_context = &ctx;
    defer active_exec_context = prev;

    return evalCompiledForms(allocator, env, list.compiled_items[2..]);
}

fn evalWithExecStubCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len < 3) return errors.failExpectedArity("with-exec-stub", 2, null, list.items.len - 1);

    var stubs_value = try evalCompiled(allocator, env, list.compiled_items[1]);
    defer stubs_value.deinit(allocator);

    const prev_stub = active_exec_stub;
    active_exec_stub = switch (stubs_value) {
        .map => |entries| entries,
        .nil => null,
        else => return error.ExpectedMap,
    };
    defer active_exec_stub = prev_stub;

    return evalCompiledForms(allocator, env, list.compiled_items[2..]);
}

fn evalWithPipeStubCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    if (list.items.len < 3) return errors.failExpectedArity("with-pipe-stub", 2, null, list.items.len - 1);

    var stubs_value = try evalCompiled(allocator, env, list.compiled_items[1]);
    defer stubs_value.deinit(allocator);

    const prev_stub = active_pipe_stub;
    active_pipe_stub = switch (stubs_value) {
        .map => |entries| entries,
        .nil => null,
        else => return error.ExpectedMap,
    };
    defer active_pipe_stub = prev_stub;

    return evalCompiledForms(allocator, env, list.compiled_items[2..]);
}

fn isCompiledNumberLiteral(expr: Lambda.CompiledExpr) bool {
    return switch (expr) {
        .integer, .float => true,
        else => false,
    };
}

fn compiledNumberLiteralToValue(expr: Lambda.CompiledExpr) Value {
    return switch (expr) {
        .integer => |v| .{ .integer = v },
        .float => |v| .{ .float = v },
        else => unreachable,
    };
}

fn compiledArgsAreAllNumberLiterals(args: []const Lambda.CompiledExpr) bool {
    for (args) |arg| if (!isCompiledNumberLiteral(arg)) return false;
    return true;
}

fn isCompiledNonOwningLiteral(expr: Lambda.CompiledExpr) bool {
    return switch (expr) {
        .nil, .boolean, .integer, .float => true,
        else => false,
    };
}

fn compiledNonOwningLiteralToValue(expr: Lambda.CompiledExpr) Value {
    return switch (expr) {
        .nil => .nil,
        .boolean => |b| .{ .boolean = b },
        .integer => |v| .{ .integer = v },
        .float => |v| .{ .float = v },
        else => unreachable,
    };
}

fn compiledArgsAreAllNonOwningLiterals(args: []const Lambda.CompiledExpr) bool {
    for (args) |arg| if (!isCompiledNonOwningLiteral(arg)) return false;
    return true;
}

fn evalCallCompiled(allocator: std.mem.Allocator, env: *Env, list: *const Lambda.CompiledList) anyerror!Value {
    var op = try evalCompiled(allocator, env, list.compiled_items[0]);
    defer op.deinit(allocator);

    switch (op) {
        .macro => |func| {
            var expanded = try callLambda(allocator, null, func, list.items[1..]);
            defer expanded.deinit(allocator);
            return eval(allocator, env, expanded);
        },
        else => {},
    }

    const compiled_args = list.compiled_items[1..];
    const stack_args_max: usize = 8;

    if (compiled_args.len <= stack_args_max) {
        switch (op) {
            .builtin => |func| {
                if ((func == builtinAdd or func == builtinSub or func == builtinMul or func == builtinDiv) and
                    compiledArgsAreAllNumberLiterals(compiled_args))
                {
                    var stack_args: [stack_args_max]Value = undefined;
                    for (compiled_args, 0..) |arg, i| stack_args[i] = compiledNumberLiteralToValue(arg);
                    return try func(allocator, stack_args[0..compiled_args.len]);
                }

                if (func == builtinEql and compiledArgsAreAllNonOwningLiterals(compiled_args)) {
                    var stack_args: [stack_args_max]Value = undefined;
                    for (compiled_args, 0..) |arg, i| stack_args[i] = compiledNonOwningLiteralToValue(arg);
                    return try func(allocator, stack_args[0..compiled_args.len]);
                }
            },
            else => {},
        }

        var stack_args: [stack_args_max]Value = undefined;
        var stack_args_len: usize = 0;

        {
            errdefer {
                for (stack_args[0..stack_args_len]) |*arg| arg.deinit(allocator);
            }

            for (compiled_args) |arg| {
                stack_args[stack_args_len] = try evalCompiled(allocator, env, arg);
                stack_args_len += 1;
            }
        }

        const args = stack_args[0..stack_args_len];
        defer {
            for (args) |*arg| arg.deinit(allocator);
        }

        return switch (op) {
            .builtin => |func| try func(allocator, args),
            .lambda => |func| try callLambda(allocator, null, func, args),
            else => error.NotCallable,
        };
    }

    switch (op) {
        .builtin => |func| {
            if ((func == builtinAdd or func == builtinSub or func == builtinMul or func == builtinDiv) and
                compiledArgsAreAllNumberLiterals(compiled_args))
            {
                const args = try allocator.alloc(Value, compiled_args.len);
                defer allocator.free(args);
                for (compiled_args, 0..) |arg, i| args[i] = compiledNumberLiteralToValue(arg);
                return try func(allocator, args);
            }

            if (func == builtinEql and compiledArgsAreAllNonOwningLiterals(compiled_args)) {
                const args = try allocator.alloc(Value, compiled_args.len);
                defer allocator.free(args);
                for (compiled_args, 0..) |arg, i| args[i] = compiledNonOwningLiteralToValue(arg);
                return try func(allocator, args);
            }
        },
        else => {},
    }

    const args = try evalCompiledValues(allocator, env, compiled_args);
    defer deinitValues(allocator, args);

    return switch (op) {
        .builtin => |func| try func(allocator, args),
        .lambda => |func| try callLambda(allocator, null, func, args),
        else => error.NotCallable,
    };
}

fn evalCompiledValues(allocator: std.mem.Allocator, env: *Env, items: []const Lambda.CompiledExpr) anyerror![]Value {
    const out = try allocator.alloc(Value, items.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*item| item.deinit(allocator);
        allocator.free(out);
    }

    for (items) |item| {
        out[i] = try evalCompiled(allocator, env, item);
        i += 1;
    }

    return out;
}

fn evalCompiledSetValues(allocator: std.mem.Allocator, env: *Env, items: []const Lambda.CompiledExpr) anyerror![]Value {
    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    for (items) |item| {
        var evaluated = try evalCompiled(allocator, env, item);
        errdefer evaluated.deinit(allocator);

        if (sliceContainsValue(out.items, evaluated)) {
            evaluated.deinit(allocator);
            continue;
        }

        try out.append(evaluated);
    }

    insertionSortValuesCanonical(out.items);
    return out.toOwnedSlice();
}

fn evalCompiledEntries(allocator: std.mem.Allocator, env: *Env, entries: []const Lambda.CompiledMapEntry) anyerror![]MapEntry {
    var out = std.array_list.Managed(MapEntry).init(allocator);
    errdefer {
        for (out.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        out.deinit();
    }

    for (entries) |entry| {
        var key = try evalCompiled(allocator, env, entry.key);
        errdefer key.deinit(allocator);

        var value = try evalCompiled(allocator, env, entry.value);
        errdefer value.deinit(allocator);

        if (findEntryIndex(out.items, key)) |idx| {
            out.items[idx].value.deinit(allocator);
            out.items[idx].value = value;

            key.deinit(allocator);
        } else {
            try out.append(.{ .key = key, .value = value });
        }
    }

    insertionSortMapEntriesCanonical(out.items);
    return out.toOwnedSlice();
}

fn envRetainOpaque(ptr: *anyopaque) void {
    const env: *Env = @ptrCast(@alignCast(ptr));
    env.retain();
}

fn envReleaseOpaque(ptr: *anyopaque) void {
    const env: *Env = @ptrCast(@alignCast(ptr));
    env.release();
}

fn evalFn(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return errors.failExpectedArity("fn*", 2, null, items.len - 1);

    const param_vec = switch (items[1]) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };

    const params = try allocator.alloc([]const u8, param_vec.len);
    defer allocator.free(params);

    for (param_vec, 0..) |param, i| {
        params[i] = switch (param) {
            .symbol => |sym| sym,
            else => return error.ExpectedSymbol,
        };
    }

    const captured_env: *anyopaque = @ptrCast(env);
    const lambda = try Lambda.create(allocator, captured_env, envRetainOpaque, envReleaseOpaque, params, items[2..]);
    errdefer lambda.release();
    return .{ .lambda = lambda };
}

pub fn callLambda(allocator: std.mem.Allocator, callee_name: ?[]const u8, func: *Lambda, args: []const Value) anyerror!Value {
    if (args.len != func.params.len) return errors.failExpectedArity(callee_name, func.params.len, func.params.len, args.len);

    const captured_env: *Env = @ptrCast(@alignCast(func.env_ptr));
    const call_env = try Env.create(allocator, captured_env);
    defer call_env.deinit();

    for (func.params, args) |name, arg| {
        try call_env.set(name, arg);
    }

    if (func.compiled == null) {
        const after_calls = active_tiered_compile_after_calls;
        if (after_calls > 0) {
            func.call_count += 1;
            if (func.call_count <= after_calls) {
                return evalForms(allocator, call_env, func.body);
            }
        }
        try compileLambdaBody(func);
    }

    if (func.compiled) |compiled| return evalCompiledForms(allocator, call_env, compiled.body);
    return evalForms(allocator, call_env, func.body);
}

fn evalValues(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror![]Value {
    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    for (items) |item| {
        var evaluated = try eval(allocator, env, item);
        errdefer evaluated.deinit(allocator);
        try out.append(evaluated);
    }

    return out.toOwnedSlice();
}

fn evalSetValues(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror![]Value {
    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    for (items) |item| {
        var evaluated = try eval(allocator, env, item);
        errdefer evaluated.deinit(allocator);

        if (sliceContainsValue(out.items, evaluated)) {
            evaluated.deinit(allocator);
            continue;
        }

        try out.append(evaluated);
    }

    insertionSortValuesCanonical(out.items);
    return out.toOwnedSlice();
}

fn evalEntries(allocator: std.mem.Allocator, env: *Env, entries: []const MapEntry) anyerror![]MapEntry {
    var out = std.array_list.Managed(MapEntry).init(allocator);
    errdefer {
        for (out.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        out.deinit();
    }

    for (entries) |entry| {
        var key = try eval(allocator, env, entry.key);
        errdefer key.deinit(allocator);

        var value = try eval(allocator, env, entry.value);
        errdefer value.deinit(allocator);

        if (findEntryIndex(out.items, key)) |idx| {
            out.items[idx].value.deinit(allocator);
            out.items[idx].value = value;

            key.deinit(allocator);
        } else {
            try out.append(.{ .key = key, .value = value });
        }
    }

    insertionSortMapEntriesCanonical(out.items);
    return out.toOwnedSlice();
}

fn deinitValues(allocator: std.mem.Allocator, values: []Value) void {
    for (values) |*value| value.deinit(allocator);
    allocator.free(values);
}

fn isTruthy(value: Value) bool {
    return switch (value) {
        .nil => false,
        .boolean => |b| b,
        else => true,
    };
}

fn isSymbol(value: Value, name: []const u8) bool {
    return switch (value) {
        .symbol => |sym| std.mem.eql(u8, sym, name),
        else => false,
    };
}

fn currentNamespace(env: *Env) ?[]const u8 {
    const root = rootEnv(env);
    const value = root.get(namespace_binding_name) orelse return null;
    return switch (value) {
        .nil => null,
        .string => |s| s,
        .symbol => |s| s,
        else => null,
    };
}

fn currentLoadDir(root: *Env) ?[]const u8 {
    const value = root.get(load_dir_binding_name) orelse return null;
    return switch (value) {
        .nil => null,
        .string => |s| s,
        else => null,
    };
}

fn qualifiedNameAlloc(allocator: std.mem.Allocator, env: *Env, name: []const u8) anyerror!?[]u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
    const ns = currentNamespace(env) orelse return null;
    return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ ns, name });
}

fn valueNameBytes(value: Value) ?[]const u8 {
    return switch (value) {
        .string => |s| s,
        .symbol => |s| s,
        else => null,
    };
}

fn mapLastValueForName(entries: []const MapEntry, key: []const u8) ?Value {
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const entry_key = valueNameBytes(entries[i].key) orelse continue;
        if (std.mem.eql(u8, entry_key, key)) return entries[i].value;
    }
    return null;
}

fn mapLastMapForName(entries: []const MapEntry, key: []const u8) ?[]const MapEntry {
    const value = mapLastValueForName(entries, key) orelse return null;
    return switch (value) {
        .map => |map_entries| map_entries,
        else => null,
    };
}

fn mapLastNameForName(entries: []const MapEntry, key: []const u8) ?[]const u8 {
    const value = mapLastValueForName(entries, key) orelse return null;
    return valueNameBytes(value);
}

fn namespaceAliasTarget(root: *Env, from_ns: []const u8, alias: []const u8) ?[]const u8 {
    const aliases_value = root.get(namespace_aliases_binding_name) orelse return null;
    const aliases_entries = switch (aliases_value) {
        .map => |entries| entries,
        else => return null,
    };

    const ns_aliases_entries = mapLastMapForName(aliases_entries, from_ns) orelse return null;
    return mapLastNameForName(ns_aliases_entries, alias);
}

fn aliasedQualifiedNameAlloc(allocator: std.mem.Allocator, env: *Env, name: []const u8) anyerror!?[]u8 {
    const slash_idx = std.mem.indexOfScalar(u8, name, '/') orelse return null;
    const alias = name[0..slash_idx];
    const member = name[slash_idx + 1 ..];
    if (alias.len == 0 or member.len == 0) return null;

    const from_ns = currentNamespace(env) orelse "";
    const root = rootEnv(env);
    const target_ns = namespaceAliasTarget(root, from_ns, alias) orelse return null;
    return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ target_ns, member });
}

const SetBangTarget = struct {
    env: *Env,
    name: []const u8,
    owned_name: ?[]u8 = null,

    fn deinit(self: *SetBangTarget, allocator: std.mem.Allocator) void {
        if (self.owned_name) |buf| allocator.free(buf);
        self.* = undefined;
    }
};

fn envContainingBinding(env: *Env, name: []const u8) ?*Env {
    var current: ?*Env = env;
    while (current) |scope| {
        if (scope.bindings.getEntry(name) != null) return scope;
        current = scope.parent;
    }
    return null;
}

fn resolveSetBangTarget(allocator: std.mem.Allocator, env: *Env, name: []const u8) anyerror!?SetBangTarget {
    if (envContainingBinding(env, name)) |target_env| {
        return .{ .env = target_env, .name = name };
    }

    if (try aliasedQualifiedNameAlloc(allocator, env, name)) |aliased| {
        if (envContainingBinding(env, aliased)) |target_env| {
            return .{ .env = target_env, .name = aliased, .owned_name = aliased };
        }
        allocator.free(aliased);
    }

    if (try qualifiedNameAlloc(allocator, env, name)) |qualified| {
        if (envContainingBinding(env, qualified)) |target_env| {
            return .{ .env = target_env, .name = qualified, .owned_name = qualified };
        }
        allocator.free(qualified);
    }

    return null;
}

fn resolveSymbol(allocator: std.mem.Allocator, env: *Env, name: []const u8) anyerror!?Value {
    if (env.get(name)) |bound| return bound;

    if (try aliasedQualifiedNameAlloc(allocator, env, name)) |aliased| {
        defer allocator.free(aliased);
        if (env.get(aliased)) |bound| return bound;
    }

    if (try qualifiedNameAlloc(allocator, env, name)) |qualified| {
        defer allocator.free(qualified);
        if (env.get(qualified)) |bound| return bound;
    }

    if (std.mem.indexOfScalar(u8, name, '/') == null) {
        if (resolvePreludeSymbol(env, name)) |bound| return bound;
    }

    return null;
}

fn resolvePreludeSymbol(env: *Env, name: []const u8) ?Value {
    const qualified = if (std.mem.eql(u8, name, "inc"))
        "zsh_lisp.core/inc"
    else if (std.mem.eql(u8, name, "dec"))
        "zsh_lisp.core/dec"
    else if (std.mem.eql(u8, name, "not"))
        "zsh_lisp.core/not"
    else if (std.mem.eql(u8, name, "exec-parallel"))
        "zsh_lisp.core/exec-parallel"
    else
        return null;

    return env.get(qualified);
}

fn restoreNamespaceAfterLoad(
    allocator: std.mem.Allocator,
    root: *Env,
    had_prev_ns: bool,
    prev_ns: *Value,
) anyerror!void {
    _ = allocator;
    if (had_prev_ns) {
        try root.setOwned(namespace_binding_name, prev_ns.*);
        prev_ns.* = .nil;
        return;
    }

    if (root.get(namespace_binding_name) != null) {
        try root.setOwned(namespace_binding_name, .nil);
    }
}

fn restoreNamespaceAfterLoadBestEffort(
    allocator: std.mem.Allocator,
    root: *Env,
    had_prev_ns: bool,
    prev_ns: Value,
) void {
    if (had_prev_ns) {
        var restored = prev_ns.clone(allocator) catch return;
        root.setOwned(namespace_binding_name, restored) catch {
            restored.deinit(allocator);
        };
        return;
    }

    if (root.get(namespace_binding_name) != null) {
        root.setOwned(namespace_binding_name, .nil) catch {};
    }
}

fn restoreLoadDirAfterLoad(
    allocator: std.mem.Allocator,
    root: *Env,
    had_prev_load_dir: bool,
    prev_load_dir: *Value,
) anyerror!void {
    _ = allocator;
    if (had_prev_load_dir) {
        try root.setOwned(load_dir_binding_name, prev_load_dir.*);
        prev_load_dir.* = .nil;
        return;
    }

    if (root.get(load_dir_binding_name) != null) {
        try root.setOwned(load_dir_binding_name, .nil);
    }
}

fn restoreLoadDirAfterLoadBestEffort(
    allocator: std.mem.Allocator,
    root: *Env,
    had_prev_load_dir: bool,
    prev_load_dir: Value,
) void {
    if (had_prev_load_dir) {
        var restored = prev_load_dir.clone(allocator) catch return;
        root.setOwned(load_dir_binding_name, restored) catch {
            restored.deinit(allocator);
        };
        return;
    }

    if (root.get(load_dir_binding_name) != null) {
        root.setOwned(load_dir_binding_name, .nil) catch {};
    }
}

fn restoreRequireLoadingSetAfterLoad(
    allocator: std.mem.Allocator,
    root: *Env,
    had_prev_require_loading_set: bool,
    prev_require_loading_set: *Value,
) anyerror!void {
    _ = allocator;
    if (had_prev_require_loading_set) {
        try root.setOwned(require_loading_set_binding_name, prev_require_loading_set.*);
        prev_require_loading_set.* = .nil;
        return;
    }

    if (root.get(require_loading_set_binding_name) != null) {
        try root.setOwned(require_loading_set_binding_name, .nil);
    }
}

fn setLoadDirOwned(allocator: std.mem.Allocator, root: *Env, dir: []const u8) anyerror!void {
    const owned = try allocator.dupe(u8, dir);
    errdefer allocator.free(owned);
    try root.setOwned(load_dir_binding_name, .{ .string = owned });
}

fn realpathAllocOrNull(allocator: std.mem.Allocator, path: []const u8) anyerror!?[]u8 {
    const out = std.fs.cwd().realpathAlloc(allocator, path) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return null,
        else => return err,
    };
    return out;
}

fn resolveDepsPathAlloc(allocator: std.mem.Allocator, start_dir: []const u8, path: []const u8) anyerror!?[]u8 {
    var current_dir = start_dir;
    while (true) {
        const candidate = try std.fs.path.join(allocator, &[_][]const u8{ current_dir, ".zsh-lisp", "deps", path });
        defer allocator.free(candidate);

        if (try realpathAllocOrNull(allocator, candidate)) |resolved| return resolved;

        const parent_dir = std.fs.path.dirname(current_dir) orelse break;
        if (std.mem.eql(u8, parent_dir, current_dir)) break;
        current_dir = parent_dir;
    }

    return null;
}

fn resolveLoadPathFromEnvAlloc(allocator: std.mem.Allocator, path: []const u8) anyerror!?[]u8 {
    const load_path = std.process.getEnvVarOwned(allocator, "ZSH_LISP_PATH") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EnvironmentVariableNotFound => return null,
        else => return null,
    };
    defer allocator.free(load_path);

    const delimiter: u8 = if (builtin_mod.os.tag == .windows) ';' else ':';
    var it = std.mem.splitScalar(u8, load_path, delimiter);
    while (it.next()) |segment| {
        const trimmed = std.mem.trim(u8, segment, " \t\r\n");
        if (trimmed.len == 0) continue;

        const joined = try std.fs.path.join(allocator, &[_][]const u8{ trimmed, path });
        defer allocator.free(joined);

        if (try realpathAllocOrNull(allocator, joined)) |resolved| return resolved;
    }

    return null;
}

fn resolveLoadPathAlloc(allocator: std.mem.Allocator, root: *Env, path: []const u8) anyerror![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        return std.fs.cwd().realpathAlloc(allocator, path);
    }

    const base_dir = currentLoadDir(root);
    if (base_dir) |dir| {
        const joined = try std.fs.path.join(allocator, &[_][]const u8{ dir, path });
        defer allocator.free(joined);
        if (try realpathAllocOrNull(allocator, joined)) |resolved| return resolved;
        if (try resolveDepsPathAlloc(allocator, dir, path)) |resolved| return resolved;
        if (try resolveLoadPathFromEnvAlloc(allocator, path)) |resolved| return resolved;
        return std.fs.cwd().realpathAlloc(allocator, joined);
    }

    if (try realpathAllocOrNull(allocator, path)) |resolved| return resolved;

    const cwd_abs = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);
    if (try resolveDepsPathAlloc(allocator, cwd_abs, path)) |resolved| return resolved;
    if (try resolveLoadPathFromEnvAlloc(allocator, path)) |resolved| return resolved;

    return std.fs.cwd().realpathAlloc(allocator, path);
}

fn isAlreadyRequired(root: *Env, resolved_path: []const u8) bool {
    const value = root.get(require_set_binding_name) orelse return false;
    const items = switch (value) {
        .set => |set_items| set_items,
        else => return false,
    };

    for (items) |item| {
        const s = switch (item) {
            .string => |str| str,
            else => continue,
        };
        if (std.mem.eql(u8, s, resolved_path)) return true;
    }
    return false;
}

fn isAlreadyRequiring(root: *Env, resolved_path: []const u8) bool {
    const value = root.get(require_loading_set_binding_name) orelse return false;
    const items = switch (value) {
        .set => |set_items| set_items,
        else => return false,
    };

    for (items) |item| {
        const s = switch (item) {
            .string => |str| str,
            else => continue,
        };
        if (std.mem.eql(u8, s, resolved_path)) return true;
    }
    return false;
}

fn appendStringToSetValueAlloc(allocator: std.mem.Allocator, prev: ?Value, item: []const u8) anyerror!Value {
    const prev_items: []const Value = if (prev) |v| switch (v) {
        .set => |set_items| set_items,
        else => &[_]Value{},
    } else &[_]Value{};

    const out = try allocator.alloc(Value, prev_items.len + 1);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*v| v.deinit(allocator);
        allocator.free(out);
    }

    for (prev_items) |v| {
        out[i] = try v.clone(allocator);
        i += 1;
    }
    out[i] = .{ .string = try allocator.dupe(u8, item) };
    i += 1;

    return .{ .set = out };
}

fn deinitMapEntries(allocator: std.mem.Allocator, entries: []MapEntry) void {
    for (entries) |*entry| {
        entry.key.deinit(allocator);
        entry.value.deinit(allocator);
    }
}

fn lastEntryIndexForName(entries: []const MapEntry, key: []const u8) ?usize {
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const entry_key = valueNameBytes(entries[i].key) orelse continue;
        if (std.mem.eql(u8, entry_key, key)) return i;
    }
    return null;
}

fn setNamespaceAlias(
    allocator: std.mem.Allocator,
    root: *Env,
    from_ns: []const u8,
    alias: []const u8,
    target_ns: []const u8,
) anyerror!void {
    const aliases_value = root.get(namespace_aliases_binding_name);
    const prev_outer_entries: []const MapEntry = if (aliases_value) |v| switch (v) {
        .map => |entries| entries,
        else => &[_]MapEntry{},
    } else &[_]MapEntry{};

    const prev_inner_entries: []const MapEntry = mapLastMapForName(prev_outer_entries, from_ns) orelse &[_]MapEntry{};

    const inner_match_idx = lastEntryIndexForName(prev_inner_entries, alias);
    const inner_len = prev_inner_entries.len + @as(usize, if (inner_match_idx == null) 1 else 0);

    const inner_entries = try allocator.alloc(MapEntry, inner_len);
    var inner_i: usize = 0;
    errdefer {
        deinitMapEntries(allocator, inner_entries[0..inner_i]);
        allocator.free(inner_entries);
    }

    for (prev_inner_entries, 0..) |entry, idx| {
        var key = try entry.key.clone(allocator);
        errdefer key.deinit(allocator);

        const value = if (inner_match_idx != null and idx == inner_match_idx.?)
            Value{ .string = try allocator.dupe(u8, target_ns) }
        else
            try entry.value.clone(allocator);

        inner_entries[inner_i] = .{ .key = key, .value = value };
        inner_i += 1;
    }

    if (inner_match_idx == null) {
        inner_entries[inner_i] = .{
            .key = .{ .string = try allocator.dupe(u8, alias) },
            .value = .{ .string = try allocator.dupe(u8, target_ns) },
        };
        inner_i += 1;
    }

    std.debug.assert(inner_i == inner_entries.len);
    var new_inner_value: Value = .{ .map = inner_entries };
    errdefer new_inner_value.deinit(allocator);

    const outer_match_idx = lastEntryIndexForName(prev_outer_entries, from_ns);
    const outer_len = prev_outer_entries.len + @as(usize, if (outer_match_idx == null) 1 else 0);

    const outer_entries = try allocator.alloc(MapEntry, outer_len);
    var outer_i: usize = 0;
    errdefer {
        deinitMapEntries(allocator, outer_entries[0..outer_i]);
        allocator.free(outer_entries);
        if (new_inner_value != .nil) new_inner_value.deinit(allocator);
    }

    for (prev_outer_entries, 0..) |entry, idx| {
        var key = try entry.key.clone(allocator);
        errdefer key.deinit(allocator);

        const value = if (outer_match_idx != null and idx == outer_match_idx.?) blk: {
            const moved = new_inner_value;
            new_inner_value = .nil;
            break :blk moved;
        } else try entry.value.clone(allocator);

        outer_entries[outer_i] = .{ .key = key, .value = value };
        outer_i += 1;
    }

    if (outer_match_idx == null) {
        outer_entries[outer_i] = .{
            .key = .{ .string = try allocator.dupe(u8, from_ns) },
            .value = new_inner_value,
        };
        new_inner_value = .nil;
        outer_i += 1;
    }

    std.debug.assert(outer_i == outer_entries.len);
    std.debug.assert(new_inner_value == .nil);

    var new_outer_value: Value = .{ .map = outer_entries };
    errdefer new_outer_value.deinit(allocator);

    try root.setOwned(namespace_aliases_binding_name, new_outer_value);
    new_outer_value = .nil;
}

fn sliceContainsValue(haystack: []const Value, needle: Value) bool {
    for (haystack) |item| {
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

fn orderBool(a: bool, b: bool) std.math.Order {
    if (a == b) return .eq;
    return if (!a) .lt else .gt;
}

fn orderI64(a: i64, b: i64) std.math.Order {
    if (a < b) return .lt;
    if (a > b) return .gt;
    return .eq;
}

fn orderU64(a: u64, b: u64) std.math.Order {
    if (a < b) return .lt;
    if (a > b) return .gt;
    return .eq;
}

fn orderUsize(a: usize, b: usize) std.math.Order {
    if (a < b) return .lt;
    if (a > b) return .gt;
    return .eq;
}

fn canonicalFloatOrder(a: f64, b: f64) std.math.Order {
    const a_is_nan = std.math.isNan(a);
    const b_is_nan = std.math.isNan(b);
    if (a_is_nan and b_is_nan) return orderU64(@bitCast(a), @bitCast(b));
    if (a_is_nan) return .gt;
    if (b_is_nan) return .lt;

    if (a < b) return .lt;
    if (a > b) return .gt;

    return orderU64(@bitCast(a), @bitCast(b));
}

fn canonicalValueOrder(a: Value, b: Value) std.math.Order {
    const tag_a = std.meta.activeTag(a);
    const tag_b = std.meta.activeTag(b);
    if (tag_a != tag_b) return orderU64(@as(u64, @intFromEnum(tag_a)), @as(u64, @intFromEnum(tag_b)));

    return switch (a) {
        .nil => .eq,
        .boolean => |av| orderBool(av, b.boolean),
        .integer => |av| orderI64(av, b.integer),
        .float => |av| canonicalFloatOrder(av, b.float),
        .string => |av| std.mem.order(u8, av, b.string),
        .symbol => |av| std.mem.order(u8, av, b.symbol),
        .keyword => |av| std.mem.order(u8, av, b.keyword),
        .list => |av| canonicalValueSliceOrder(av, b.list),
        .vector => |av| canonicalValueSliceOrder(av, b.vector),
        .map => |av| canonicalMapEntriesOrder(av, b.map),
        .set => |av| canonicalValueSliceOrder(av, b.set),
        .builtin, .lambda, .macro, .atom => .eq,
    };
}

fn canonicalValueLessThan(a: Value, b: Value) bool {
    return canonicalValueOrder(a, b) == .lt;
}

fn canonicalValueSliceOrder(a: []const Value, b: []const Value) std.math.Order {
    const min_len = @min(a.len, b.len);
    for (0..min_len) |idx| {
        const ord = canonicalValueOrder(a[idx], b[idx]);
        if (ord != .eq) return ord;
    }
    return orderUsize(a.len, b.len);
}

fn canonicalMapEntriesOrder(a: []const MapEntry, b: []const MapEntry) std.math.Order {
    const len_ord = orderUsize(a.len, b.len);
    if (len_ord != .eq) return len_ord;

    for (a, b) |av, bv| {
        const key_ord = canonicalValueOrder(av.key, bv.key);
        if (key_ord != .eq) return key_ord;

        const value_ord = canonicalValueOrder(av.value, bv.value);
        if (value_ord != .eq) return value_ord;
    }

    return .eq;
}

fn canonicalMapEntryLessThan(a: MapEntry, b: MapEntry) bool {
    return canonicalValueLessThan(a.key, b.key);
}

fn insertionSortValuesCanonical(items: []Value) void {
    var i: usize = 1;
    while (i < items.len) : (i += 1) {
        var j = i;
        while (j > 0 and canonicalValueLessThan(items[j], items[j - 1])) : (j -= 1) {
            const tmp = items[j - 1];
            items[j - 1] = items[j];
            items[j] = tmp;
        }
    }
}

fn insertionSortMapEntriesCanonical(entries: []MapEntry) void {
    var i: usize = 1;
    while (i < entries.len) : (i += 1) {
        var j = i;
        while (j > 0 and canonicalMapEntryLessThan(entries[j], entries[j - 1])) : (j -= 1) {
            const tmp = entries[j - 1];
            entries[j - 1] = entries[j];
            entries[j] = tmp;
        }
    }
}

fn isSpecialFormHead(value: Value) bool {
    return isSymbol(value, "quote") or
        isSymbol(value, "if") or
        isSymbol(value, "and") or
        isSymbol(value, "or") or
        isSymbol(value, "do") or
        isSymbol(value, "ns") or
        isSymbol(value, "load") or
        isSymbol(value, "require") or
        isSymbol(value, "with-exec-stub") or
        isSymbol(value, "with-pipe-stub") or
        isSymbol(value, "with-exec") or
        isSymbol(value, "def!") or
        isSymbol(value, "set!") or
        isSymbol(value, "deftest") or
        isSymbol(value, "use-fixtures") or
        isSymbol(value, "snapshot") or
        isSymbol(value, "defmacro!") or
        isSymbol(value, "let*") or
        isSymbol(value, "fn*") or
        isSymbol(value, "macroexpand") or
        isSymbol(value, "run-tests");
}

fn snapshotValueSupported(value: Value) bool {
    return switch (value) {
        .builtin, .lambda, .macro, .atom => false,
        .nil, .boolean, .integer, .float, .string, .symbol, .keyword => true,
        .list => |items| blk: {
            for (items) |item| {
                if (!snapshotValueSupported(item)) break :blk false;
            }
            break :blk true;
        },
        .vector => |items| blk: {
            for (items) |item| {
                if (!snapshotValueSupported(item)) break :blk false;
            }
            break :blk true;
        },
        .set => |items| blk: {
            for (items) |item| {
                if (!snapshotValueSupported(item)) break :blk false;
            }
            break :blk true;
        },
        .map => |entries| blk: {
            for (entries) |entry| {
                if (!snapshotValueSupported(entry.key)) break :blk false;
                if (!snapshotValueSupported(entry.value)) break :blk false;
            }
            break :blk true;
        },
    };
}

fn snapshotMapUpsertAlloc(
    allocator: std.mem.Allocator,
    prev_entries: []const MapEntry,
    key: Value,
    value: Value,
) anyerror!Value {
    const existing_idx = findEntryIndex(prev_entries, key);
    const out_len: usize = if (existing_idx != null) prev_entries.len else prev_entries.len + 1;

    const out = try allocator.alloc(MapEntry, out_len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(out);
    }

    for (prev_entries, 0..) |entry, idx| {
        if (existing_idx != null and idx == existing_idx.?) {
            out[i] = .{
                .key = try key.clone(allocator),
                .value = try value.clone(allocator),
            };
        } else {
            out[i] = .{
                .key = try entry.key.clone(allocator),
                .value = try entry.value.clone(allocator),
            };
        }
        i += 1;
    }

    if (existing_idx == null) {
        out[i] = .{
            .key = try key.clone(allocator),
            .value = try value.clone(allocator),
        };
        i += 1;
    }

    return .{ .map = out };
}

fn loadSnapshotMapAlloc(allocator: std.mem.Allocator, path: []const u8) anyerror!Value {
    const source = std.fs.cwd().readFileAlloc(allocator, path, max_load_bytes) catch |err| switch (err) {
        error.FileNotFound => return .{ .map = try allocator.alloc(MapEntry, 0) },
        else => return err,
    };
    defer allocator.free(source);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_ctx = errors.setSourceContext(.{
        .source_path = path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = errors.setSourceContext(prev_ctx);

    const forms = try @import("reader.zig").readAll(allocator, parts.rest);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    if (forms.len == 0) return .{ .map = try allocator.alloc(MapEntry, 0) };
    if (forms.len != 1) return error.ExpectedMap;

    const parsed = forms[0];
    const entries = switch (parsed) {
        .map => |map_entries| map_entries,
        else => return error.ExpectedMap,
    };

    var out = std.array_list.Managed(MapEntry).init(allocator);
    errdefer {
        for (out.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        out.deinit();
    }

    for (entries) |entry| {
        if (std.meta.activeTag(entry.key) != .keyword) return error.ExpectedKeyword;

        const idx = findEntryIndex(out.items, entry.key);
        if (idx) |existing| {
            out.items[existing].value.deinit(allocator);
            out.items[existing].value = try entry.value.clone(allocator);
            continue;
        }

        var key_clone = try entry.key.clone(allocator);
        errdefer key_clone.deinit(allocator);
        var value_clone = try entry.value.clone(allocator);
        errdefer value_clone.deinit(allocator);
        try out.append(.{ .key = key_clone, .value = value_clone });
        key_clone = .nil;
        value_clone = .nil;
    }

    return .{ .map = try out.toOwnedSlice() };
}

fn snapshotEntryKeyLessThan(a: MapEntry, b: MapEntry) bool {
    const a_key = switch (a.key) {
        .keyword => |kw| kw,
        else => "",
    };
    const b_key = switch (b.key) {
        .keyword => |kw| kw,
        else => "",
    };
    return std.mem.lessThan(u8, a_key, b_key);
}

fn snapshotEntriesSortedAlloc(allocator: std.mem.Allocator, entries: []const MapEntry) anyerror![]MapEntry {
    const out = try allocator.alloc(MapEntry, entries.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(out);
    }

    for (entries) |entry| {
        if (std.meta.activeTag(entry.key) != .keyword) return error.ExpectedKeyword;
        out[i] = .{
            .key = try entry.key.clone(allocator),
            .value = try entry.value.clone(allocator),
        };
        i += 1;
    }

    // Insertion sort keeps output stable and avoids relying on std.sort APIs.
    var idx: usize = 1;
    while (idx < out.len) : (idx += 1) {
        var j: usize = idx;
        while (j > 0) : (j -= 1) {
            if (!snapshotEntryKeyLessThan(out[j], out[j - 1])) break;
            const tmp = out[j - 1];
            out[j - 1] = out[j];
            out[j] = tmp;
        }
    }

    return out;
}

fn writeSnapshotFile(allocator: std.mem.Allocator, path: []const u8, entries: []const MapEntry) anyerror!void {
    const dir_path = std.fs.path.dirname(path) orelse ".";
    try std.fs.cwd().makePath(dir_path);

    var file = try std.fs.cwd().createFile(path, .{ .truncate = true });
    defer file.close();

    var buf: [4096]u8 = undefined;
    var file_writer = file.writerStreaming(&buf);
    const writer = &file_writer.interface;

    const sorted = try snapshotEntriesSortedAlloc(allocator, entries);
    defer {
        for (sorted) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(sorted);
    }

    try writer.writeByte('{');
    if (sorted.len > 0) try writer.writeByte('\n');

    for (sorted) |entry| {
        try writer.writeAll("  ");
        try printer.writeValue(writer, entry.key);
        try writer.writeByte(' ');
        try printer.writeValue(writer, entry.value);
        try writer.writeByte('\n');
    }

    try writer.writeByte('}');
    try writer.writeByte('\n');
    try writer.flush();
}

fn builtinAdd(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;

    var is_float = false;
    var acc_int: i64 = 0;
    var acc_float: f64 = 0;

    for (args) |arg| {
        switch (arg) {
            .integer => |v| {
                if (is_float) {
                    acc_float += @floatFromInt(v);
                } else {
                    acc_int += v;
                }
            },
            .float => |v| {
                if (!is_float) {
                    is_float = true;
                    acc_float = @floatFromInt(acc_int);
                }
                acc_float += v;
            },
            else => return error.ExpectedNumber,
        }
    }

    if (is_float) return .{ .float = acc_float };
    return .{ .integer = acc_int };
}

fn builtinMul(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;

    var is_float = false;
    var acc_int: i64 = 1;
    var acc_float: f64 = 1;

    for (args) |arg| {
        switch (arg) {
            .integer => |v| {
                if (is_float) {
                    acc_float *= @floatFromInt(v);
                } else {
                    acc_int *= v;
                }
            },
            .float => |v| {
                if (!is_float) {
                    is_float = true;
                    acc_float = @floatFromInt(acc_int);
                }
                acc_float *= v;
            },
            else => return error.ExpectedNumber,
        }
    }

    if (is_float) return .{ .float = acc_float };
    return .{ .integer = acc_int };
}

fn builtinSub(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len == 0) return errors.failExpectedArity("-", 1, null, args.len);

    var is_float = false;
    var acc_int: i64 = undefined;
    var acc_float: f64 = undefined;

    switch (args[0]) {
        .integer => |v| acc_int = v,
        .float => |v| {
            is_float = true;
            acc_float = v;
        },
        else => return error.ExpectedNumber,
    }

    if (args.len == 1) {
        if (is_float) return .{ .float = -acc_float };
        return .{ .integer = -acc_int };
    }

    for (args[1..]) |arg| {
        switch (arg) {
            .integer => |v| {
                if (is_float) {
                    acc_float -= @floatFromInt(v);
                } else {
                    acc_int -= v;
                }
            },
            .float => |v| {
                if (!is_float) {
                    is_float = true;
                    acc_float = @floatFromInt(acc_int);
                }
                acc_float -= v;
            },
            else => return error.ExpectedNumber,
        }
    }

    if (is_float) return .{ .float = acc_float };
    return .{ .integer = acc_int };
}

fn builtinDiv(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len == 0) return errors.failExpectedArity("/", 1, null, args.len);

    if (args.len == 1) {
        return switch (args[0]) {
            .integer => |denom| {
                if (denom == 0) return error.DivideByZero;
                if (denom == 1) return .{ .integer = 1 };
                if (denom == -1) return .{ .integer = -1 };
                return .{ .float = 1.0 / @as(f64, @floatFromInt(denom)) };
            },
            .float => |denom| {
                if (denom == 0.0) return error.DivideByZero;
                return .{ .float = 1.0 / denom };
            },
            else => error.ExpectedNumber,
        };
    }

    var is_float = false;
    var acc_int: i64 = undefined;
    var acc_float: f64 = undefined;

    switch (args[0]) {
        .integer => |v| acc_int = v,
        .float => |v| {
            is_float = true;
            acc_float = v;
        },
        else => return error.ExpectedNumber,
    }

    for (args[1..]) |arg| {
        switch (arg) {
            .integer => |denom| {
                if (denom == 0) return error.DivideByZero;

                if (is_float) {
                    acc_float /= @floatFromInt(denom);
                    continue;
                }

                acc_int = std.math.divExact(i64, acc_int, denom) catch |err| switch (err) {
                    error.DivisionByZero => return error.DivideByZero,
                    error.UnexpectedRemainder => {
                        is_float = true;
                        acc_float = @as(f64, @floatFromInt(acc_int)) / @as(f64, @floatFromInt(denom));
                        continue;
                    },
                    else => return err,
                };
            },
            .float => |denom| {
                if (denom == 0.0) return error.DivideByZero;

                if (!is_float) {
                    is_float = true;
                    acc_float = @floatFromInt(acc_int);
                }
                acc_float /= denom;
            },
            else => return error.ExpectedNumber,
        }
    }

    if (is_float) return .{ .float = acc_float };
    return .{ .integer = acc_int };
}

fn builtinEql(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len <= 1) return .{ .boolean = true };

    for (args[1..]) |arg| {
        if (!Value.eql(args[0], arg)) return .{ .boolean = false };
    }

    return .{ .boolean = true };
}

fn builtinAtom(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len > 1) return errors.failExpectedArity("atom", 0, 1, args.len);
    const initial: Value = if (args.len == 0) .nil else args[0];

    const atom = try Atom.create(allocator, initial);
    return .{ .atom = atom };
}

fn builtinDeref(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("deref", 1, 1, args.len);

    const atom = switch (args[0]) {
        .atom => |ptr| ptr,
        else => return error.ExpectedAtom,
    };
    return atom.derefClone(allocator);
}

fn builtinResetBang(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 2) return errors.failExpectedArity("reset!", 2, 2, args.len);

    const atom = switch (args[0]) {
        .atom => |ptr| ptr,
        else => return error.ExpectedAtom,
    };
    try atom.reset(args[1]);
    return args[1].clone(allocator);
}

fn builtinSwapBang(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 2) return errors.failExpectedArity("swap!", 2, null, args.len);

    const atom = switch (args[0]) {
        .atom => |ptr| ptr,
        else => return error.ExpectedAtom,
    };

    const op = args[1];
    const tail_args = args[2..];

    while (true) {
        var start_version: usize = 0;
        var old_value: Value = .nil;
        {
            atom.mutex.lock();
            defer atom.mutex.unlock();
            start_version = atom.version;
            old_value = try atom.value.clone(allocator);
        }
        defer old_value.deinit(allocator);

        const total_len: usize = tail_args.len + 1;
        const call_args = try allocator.alloc(Value, total_len);
        defer allocator.free(call_args);

        call_args[0] = old_value;
        @memcpy(call_args[1..], tail_args);

        var new_value = try callCallableValue(allocator, op, call_args);
        errdefer new_value.deinit(allocator);

        {
            atom.mutex.lock();
            defer atom.mutex.unlock();

            if (atom.version == start_version) {
                const atom_allocator = atom.allocator;

                var owned = try new_value.clone(atom_allocator);
                errdefer owned.deinit(atom_allocator);

                atom.value.deinit(atom_allocator);
                atom.value = owned;
                atom.version += 1;

                return new_value;
            }
        }

        new_value.deinit(allocator);
    }
}

fn cloneValuesAlloc(allocator: std.mem.Allocator, values: []const Value) std.mem.Allocator.Error![]Value {
    const out = try allocator.alloc(Value, values.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*value| value.deinit(allocator);
        allocator.free(out);
    }

    while (i < values.len) : (i += 1) {
        out[i] = try values[i].clone(allocator);
    }

    return out;
}

fn sequenceItemsOrEmpty(value: Value) anyerror![]const Value {
    const empty = &[_]Value{};
    return switch (value) {
        .nil => empty,
        .list => |items| items,
        .vector => |items| items,
        else => error.ExpectedSequence,
    };
}

fn usizeIndexOrNull(raw_index: i64) ?usize {
    if (raw_index < 0) return null;

    const index_u64: u64 = @intCast(raw_index);
    const max_usize_u64: u64 = @intCast(std.math.maxInt(usize));
    if (index_u64 > max_usize_u64) return null;

    return @intCast(index_u64);
}

fn builtinCount(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len != 1) return errors.failExpectedArity("count", 1, 1, args.len);

    const len: usize = switch (args[0]) {
        .nil => 0,
        .list => |items| items.len,
        .vector => |items| items.len,
        .map => |entries| entries.len,
        .set => |items| items.len,
        .string => |buf| buf.len,
        else => return error.ExpectedCollection,
    };

    return .{ .integer = @intCast(len) };
}

fn builtinFirst(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("first", 1, 1, args.len);

    const items = try sequenceItemsOrEmpty(args[0]);

    if (items.len == 0) return .nil;
    return items[0].clone(allocator);
}

fn builtinRest(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("rest", 1, 1, args.len);

    const items = try sequenceItemsOrEmpty(args[0]);

    if (items.len <= 1) return .{ .list = try allocator.alloc(Value, 0) };
    return .{ .list = try cloneValuesAlloc(allocator, items[1..]) };
}

fn builtinNth(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 2 or args.len > 3) return errors.failExpectedArity("nth", 2, 3, args.len);

    const items = try sequenceItemsOrEmpty(args[0]);

    const raw_index = switch (args[1]) {
        .integer => |v| v,
        else => return error.ExpectedInteger,
    };

    const index = usizeIndexOrNull(raw_index) orelse {
        if (args.len == 3) return args[2].clone(allocator);
        return error.IndexOutOfBounds;
    };

    if (index >= items.len) {
        if (args.len == 3) return args[2].clone(allocator);
        return error.IndexOutOfBounds;
    }

    return items[index].clone(allocator);
}

fn builtinGet(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 2 or args.len > 3) return errors.failExpectedArity("get", 2, 3, args.len);

    const fallback: Value = if (args.len == 3) args[2] else .nil;

    switch (args[0]) {
        .nil => return fallback.clone(allocator),
        .map => |entries| {
            const needle = args[1];
            var i = entries.len;
            while (i > 0) {
                i -= 1;
                if (!Value.eql(entries[i].key, needle)) continue;
                return entries[i].value.clone(allocator);
            }
            return fallback.clone(allocator);
        },
        .list, .vector => |items| {
            const raw_index = switch (args[1]) {
                .integer => |v| v,
                else => return error.ExpectedInteger,
            };
            const index = usizeIndexOrNull(raw_index) orelse return fallback.clone(allocator);

            if (index >= items.len) return fallback.clone(allocator);
            return items[index].clone(allocator);
        },
        else => return error.ExpectedCollection,
    }
}

fn builtinAssoc(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 3) return errors.failExpectedArity("assoc", 3, null, args.len);
    if ((args.len - 1) % 2 != 0) return error.ExpectedEvenKeyValues;

    var entries = std.array_list.Managed(MapEntry).init(allocator);
    errdefer {
        for (entries.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        entries.deinit();
    }

    const empty = &[_]MapEntry{};
    const base_entries: []const MapEntry = switch (args[0]) {
        .nil => empty,
        .map => |items| items,
        else => return error.ExpectedMap,
    };

    const pair_count: usize = @divExact(args.len - 1, 2);
    try entries.ensureTotalCapacity(base_entries.len + pair_count);

    for (base_entries) |entry| {
        var key = try entry.key.clone(allocator);
        errdefer key.deinit(allocator);
        var value = try entry.value.clone(allocator);
        errdefer value.deinit(allocator);
        try entries.append(.{ .key = key, .value = value });
    }

    var idx: usize = 1;
    while (idx + 1 < args.len) : (idx += 2) {
        const needle_key = args[idx];
        var new_value = try args[idx + 1].clone(allocator);
        errdefer new_value.deinit(allocator);

        const existing = findEntryIndex(entries.items, needle_key);
        if (existing) |existing_idx| {
            entries.items[existing_idx].value.deinit(allocator);
            entries.items[existing_idx].value = new_value;
            continue;
        }

        var key = try needle_key.clone(allocator);
        errdefer key.deinit(allocator);
        try entries.append(.{ .key = key, .value = new_value });
    }

    insertionSortMapEntriesCanonical(entries.items);
    return .{ .map = try entries.toOwnedSlice() };
}

fn builtinDissoc(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len == 0) return errors.failExpectedArity("dissoc", 1, null, args.len);

    const base_entries = switch (args[0]) {
        .nil => return .nil,
        .map => |entries| entries,
        else => return error.ExpectedMap,
    };

    var out = std.array_list.Managed(MapEntry).init(allocator);
    errdefer {
        for (out.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        out.deinit();
    }

    const keys = args[1..];
    for (base_entries) |entry| {
        if (keys.len != 0 and sliceContainsValue(keys, entry.key)) continue;

        var key = try entry.key.clone(allocator);
        errdefer key.deinit(allocator);
        var value = try entry.value.clone(allocator);
        errdefer value.deinit(allocator);
        try out.append(.{ .key = key, .value = value });
    }

    insertionSortMapEntriesCanonical(out.items);
    return .{ .map = try out.toOwnedSlice() };
}

fn appendUniqueClones(
    allocator: std.mem.Allocator,
    out: *std.array_list.Managed(Value),
    items: []const Value,
) anyerror!void {
    for (items) |item| {
        if (sliceContainsValue(out.items, item)) continue;

        var cloned = try item.clone(allocator);
        out.append(cloned) catch |err| {
            cloned.deinit(allocator);
            return err;
        };
    }
}

fn builtinConj(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len == 0) return errors.failExpectedArity("conj", 1, null, args.len);

    const base = args[0];
    const additions = args[1..];

    if (additions.len == 0) return base.clone(allocator);

    switch (base) {
        .nil, .list => {
            const base_items: []const Value = switch (base) {
                .list => |items| items,
                .nil => &[_]Value{},
                else => unreachable,
            };

            const total_len: usize = base_items.len + additions.len;
            const out = try allocator.alloc(Value, total_len);
            var out_idx: usize = 0;
            errdefer {
                for (out[0..out_idx]) |*item| item.deinit(allocator);
                allocator.free(out);
            }

            var idx = additions.len;
            while (idx > 0) {
                idx -= 1;
                out[out_idx] = try additions[idx].clone(allocator);
                out_idx += 1;
            }

            for (base_items) |item| {
                out[out_idx] = try item.clone(allocator);
                out_idx += 1;
            }

            return .{ .list = out };
        },
        .vector => |base_items| {
            const total_len: usize = base_items.len + additions.len;
            const out = try allocator.alloc(Value, total_len);
            var out_idx: usize = 0;
            errdefer {
                for (out[0..out_idx]) |*item| item.deinit(allocator);
                allocator.free(out);
            }

            for (base_items) |item| {
                out[out_idx] = try item.clone(allocator);
                out_idx += 1;
            }

            for (additions) |item| {
                out[out_idx] = try item.clone(allocator);
                out_idx += 1;
            }

            return .{ .vector = out };
        },
        .set => |base_items| {
            var out = std.array_list.Managed(Value).init(allocator);
            errdefer {
                for (out.items) |*item| item.deinit(allocator);
                out.deinit();
            }

            try out.ensureTotalCapacity(base_items.len + additions.len);
            try appendUniqueClones(allocator, &out, base_items);
            try appendUniqueClones(allocator, &out, additions);

            insertionSortValuesCanonical(out.items);
            return .{ .set = try out.toOwnedSlice() };
        },
        else => return error.ExpectedCollection,
    }
}

fn callCallableValue(allocator: std.mem.Allocator, callee: Value, args: []const Value) anyerror!Value {
    return switch (callee) {
        .builtin => |func| try func(allocator, args),
        .lambda => |func| try callLambda(allocator, null, func, args),
        else => error.NotCallable,
    };
}

fn builtinApply(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 2) return errors.failExpectedArity("apply", 2, null, args.len);

    const callee = args[0];
    const fixed_args = args[1 .. args.len - 1];
    const tail_items = try sequenceItemsOrEmpty(args[args.len - 1]);

    const total_len: usize = fixed_args.len + tail_items.len;
    const call_args = try allocator.alloc(Value, total_len);
    defer allocator.free(call_args);

    @memcpy(call_args[0..fixed_args.len], fixed_args);
    @memcpy(call_args[fixed_args.len..], tail_items);

    return callCallableValue(allocator, callee, call_args);
}

fn builtinMap(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 2) return errors.failExpectedArity("map", 2, 2, args.len);

    const op = args[0];
    const items = try sequenceItemsOrEmpty(args[1]);
    if (items.len == 0) return .{ .list = try allocator.alloc(Value, 0) };

    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    try out.ensureTotalCapacity(items.len);
    for (items) |item| {
        const call_args = [_]Value{item};
        var mapped = try callCallableValue(allocator, op, &call_args);
        errdefer mapped.deinit(allocator);
        try out.append(mapped);
    }

    return .{ .list = try out.toOwnedSlice() };
}

fn builtinFilter(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 2) return errors.failExpectedArity("filter", 2, 2, args.len);

    const predicate = args[0];
    const items = try sequenceItemsOrEmpty(args[1]);
    if (items.len == 0) return .{ .list = try allocator.alloc(Value, 0) };

    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    try out.ensureTotalCapacity(items.len);
    for (items) |item| {
        const call_args = [_]Value{item};
        var keep = try callCallableValue(allocator, predicate, &call_args);
        defer keep.deinit(allocator);
        if (!isTruthy(keep)) continue;

        var cloned = try item.clone(allocator);
        errdefer cloned.deinit(allocator);
        try out.append(cloned);
    }

    return .{ .list = try out.toOwnedSlice() };
}

fn builtinReduce(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 2 and args.len != 3) return errors.failExpectedArity("reduce", 2, 3, args.len);

    const op = args[0];
    if (args.len == 3) {
        const items = try sequenceItemsOrEmpty(args[2]);

        var acc = try args[1].clone(allocator);
        errdefer acc.deinit(allocator);

        for (items) |item| {
            const call_args = [_]Value{ acc, item };
            const next = try callCallableValue(allocator, op, &call_args);
            acc.deinit(allocator);
            acc = next;
        }

        return acc;
    }

    const items = try sequenceItemsOrEmpty(args[1]);
    if (items.len == 0) return callCallableValue(allocator, op, &[_]Value{});

    var acc = try items[0].clone(allocator);
    errdefer acc.deinit(allocator);

    for (items[1..]) |item| {
        const call_args = [_]Value{ acc, item };
        const next = try callCallableValue(allocator, op, &call_args);
        acc.deinit(allocator);
        acc = next;
    }

    return acc;
}

fn builtinStr(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    const writer = out.writer();
    for (args) |arg| {
        switch (arg) {
            .nil => {},
            .string => |buf| try writer.writeAll(buf),
            else => try printer.writeValue(writer, arg),
        }
    }

    return .{ .string = try out.toOwnedSlice() };
}

fn builtinPrStr(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    const writer = out.writer();
    for (args, 0..) |arg, i| {
        if (i > 0) try writer.writeByte(' ');
        try printer.writeValue(writer, arg);
    }

    return .{ .string = try out.toOwnedSlice() };
}

fn builtinStringJoin(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1 and args.len != 2) return errors.failExpectedArity("string/join", 1, 2, args.len);

    const items_value = if (args.len == 2) args[1] else args[0];
    const separator = if (args.len == 2)
        switch (args[0]) {
            .string => |s| s,
            else => return error.ExpectedString,
        }
    else
        "";

    const items = try sequenceItemsOrEmpty(items_value);

    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    const writer = out.writer();
    for (items, 0..) |item, i| {
        if (i > 0) try writer.writeAll(separator);
        switch (item) {
            .nil => {},
            .string => |buf| try writer.writeAll(buf),
            else => try printer.writeValue(writer, item),
        }
    }

    return .{ .string = try out.toOwnedSlice() };
}

fn appendStringValue(out: *std.array_list.Managed(Value), allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!void {
    const owned = try allocator.dupe(u8, bytes);
    errdefer allocator.free(owned);
    try out.append(.{ .string = owned });
}

fn builtinStringSplit(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 2) return errors.failExpectedArity("string/split", 2, 2, args.len);

    const input = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const delimiter = switch (args[1]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };
    if (delimiter.len == 0) return error.InvalidSplitDelimiter;

    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    var it = std.mem.splitSequence(u8, input, delimiter);
    while (it.next()) |part| try appendStringValue(&out, allocator, part);

    return .{ .vector = try out.toOwnedSlice() };
}

fn ShellSingleQuoteEscapingWriter(comptime InnerWriter: type) type {
    return struct {
        inner: InnerWriter,

        pub fn writeAll(self: *@This(), bytes: []const u8) anyerror!void {
            for (bytes) |ch| try self.writeByte(ch);
        }

        pub fn writeByte(self: *@This(), ch: u8) anyerror!void {
            if (ch == '\'') {
                try self.inner.writeAll("'\"'\"'");
            } else {
                try self.inner.writeByte(ch);
            }
        }

        pub fn print(self: *@This(), comptime fmt: []const u8, args: anytype) anyerror!void {
            try self.inner.print(fmt, args);
        }
    };
}

fn shellQuoteWrite(writer: anytype, raw: []const u8) anyerror!void {
    var escaping_writer = ShellSingleQuoteEscapingWriter(@TypeOf(writer)){ .inner = writer };
    try escaping_writer.inner.writeByte('\'');
    try escaping_writer.writeAll(raw);
    try escaping_writer.inner.writeByte('\'');
}

fn shellQuoteWriteValue(writer: anytype, value: Value) anyerror!void {
    var escaping_writer = ShellSingleQuoteEscapingWriter(@TypeOf(writer)){ .inner = writer };
    try escaping_writer.inner.writeByte('\'');
    switch (value) {
        .nil => {},
        .string => |bytes| try escaping_writer.writeAll(bytes),
        else => try printer.writeValue(&escaping_writer, value),
    }
    try escaping_writer.inner.writeByte('\'');
}

fn builtinShellQuote(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("shell/quote", 1, 1, args.len);

    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    try shellQuoteWriteValue(out.writer(), args[0]);

    return .{ .string = try out.toOwnedSlice() };
}

fn builtinShellTemplate(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 1) return errors.failExpectedArity("shell/template", 1, null, args.len);

    const template = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    var arg_index: usize = 1;
    var i: usize = 0;
    const writer = out.writer();
    while (i < template.len) {
        const ch = template[i];
        if (ch == '{') {
            if (i + 1 >= template.len) return error.InvalidShellTemplate;
            const next = template[i + 1];
            if (next == '{') {
                try writer.writeByte('{');
                i += 2;
                continue;
            }
            if (next != '}') return error.InvalidShellTemplate;

            if (arg_index >= args.len) return error.ShellTemplateArityMismatch;
            try shellQuoteWriteValue(writer, args[arg_index]);
            arg_index += 1;
            i += 2;
            continue;
        }

        if (ch == '}') {
            if (i + 1 >= template.len) return error.InvalidShellTemplate;
            if (template[i + 1] != '}') return error.InvalidShellTemplate;
            try writer.writeByte('}');
            i += 2;
            continue;
        }

        try writer.writeByte(ch);
        i += 1;
    }

    if (arg_index != args.len) return error.ShellTemplateArityMismatch;

    return .{ .string = try out.toOwnedSlice() };
}

fn writePrintArgs(writer: anytype, args: []const Value) anyerror!void {
    for (args, 0..) |arg, i| {
        if (i > 0) try writer.writeByte(' ');
        switch (arg) {
            .string => |buf| try writer.writeAll(buf),
            else => try printer.writeValue(writer, arg),
        }
    }
}

const PrintStream = enum {
    stdout,
    stderr,
};

fn printBuiltinToWriter(writer: anytype, args: []const Value, newline: bool) anyerror!void {
    try writePrintArgs(writer, args);
    if (newline) try writer.writeByte('\n');
    try writer.flush();
}

fn printBuiltin(stream: PrintStream, args: []const Value, newline: bool) anyerror!void {
    const maybe_writer: ?*std.io.Writer = switch (stream) {
        .stdout => active_stdout_writer,
        .stderr => active_stderr_writer,
    };

    if (maybe_writer) |writer| {
        try printBuiltinToWriter(writer, args, newline);
        return;
    }

    if (supports_host_io) {
        var buf: [4096]u8 = undefined;
        var file_writer = switch (stream) {
            .stdout => std.fs.File.stdout().writerStreaming(&buf),
            .stderr => std.fs.File.stderr().writerStreaming(&buf),
        };
        const writer = &file_writer.interface;

        try printBuiltinToWriter(writer, args, newline);
        return;
    }

    return error.PrintWriterUnavailable;
}

fn writeBytesToPrintStream(stream: PrintStream, bytes: []const u8) anyerror!void {
    const maybe_writer: ?*std.io.Writer = switch (stream) {
        .stdout => active_stdout_writer,
        .stderr => active_stderr_writer,
    };

    if (maybe_writer) |writer| {
        try writer.writeAll(bytes);
        try writer.flush();
        return;
    }

    if (supports_host_io) {
        var buf: [4096]u8 = undefined;
        var file_writer = switch (stream) {
            .stdout => std.fs.File.stdout().writerStreaming(&buf),
            .stderr => std.fs.File.stderr().writerStreaming(&buf),
        };
        const writer = &file_writer.interface;

        try writer.writeAll(bytes);
        try writer.flush();
        return;
    }

    return error.PrintWriterUnavailable;
}

fn builtinPrint(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    try printBuiltin(.stdout, args, false);
    return .nil;
}

fn builtinPrintln(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    try printBuiltin(.stdout, args, true);
    return .nil;
}

fn builtinEprint(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    try printBuiltin(.stderr, args, false);
    return .nil;
}

fn builtinEprintln(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    try printBuiltin(.stderr, args, true);
    return .nil;
}

fn jsonObjectKeySlice(key: Value) anyerror![]const u8 {
    return switch (key) {
        .string => |s| s,
        .keyword => |kw| kw,
        .symbol => |sym| sym,
        else => error.ExpectedString,
    };
}

fn insertionSortOrderByKey(order: []usize, keys: []const []const u8) void {
    var idx: usize = 1;
    while (idx < order.len) : (idx += 1) {
        var j: usize = idx;
        while (j > 0) : (j -= 1) {
            const a_idx = order[j];
            const b_idx = order[j - 1];
            if (!std.mem.lessThan(u8, keys[a_idx], keys[b_idx])) break;
            const tmp = order[j - 1];
            order[j - 1] = order[j];
            order[j] = tmp;
        }
    }
}

fn insertionSortMapEntriesByStringKey(entries: []MapEntry) void {
    var idx: usize = 1;
    while (idx < entries.len) : (idx += 1) {
        var j: usize = idx;
        while (j > 0) : (j -= 1) {
            const a_key = switch (entries[j].key) {
                .string => |s| s,
                else => "",
            };
            const b_key = switch (entries[j - 1].key) {
                .string => |s| s,
                else => "",
            };
            if (!std.mem.lessThan(u8, a_key, b_key)) break;
            const tmp = entries[j - 1];
            entries[j - 1] = entries[j];
            entries[j] = tmp;
        }
    }
}

fn lispValueFromJsonAlloc(allocator: std.mem.Allocator, json_value: std.json.Value) anyerror!Value {
    return switch (json_value) {
        .null => .nil,
        .bool => |b| .{ .boolean = b },
        .integer => |v| .{ .integer = v },
        .float => |v| .{ .float = v },
        .number_string => |s| .{ .string = try allocator.dupe(u8, s) },
        .string => |s| .{ .string = try allocator.dupe(u8, s) },
        .array => |arr| blk: {
            var out = std.array_list.Managed(Value).init(allocator);
            errdefer {
                for (out.items) |*item| item.deinit(allocator);
                out.deinit();
            }

            try out.ensureTotalCapacity(arr.items.len);
            for (arr.items) |item| {
                var converted = try lispValueFromJsonAlloc(allocator, item);
                errdefer converted.deinit(allocator);
                try out.append(converted);
            }

            break :blk .{ .vector = try out.toOwnedSlice() };
        },
        .object => |obj| blk: {
            var out = std.array_list.Managed(MapEntry).init(allocator);
            errdefer {
                for (out.items) |*entry| {
                    entry.key.deinit(allocator);
                    entry.value.deinit(allocator);
                }
                out.deinit();
            }

            var it = obj.iterator();
            while (it.next()) |entry| {
                const key = entry.key_ptr.*;
                var key_value: Value = .{ .string = try allocator.dupe(u8, key) };
                errdefer key_value.deinit(allocator);

                var value_value = try lispValueFromJsonAlloc(allocator, entry.value_ptr.*);
                errdefer value_value.deinit(allocator);

                try out.append(.{ .key = key_value, .value = value_value });
            }

            insertionSortMapEntriesByStringKey(out.items);
            break :blk .{ .map = try out.toOwnedSlice() };
        },
    };
}

fn jsonWriteArray(allocator: std.mem.Allocator, jws: *std.json.Stringify, items: []const Value) anyerror!void {
    try jws.beginArray();
    for (items) |item| try jsonWriteValue(allocator, jws, item);
    try jws.endArray();
}

fn jsonWriteValue(allocator: std.mem.Allocator, jws: *std.json.Stringify, value: Value) anyerror!void {
    switch (value) {
        .nil => try jws.write(null),
        .boolean => |b| try jws.write(b),
        .integer => |v| try jws.write(v),
        .float => |v| {
            if (!std.math.isFinite(v)) return error.InvalidNumber;
            try jws.write(v);
        },
        .string => |s| try jws.write(s),
        .keyword => |kw| try jws.write(kw),
        .symbol => |sym| try jws.write(sym),
        .list => |items| try jsonWriteArray(allocator, jws, items),
        .vector => |items| try jsonWriteArray(allocator, jws, items),
        .map => |entries| {
            try jws.beginObject();

            const keys = try allocator.alloc([]const u8, entries.len);
            defer allocator.free(keys);
            const order = try allocator.alloc(usize, entries.len);
            defer allocator.free(order);

            for (entries, 0..) |entry, idx| {
                keys[idx] = try jsonObjectKeySlice(entry.key);
                order[idx] = idx;
            }

            insertionSortOrderByKey(order, keys);
            for (order) |idx| {
                try jws.objectField(keys[idx]);
                try jsonWriteValue(allocator, jws, entries[idx].value);
            }

            try jws.endObject();
        },
        .set, .builtin, .lambda, .macro, .atom => return error.JsonUnsupportedType,
    }
}

fn builtinJsonParse(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("json/parse", 1, 1, args.len);

    const input = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, input, .{
        .duplicate_field_behavior = .use_last,
    });
    defer parsed.deinit();

    return try lispValueFromJsonAlloc(allocator, parsed.value);
}

fn builtinJsonStringify(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("json/stringify", 1, 1, args.len);

    var out = std.io.Writer.Allocating.init(allocator);
    defer out.deinit();

    var jws: std.json.Stringify = .{
        .writer = &out.writer,
        .options = .{ .whitespace = .minified },
    };
    try jsonWriteValue(allocator, &jws, args[0]);

    return .{ .string = try out.toOwnedSlice() };
}

fn builtinSlurp(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("slurp", 1, 1, args.len);

    const path = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const cwd = activeExecCwd();
    const resolved_path = try resolveRedirectPath(allocator, cwd, path);
    defer allocator.free(resolved_path);

    var file = try std.fs.openFileAbsolute(resolved_path, .{});
    defer file.close();

    return .{ .string = try file.readToEndAlloc(allocator, max_load_bytes) };
}

fn builtinSpit(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 2 or args.len > 3) return errors.failExpectedArity("spit", 2, 3, args.len);

    var append = false;
    var arg_index: usize = 0;

    if (args.len == 3) {
        const options = switch (args[0]) {
            .map => |entries| entries,
            else => return error.ExpectedMap,
        };

        for (options) |entry| {
            const key = switch (entry.key) {
                .keyword => |kw| kw,
                else => return error.ExpectedKeyword,
            };

            if (std.mem.eql(u8, key, "append")) {
                append = switch (entry.value) {
                    .boolean => |b| b,
                    else => return error.ExpectedBoolean,
                };
                continue;
            }

            return error.UnknownOption;
        }
        arg_index = 1;
    }

    const path = switch (args[arg_index]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const contents = switch (args[arg_index + 1]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const cwd = activeExecCwd();
    const resolved_path = try resolveRedirectPath(allocator, cwd, path);
    defer allocator.free(resolved_path);

    const flags: std.fs.File.CreateFlags = .{ .truncate = !append };
    var file = try std.fs.createFileAbsolute(resolved_path, flags);
    defer file.close();
    if (append) try file.seekFromEnd(0);

    var buf: [4096]u8 = undefined;
    var file_writer = file.writerStreaming(&buf);
    const writer = &file_writer.interface;

    try writer.writeAll(contents);
    try writer.flush();

    return .nil;
}

fn builtinPathJoin(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len == 0) return errors.failExpectedArity("path/join", 1, null, args.len);

    const parts = try allocator.alloc([]const u8, args.len);
    defer allocator.free(parts);

    for (args, 0..) |arg, idx| {
        parts[idx] = switch (arg) {
            .string => |s| s,
            else => return error.ExpectedString,
        };
    }

    if (supports_host_io) return .{ .string = try std.fs.path.join(allocator, parts) };
    return .{ .string = try pathJoinPortableAlloc(allocator, parts) };
}

fn builtinPathDirname(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("path/dirname", 1, 1, args.len);

    const path = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const dir = if (supports_host_io) std.fs.path.dirname(path) orelse "." else pathDirnamePortable(path);
    return .{ .string = try allocator.dupe(u8, dir) };
}

fn builtinPathBasename(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("path/basename", 1, 1, args.len);

    const path = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const base = if (supports_host_io) std.fs.path.basename(path) else pathBasenamePortable(path);
    return .{ .string = try allocator.dupe(u8, base) };
}

fn builtinPathExists(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("path/exists?", 1, 1, args.len);

    const path = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const cwd = activeExecCwd();
    const resolved_path = try resolveRedirectPath(allocator, cwd, path);
    defer allocator.free(resolved_path);

    std.fs.accessAbsolute(resolved_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return .{ .boolean = false },
        error.AccessDenied, error.PermissionDenied => return .{ .boolean = false },
        else => return err,
    };

    return .{ .boolean = true };
}

fn execEnvVarOwnedAllocMaybe(allocator: std.mem.Allocator, key: []const u8) anyerror!?[]u8 {
    const env_name_ctx = std.process.EnvMap.EnvNameHashContext{};
    var ctx = active_exec_context;
    while (ctx) |node| : (ctx = node.prev) {
        const entries = node.env_entries orelse continue;

        for (entries) |entry| {
            const env_key = try envKeySlice(entry.key);
            if (builtin_mod.os.tag == .windows and !std.unicode.wtf8ValidateSlice(env_key)) return error.InvalidWtf8;
            if (!env_name_ctx.eql(env_key, key)) continue;
            return switch (entry.value) {
                .string => |s| try allocator.dupe(u8, s),
                .nil => null,
                else => return error.ExpectedString,
            };
        }
    }

    return std.process.getEnvVarOwned(allocator, key) catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return err,
    };
}

fn homeDirOwnedAlloc(allocator: std.mem.Allocator) anyerror![]u8 {
    if (try execEnvVarOwnedAllocMaybe(allocator, "HOME")) |home| {
        if (home.len != 0) return home;
        allocator.free(home);
    }
    if (try execEnvVarOwnedAllocMaybe(allocator, "USERPROFILE")) |profile| {
        if (profile.len != 0) return profile;
        allocator.free(profile);
    }

    if (builtin_mod.os.tag == .windows) {
        const drive = try execEnvVarOwnedAllocMaybe(allocator, "HOMEDRIVE");
        defer if (drive) |buf| allocator.free(buf);

        const path = try execEnvVarOwnedAllocMaybe(allocator, "HOMEPATH");
        defer if (path) |buf| allocator.free(buf);

        if (drive) |drive_part| {
            if (drive_part.len != 0) {
                if (path) |path_part| {
                    if (path_part.len != 0) {
                        const needs_sep = !pathIsSep(drive_part[drive_part.len - 1]) and !pathIsSep(path_part[0]);
                        if (needs_sep) return try std.mem.concat(allocator, u8, &.{ drive_part, std.fs.path.sep_str, path_part });
                        return try std.mem.concat(allocator, u8, &.{ drive_part, path_part });
                    }
                }
            }
        }
    }

    return error.HomeNotFound;
}

fn builtinPathExpandUser(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("path/expand-user", 1, 1, args.len);

    const path = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    if (path.len == 0 or path[0] != '~') return .{ .string = try allocator.dupe(u8, path) };

    if (path.len == 1) return .{ .string = try homeDirOwnedAlloc(allocator) };

    if (path[1] != '/' and path[1] != '\\') return error.TildeUserUnsupported;

    const suffix = std.mem.trimLeft(u8, path[2..], "/\\");
    const home = try homeDirOwnedAlloc(allocator);
    if (suffix.len == 0) return .{ .string = home };
    defer allocator.free(home);

    return .{ .string = try std.fs.path.join(allocator, &.{ home, suffix }) };
}

fn pathIsSep(ch: u8) bool {
    return ch == '/' or ch == '\\';
}

fn pathTrimTrailingSeps(path: []const u8) []const u8 {
    var end = path.len;
    while (end > 0 and pathIsSep(path[end - 1])) : (end -= 1) {}
    return path[0..end];
}

fn pathDirnamePortable(path_raw: []const u8) []const u8 {
    var path = pathTrimTrailingSeps(path_raw);
    if (path.len == 0) return ".";

    var i = path.len;
    while (i > 0) : (i -= 1) {
        if (pathIsSep(path[i - 1])) {
            if (i == 1) return path[0..1];
            return path[0 .. i - 1];
        }
    }
    return ".";
}

fn pathBasenamePortable(path_raw: []const u8) []const u8 {
    var path = pathTrimTrailingSeps(path_raw);
    if (path.len == 0) return "";

    var i = path.len;
    while (i > 0) : (i -= 1) {
        if (pathIsSep(path[i - 1])) return path[i..];
    }
    return path;
}

fn pathJoinPortableAlloc(allocator: std.mem.Allocator, parts: []const []const u8) std.mem.Allocator.Error![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    for (parts) |raw_part| {
        if (raw_part.len == 0) continue;

        const part_is_abs = pathIsSep(raw_part[0]);
        if (part_is_abs) out.clearRetainingCapacity();

        const trimmed = if (out.items.len > 0 and pathIsSep(out.items[out.items.len - 1]))
            std.mem.trimLeft(u8, raw_part, "/\\")
        else
            raw_part;

        if (out.items.len > 0 and !pathIsSep(out.items[out.items.len - 1]) and trimmed.len > 0 and !pathIsSep(trimmed[0])) {
            try out.append('/');
        }

        try out.appendSlice(trimmed);
    }

    return try out.toOwnedSlice();
}

fn builtinTimeNowMs(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len != 0) return errors.failExpectedArity("time/now-ms", 0, 0, args.len);
    return .{ .integer = std.time.milliTimestamp() };
}

fn builtinTimeSleepMs(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len != 1) return errors.failExpectedArity("time/sleep-ms", 1, 1, args.len);

    const ms_i64 = switch (args[0]) {
        .integer => |v| v,
        else => return error.ExpectedInteger,
    };
    if (ms_i64 < 0) return error.ExpectedNonNegativeInteger;

    const ms: u64 = @intCast(ms_i64);
    const max_ms: u64 = std.math.maxInt(u64) / std.time.ns_per_ms;
    if (ms > max_ms) return error.DurationTooLarge;

    const ns = ms * std.time.ns_per_ms;
    std.Thread.sleep(ns);
    return .nil;
}

fn builtinEnvGet(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len < 1 or args.len > 2) return errors.failExpectedArity("env/get", 1, 2, args.len);

    const key = try envKeySlice(args[0]);
    const fallback: Value = if (args.len == 2) args[1] else .nil;

    if (builtin_mod.os.tag == .windows and !std.unicode.wtf8ValidateSlice(key)) return error.InvalidWtf8;

    const env_name_ctx = std.process.EnvMap.EnvNameHashContext{};
    var ctx = active_exec_context;
    while (ctx) |node| : (ctx = node.prev) {
        const entries = node.env_entries orelse continue;

        for (entries) |entry| {
            const env_key = try envKeySlice(entry.key);
            if (builtin_mod.os.tag == .windows and !std.unicode.wtf8ValidateSlice(env_key)) return error.InvalidWtf8;
            if (!env_name_ctx.eql(env_key, key)) continue;
            switch (entry.value) {
                .string => return entry.value.clone(allocator),
                .nil => return fallback.clone(allocator),
                else => return error.ExpectedString,
            }
        }
    }

    const value = std.process.getEnvVarOwned(allocator, key) catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return fallback.clone(allocator),
        else => return err,
    };
    return .{ .string = value };
}

fn builtinZshGlob(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len != 1) return errors.failExpectedArity("zsh/glob", 1, 1, args.len);

    const pattern = switch (args[0]) {
        .string => |s| s,
        else => return error.ExpectedString,
    };

    const max_output_bytes: usize = 1024 * 1024;

    var env_map: std.process.EnvMap = undefined;
    var has_env_map = false;
    defer if (has_env_map) env_map.deinit();
    try applyExecContextEnv(allocator, active_exec_context, &env_map, &has_env_map);

    const script =
        \\emulate -L zsh
        \\setopt null_glob
        \\local pattern="$1"
        \\local -a matches
        \\matches=(${~pattern})
        \\for m in $matches; do
        \\  printf '%s\0' "$m"
        \\done
    ;

    const argv = [_][]const u8{ "zsh", "-f", "-c", script, "zsh-lisp", pattern };
    const cwd_from_ctx = activeExecCwd();
    var cwd_owned: ?[]u8 = null;
    defer if (cwd_owned) |buf| allocator.free(buf);

    const cwd: ?[]const u8 = if (cwd_from_ctx) |cwd_path| blk: {
        if (std.fs.path.isAbsolute(cwd_path)) break :blk cwd_path;
        cwd_owned = try std.fs.cwd().realpathAlloc(allocator, cwd_path);
        break :blk cwd_owned.?;
    } else null;

    const run_result = std.process.Child.run(.{
        .allocator = allocator,
        .argv = &argv,
        .cwd = cwd,
        .env_map = if (has_env_map) &env_map else null,
        .max_output_bytes = max_output_bytes,
    }) catch |err| switch (err) {
        error.StdoutStreamTooLong => return errors.failStdoutStreamTooLong(max_output_bytes),
        error.StderrStreamTooLong => return errors.failStderrStreamTooLong(max_output_bytes),
        else => return err,
    };
    defer allocator.free(run_result.stdout);
    defer allocator.free(run_result.stderr);

    const exit_code: u8 = switch (run_result.term) {
        .Exited => |code| code,
        else => return errors.failGlobFailed(pattern, run_result.stderr),
    };
    if (exit_code != 0) return errors.failGlobFailed(pattern, run_result.stderr);

    var out = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (out.items) |*item| item.deinit(allocator);
        out.deinit();
    }

    var start: usize = 0;
    for (run_result.stdout, 0..) |byte, idx| {
        if (byte != 0) continue;
        if (idx > start) {
            const slice = run_result.stdout[start..idx];
            var item_value: Value = .{ .string = try allocator.dupe(u8, slice) };
            errdefer item_value.deinit(allocator);
            try out.append(item_value);
            item_value = .nil;
        }
        start = idx + 1;
    }

    if (start < run_result.stdout.len) {
        const slice = run_result.stdout[start..];
        var item_value: Value = .{ .string = try allocator.dupe(u8, slice) };
        errdefer item_value.deinit(allocator);
        try out.append(item_value);
        item_value = .nil;
    }

    return .{ .vector = try out.toOwnedSlice() };
}

const ExecFileRedirect = struct {
    path: []const u8,
    append: bool,
};

const ExecStream = union(enum) {
    capture,
    inherit,
    ignore,
    file: ExecFileRedirect,
    to_stdout,
    to_stderr,
};

const ExecStdin = union(enum) {
    none,
    bytes: []const u8,
    file: []const u8,
};

const ShellBackendKind = enum { zsh, bash };

fn shellBackendKindFromKeyword(kw: []const u8) ?ShellBackendKind {
    if (std.mem.eql(u8, kw, "zsh")) return .zsh;
    if (std.mem.eql(u8, kw, "bash")) return .bash;
    return null;
}

fn defaultShellBinForBackend(kind: ShellBackendKind) []const u8 {
    return switch (kind) {
        .zsh => "zsh",
        .bash => "bash",
    };
}

fn execStreamFromKeyword(kw: []const u8) ?ExecStream {
    if (std.mem.eql(u8, kw, "capture")) return .capture;
    if (std.mem.eql(u8, kw, "inherit")) return .inherit;
    if (std.mem.eql(u8, kw, "ignore")) return .ignore;
    return null;
}

fn execStreamFromValue(value: Value) anyerror!ExecStream {
    switch (value) {
        .keyword => |kw| return execStreamFromKeyword(kw) orelse error.UnknownOption,
        .map => |entries| {
            var path: ?[]const u8 = null;
            var append = false;

            for (entries) |entry| {
                const key = switch (entry.key) {
                    .keyword => |kw| kw,
                    else => return error.ExpectedKeyword,
                };

                if (std.mem.eql(u8, key, "file")) {
                    path = switch (entry.value) {
                        .string => |s| s,
                        else => return error.ExpectedString,
                    };
                    continue;
                }

                if (std.mem.eql(u8, key, "append")) {
                    append = switch (entry.value) {
                        .boolean => |b| b,
                        else => return error.ExpectedBoolean,
                    };
                    continue;
                }

                return error.UnknownOption;
            }

            const path_slice = path orelse return error.InvalidOptionValue;
            return .{ .file = .{ .path = path_slice, .append = append } };
        },
        else => return error.ExpectedKeyword,
    }
}

fn execStreamFromValueForKey(key: []const u8, value: Value) anyerror!ExecStream {
    if (std.mem.eql(u8, key, "stdout")) {
        switch (value) {
            .keyword => |kw| {
                if (std.mem.eql(u8, kw, "stderr")) return .to_stderr;
                if (std.mem.eql(u8, kw, "stdout")) return error.InvalidOptionValue;
                return execStreamFromKeyword(kw) orelse error.UnknownOption;
            },
            else => return execStreamFromValue(value),
        }
    }

    if (std.mem.eql(u8, key, "stderr")) {
        switch (value) {
            .keyword => |kw| {
                if (std.mem.eql(u8, kw, "stdout")) return .to_stdout;
                if (std.mem.eql(u8, kw, "stderr")) return error.InvalidOptionValue;
                return execStreamFromKeyword(kw) orelse error.UnknownOption;
            },
            else => return execStreamFromValue(value),
        }
    }

    return execStreamFromValue(value);
}

fn execStreamChildStdIo(stream: ExecStream) std.process.Child.StdIo {
    return switch (stream) {
        .capture, .file, .to_stdout, .to_stderr => .Pipe,
        .inherit => .Inherit,
        .ignore => .Ignore,
    };
}

const ExecStreamTarget = enum { stdout, stderr };

const ExecStreamSink = union(enum) {
    discard,
    capture_stdout,
    capture_stderr,
    inherit_stdout,
    inherit_stderr,
    stdout_file,
    stderr_file,
};

fn execCaptureTargetForSink(sink: ExecStreamSink) ?ExecStreamTarget {
    return switch (sink) {
        .capture_stdout => .stdout,
        .capture_stderr => .stderr,
        else => null,
    };
}

fn execSinkFromResolvedStream(dest: ExecStreamTarget, stream: ExecStream) ExecStreamSink {
    return switch (stream) {
        .capture => if (dest == .stdout) .capture_stdout else .capture_stderr,
        .inherit => if (dest == .stdout) .inherit_stdout else .inherit_stderr,
        .ignore => .discard,
        .file => if (dest == .stdout) .stdout_file else .stderr_file,
        .to_stdout, .to_stderr => .discard,
    };
}

fn execSinkForStdoutPipe(stdout_stream: ExecStream, stderr_stream: ExecStream) ExecStreamSink {
    return switch (stdout_stream) {
        .to_stderr => execSinkFromResolvedStream(.stderr, stderr_stream),
        else => execSinkFromResolvedStream(.stdout, stdout_stream),
    };
}

fn execSinkForStderrPipe(stdout_stream: ExecStream, stderr_stream: ExecStream) ExecStreamSink {
    return switch (stderr_stream) {
        .to_stdout => execSinkFromResolvedStream(.stdout, stdout_stream),
        else => execSinkFromResolvedStream(.stderr, stderr_stream),
    };
}

fn execRedirectFileForSink(
    sink: ExecStreamSink,
    stdout_file: *std.fs.File,
    stderr_file: *std.fs.File,
    shared_redirect_file: bool,
) ?std.fs.File {
    return switch (sink) {
        .stdout_file => stdout_file.*,
        .stderr_file => if (shared_redirect_file) stdout_file.* else stderr_file.*,
        .inherit_stdout => std.fs.File.stdout(),
        .inherit_stderr => std.fs.File.stderr(),
        else => null,
    };
}

fn execWriteSink(
    sink: ExecStreamSink,
    buf: []const u8,
    stdout_capture: *std.array_list.Managed(u8),
    stderr_capture: *std.array_list.Managed(u8),
    max_capture_bytes: usize,
    stdout_file: *std.fs.File,
    stderr_file: *std.fs.File,
    shared_redirect_file: bool,
) anyerror!void {
    switch (sink) {
        .discard => {},
        .capture_stdout => {
            if (stdout_capture.items.len + buf.len > max_capture_bytes) return errors.failStdoutStreamTooLong(max_capture_bytes);
            try stdout_capture.appendSlice(buf);
        },
        .capture_stderr => {
            if (stderr_capture.items.len + buf.len > max_capture_bytes) return errors.failStderrStreamTooLong(max_capture_bytes);
            try stderr_capture.appendSlice(buf);
        },
        .inherit_stdout => try std.fs.File.stdout().writeAll(buf),
        .inherit_stderr => try std.fs.File.stderr().writeAll(buf),
        .stdout_file => try stdout_file.writeAll(buf),
        .stderr_file => {
            const file: *std.fs.File = if (shared_redirect_file) stdout_file else stderr_file;
            try file.writeAll(buf);
        },
    }
}

fn execWriteSinkStub(
    sink: ExecStreamSink,
    buf: []const u8,
    stdout_capture: *std.array_list.Managed(u8),
    stderr_capture: *std.array_list.Managed(u8),
    max_capture_bytes: usize,
    stdout_file: *std.fs.File,
    stderr_file: *std.fs.File,
    shared_redirect_file: bool,
) anyerror!void {
    return switch (sink) {
        .discard, .inherit_stdout, .inherit_stderr => {},
        .capture_stdout => {
            if (stdout_capture.items.len + buf.len > max_capture_bytes) return errors.failStdoutStreamTooLong(max_capture_bytes);
            try stdout_capture.appendSlice(buf);
        },
        .capture_stderr => {
            if (stderr_capture.items.len + buf.len > max_capture_bytes) return errors.failStderrStreamTooLong(max_capture_bytes);
            try stderr_capture.appendSlice(buf);
        },
        .stdout_file => try stdout_file.writeAll(buf),
        .stderr_file => {
            const file: *std.fs.File = if (shared_redirect_file) stdout_file else stderr_file;
            try file.writeAll(buf);
        },
    };
}

fn concatBytesAlloc(allocator: std.mem.Allocator, a: []const u8, b: []const u8) ![]u8 {
    const out = try allocator.alloc(u8, a.len + b.len);
    std.mem.copyForwards(u8, out[0..a.len], a);
    std.mem.copyForwards(u8, out[a.len..], b);
    return out;
}

fn pipeDrainerError(max_output_bytes: usize, err: anyerror) anyerror {
    return switch (err) {
        error.StdoutStreamTooLong => errors.failStdoutStreamTooLong(max_output_bytes),
        error.StderrStreamTooLong => errors.failStderrStreamTooLong(max_output_bytes),
        else => err,
    };
}

fn openInputFile(cwd: ?[]const u8, path: []const u8) !std.fs.File {
    if (std.fs.path.isAbsolute(path)) {
        return try std.fs.openFileAbsolute(path, .{});
    }

    if (cwd) |cwd_path| {
        var dir: std.fs.Dir = if (std.fs.path.isAbsolute(cwd_path))
            try std.fs.openDirAbsolute(cwd_path, .{})
        else
            try std.fs.cwd().openDir(cwd_path, .{});
        defer dir.close();

        return try dir.openFile(path, .{});
    }

    return try std.fs.cwd().openFile(path, .{});
}

fn openRedirectFile(cwd: ?[]const u8, path: []const u8, append: bool) !std.fs.File {
    const flags: std.fs.File.CreateFlags = .{ .truncate = !append };

    if (std.fs.path.isAbsolute(path)) {
        const file = try std.fs.createFileAbsolute(path, flags);
        if (append) try file.seekFromEnd(0);
        return file;
    }

    if (cwd) |cwd_path| {
        var dir: std.fs.Dir = if (std.fs.path.isAbsolute(cwd_path))
            try std.fs.openDirAbsolute(cwd_path, .{})
        else
            try std.fs.cwd().openDir(cwd_path, .{});
        defer dir.close();

        const file = try dir.createFile(path, flags);
        if (append) try file.seekFromEnd(0);
        return file;
    }

    const file = try std.fs.cwd().createFile(path, flags);
    if (append) try file.seekFromEnd(0);
    return file;
}

fn resolveRedirectPath(allocator: std.mem.Allocator, cwd: ?[]const u8, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        return try std.fs.path.resolve(allocator, &[_][]const u8{path});
    }

    const base = cwd orelse ".";
    if (std.fs.path.isAbsolute(base)) {
        return try std.fs.path.resolve(allocator, &[_][]const u8{ base, path });
    }

    const cwd_abs = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);

    return try std.fs.path.resolve(allocator, &[_][]const u8{ cwd_abs, base, path });
}

fn redirectsShareFile(
    allocator: std.mem.Allocator,
    cwd: ?[]const u8,
    stdout_redirect: ExecFileRedirect,
    stderr_redirect: ExecFileRedirect,
) anyerror!bool {
    if (stdout_redirect.append != stderr_redirect.append) return error.InvalidOptionValue;
    if (std.mem.eql(u8, stdout_redirect.path, stderr_redirect.path)) return true;

    const stdout_path = try resolveRedirectPath(allocator, cwd, stdout_redirect.path);
    defer allocator.free(stdout_path);
    const stderr_path = try resolveRedirectPath(allocator, cwd, stderr_redirect.path);
    defer allocator.free(stderr_path);
    return std.mem.eql(u8, stdout_path, stderr_path);
}

fn activeExecCwd() ?[]const u8 {
    var ctx = active_exec_context;
    while (ctx) |node| {
        if (node.cwd) |cwd| return cwd;
        ctx = node.prev;
    }
    return null;
}

fn activeExecTrace() bool {
    var ctx = active_exec_context;
    while (ctx) |node| {
        if (node.trace) |enabled| return enabled;
        ctx = node.prev;
    }
    return false;
}

fn applyExecContextEnv(
    allocator: std.mem.Allocator,
    ctx: ?*const ExecContext,
    env_map: *std.process.EnvMap,
    has_env_map: *bool,
) anyerror!void {
    const node = ctx orelse return;
    try applyExecContextEnv(allocator, node.prev, env_map, has_env_map);

    const entries = node.env_entries orelse return;
    if (!has_env_map.*) {
        env_map.* = try std.process.getEnvMap(allocator);
        has_env_map.* = true;
    }

    for (entries) |entry| {
        const env_key = try envKeySlice(entry.key);
        switch (entry.value) {
            .string => |s| try env_map.put(env_key, s),
            .nil => env_map.remove(env_key),
            else => return error.ExpectedString,
        }
    }
}

fn termExitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .Exited => |code| code,
        else => null,
    };
}

fn termSignal(term: std.process.Child.Term) ?u32 {
    return switch (term) {
        .Signal => |sig| sig,
        .Stopped => |sig| sig,
        else => null,
    };
}

const ExecTraceEvent = struct {
    kind: []const u8 = "exec",
    shell: bool,
    cwd: ?[]const u8,
    site: ?errors.TraceSite = null,
    argv: ?[]const []const u8 = null,
    cmdline: ?[]const u8 = null,
    args: ?[]const []const u8 = null,
    exit: ?u8,
    signal: ?u32,
    @"duration-ms": i64,
};

const PipeTraceStage = struct {
    argv: []const []const u8,
    exit: ?u8,
    signal: ?u32,
};

const PipeTraceEvent = struct {
    kind: []const u8 = "pipe",
    cwd: ?[]const u8,
    site: ?errors.TraceSite = null,
    stages: []const PipeTraceStage,
    exit: ?u8,
    signal: ?u32,
    @"duration-ms": i64,
};

fn writeTraceEvent(payload: anytype) void {
    if (active_trace_writer) |w| {
        std.json.Stringify.value(payload, .{}, w) catch return;
        w.writeByte('\n') catch return;
        w.flush() catch {};
        return;
    }

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writerStreaming(&stderr_buf);
    const stderr = &stderr_writer.interface;

    std.json.Stringify.value(payload, .{}, stderr) catch return;
    stderr.writeByte('\n') catch return;
    stderr.flush() catch {};
}

fn argvFromCmdArgsAlloc(allocator: std.mem.Allocator, cmd_args: []const Value) anyerror![]const []const u8 {
    const argv = try allocator.alloc([]const u8, cmd_args.len);
    errdefer allocator.free(argv);

    for (cmd_args, 0..) |arg, i| {
        argv[i] = switch (arg) {
            .string => |s| s,
            else => return error.ExpectedString,
        };
    }

    return argv;
}

fn emitExecTraceBestEffort(
    allocator: std.mem.Allocator,
    shell_mode: bool,
    cmd_args: []const Value,
    argv_for_trace: ?[]const []const u8,
    cwd: ?[]const u8,
    term: std.process.Child.Term,
    duration_ms: i64,
) void {
    const exit = termExitCode(term);
    const signal = termSignal(term);
    const site = errors.currentTraceSite();

    if (shell_mode) {
        if (cmd_args.len == 0) return;
        const cmdline = switch (cmd_args[0]) {
            .string => |s| s,
            else => return,
        };

        const owned_args = allocator.alloc([]const u8, cmd_args.len - 1) catch return;
        defer allocator.free(owned_args);

        for (cmd_args[1..], 0..) |arg, i| {
            owned_args[i] = switch (arg) {
                .string => |s| s,
                else => return,
            };
        }

        const payload: ExecTraceEvent = .{
            .shell = true,
            .cwd = cwd,
            .site = site,
            .cmdline = cmdline,
            .args = owned_args,
            .exit = exit,
            .signal = signal,
            .@"duration-ms" = duration_ms,
        };
        writeTraceEvent(payload);
        return;
    }

    var argv_owned: ?[]const []const u8 = null;
    defer if (argv_owned) |buf| allocator.free(buf);

    const argv = argv_for_trace orelse blk: {
        argv_owned = argvFromCmdArgsAlloc(allocator, cmd_args) catch return;
        break :blk argv_owned.?;
    };

    const payload: ExecTraceEvent = .{
        .shell = false,
        .cwd = cwd,
        .site = site,
        .argv = argv,
        .exit = exit,
        .signal = signal,
        .@"duration-ms" = duration_ms,
    };
    writeTraceEvent(payload);
}

fn killSignalFromValue(signal_value: Value) anyerror!u8 {
    return switch (signal_value) {
        .integer => |sig_i64| std.math.cast(u8, sig_i64) orelse return error.InvalidSignal,
        .keyword => |kw| {
            if (std.mem.eql(u8, kw, "term")) return 15;
            if (std.mem.eql(u8, kw, "kill")) return 9;
            if (std.mem.eql(u8, kw, "int")) return 2;
            if (std.mem.eql(u8, kw, "hup")) return 1;
            if (std.mem.eql(u8, kw, "quit")) return 3;
            if (std.mem.eql(u8, kw, "pipe")) return 13;
            if (std.mem.eql(u8, kw, "alrm")) return 14;
            return error.UnknownSignal;
        },
        else => return error.ExpectedSignal,
    };
}

fn builtinKill(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (builtin_mod.os.tag == .windows) return error.KillUnsupported;
    if (args.len < 1 or args.len > 2) return errors.failExpectedArity("kill", 1, 2, args.len);

    const pid_i64 = switch (args[0]) {
        .integer => |v| v,
        else => return error.ExpectedInteger,
    };
    const pid: std.posix.pid_t = std.math.cast(std.posix.pid_t, pid_i64) orelse return error.InvalidPid;

    const sig: u8 = if (args.len == 2) try killSignalFromValue(args[1]) else 15;
    try posixKillChecked(pid, sig);

    return .nil;
}

fn builtinWait(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (builtin_mod.os.tag == .windows) return error.WaitUnsupported;
    if (args.len == 0) {
        const pids = try detached_exec_wait_state.pidsAlloc(allocator);
        defer allocator.free(pids);

        const results = try allocator.alloc(Value, pids.len);
        errdefer {
            for (results) |*result| result.deinit(allocator);
            allocator.free(results);
        }
        for (results) |*result| result.* = .nil;

        for (pids, 0..) |pid, i| {
            const term = detached_exec_wait_state.waitFor(pid) orelse return error.ProcessNotFound;
            results[i] = try waitTermMapValue(allocator, pid, term);
        }

        return .{ .vector = results };
    }

    const items: []const Value = if (args.len == 1) switch (args[0]) {
        .list => |list_items| list_items,
        .vector => |vector_items| vector_items,
        else => args,
    } else args;

    const return_vector: bool = if (args.len == 1) switch (args[0]) {
        .list, .vector => true,
        else => false,
    } else true;

    if (!return_vector) {
        const pid = try waitPidFromValue(items[0]);

        const term = detached_exec_wait_state.waitFor(pid) orelse return error.ProcessNotFound;
        return waitTermMapValue(allocator, pid, term);
    }

    const results = try allocator.alloc(Value, items.len);
    errdefer {
        for (results) |*result| result.deinit(allocator);
        allocator.free(results);
    }
    for (results) |*result| result.* = .nil;

    for (items, 0..) |item, i| {
        const pid = try waitPidFromValue(item);

        const term = detached_exec_wait_state.waitFor(pid) orelse return error.ProcessNotFound;
        results[i] = try waitTermMapValue(allocator, pid, term);
    }

    return .{ .vector = results };
}

fn waitPidFromValue(value: Value) anyerror!std.process.Child.Id {
    const pid_i64 = switch (value) {
        .integer => |v| v,
        else => return error.ExpectedInteger,
    };
    return std.math.cast(std.process.Child.Id, pid_i64) orelse return error.InvalidPid;
}

fn waitTermMapValue(
    allocator: std.mem.Allocator,
    pid: std.process.Child.Id,
    term: std.process.Child.Term,
) anyerror!Value {
    const entries = try allocator.alloc(MapEntry, 3);
    errdefer {
        for (entries) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }
    for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };

    entries[0] = .{
        .key = try keywordValue(allocator, "pid"),
        .value = .{ .integer = @intCast(pid) },
    };
    entries[1] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = execExitValue(term),
    };
    entries[2] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = execSignalValue(term),
    };

    return .{ .map = entries };
}

fn posixKillChecked(pid: std.posix.pid_t, sig: u8) anyerror!void {
    switch (std.posix.errno(std.posix.system.kill(pid, sig))) {
        .SUCCESS => return,
        .INVAL => return error.InvalidSignal,
        .PERM => return error.PermissionDenied,
        .SRCH => return error.ProcessNotFound,
        else => |err| return std.posix.unexpectedErrno(err),
    }
}

fn pipeExitCode(terms: []const std.process.Child.Term) ?u8 {
    var last_nonzero: ?u8 = null;
    for (terms) |term| {
        const code = switch (term) {
            .Exited => |exit_code| exit_code,
            else => return null,
        };
        if (code != 0) last_nonzero = code;
    }
    return last_nonzero orelse 0;
}

fn pipeSignalCode(terms: []const std.process.Child.Term) ?u32 {
    for (terms) |term| {
        if (termSignal(term)) |sig| return sig;
    }
    return null;
}

fn emitPipeTraceBestEffort(
    allocator: std.mem.Allocator,
    argvs: []const PipeArgv,
    terms: []const std.process.Child.Term,
    cwd: ?[]const u8,
    duration_ms: i64,
) void {
    if (argvs.len != terms.len) return;
    const site = errors.currentTraceSite();

    const stages = allocator.alloc(PipeTraceStage, argvs.len) catch return;
    defer allocator.free(stages);

    for (argvs, 0..) |owned, i| {
        stages[i] = .{
            .argv = owned.argv,
            .exit = termExitCode(terms[i]),
            .signal = termSignal(terms[i]),
        };
    }

    const payload: PipeTraceEvent = .{
        .cwd = cwd,
        .site = site,
        .stages = stages,
        .exit = pipeExitCode(terms),
        .signal = pipeSignalCode(terms),
        .@"duration-ms" = duration_ms,
    };
    writeTraceEvent(payload);
}

fn builtinExec(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (args.len == 0) return errors.failExpectedArity("exec", 1, null, args.len);

    var cwd: ?[]const u8 = activeExecCwd();
    var trace = activeExecTrace();
    var shell_mode = false;
    var capture_shell_state = false;
    var shell_backend_kind: ShellBackendKind = .zsh;
    var shell_backend_overridden = false;
    var shell_rc = false;
    var shell_bin: []const u8 = "zsh";
    var shell_bin_overridden = false;
    var check_exit = true;
    var detach = false;
    var stdout_stream: ExecStream = .capture;
    var stderr_stream: ExecStream = .capture;
    var forward_stdout = false;
    var forward_stderr = false;
    var max_output_bytes: usize = 1024 * 1024;
    var stdin: ExecStdin = .none;
    var stdin_owned: ?[]u8 = null;
    defer if (stdin_owned) |buf| allocator.free(buf);
    const shell_arg0 = "zsh-lisp";

    var env_map: std.process.EnvMap = undefined;
    var has_env_map = false;
    defer if (has_env_map) env_map.deinit();
    try applyExecContextEnv(allocator, active_exec_context, &env_map, &has_env_map);

    var cmd_args: []const Value = args;
    switch (args[0]) {
        .map => |options| {
            cmd_args = args[1..];
            if (cmd_args.len == 0) return errors.failExpectedArity("exec", 1, null, cmd_args.len);
            try applyExecOptions(
                allocator,
                options,
                &cwd,
                &shell_mode,
                &capture_shell_state,
                &shell_backend_kind,
                &shell_backend_overridden,
                &shell_bin,
                &shell_bin_overridden,
                &shell_rc,
                &check_exit,
                &detach,
                &trace,
                &stdout_stream,
                &stderr_stream,
                &max_output_bytes,
                &stdin,
                &stdin_owned,
                &env_map,
                &has_env_map,
            );
        },
        else => {},
    }

    if (detach) {
        if (builtin_mod.os.tag == .windows) return error.DetachUnsupported;
        check_exit = false;
        if (stdout_stream != .inherit and stdout_stream != .ignore) return error.InvalidOptionValue;
        if (stderr_stream != .inherit and stderr_stream != .ignore) return error.InvalidOptionValue;
        const protocol_mode_inherit = active_exec_pipe_protocol_mode and (stdout_stream == .inherit or stderr_stream == .inherit);
        if (protocol_mode_inherit) return error.InvalidOptionValue;
        if (capture_shell_state) return error.InvalidOptionValue;
    }

    if (active_exec_pipe_protocol_mode) {
        forward_stdout = stdout_stream == .inherit;
        forward_stderr = stderr_stream == .inherit;
        if (forward_stdout) stdout_stream = .capture;
        if (forward_stderr) stderr_stream = .capture;
    }

    if (active_exec_stub) |stubs| {
        if (execStubValueFor(stubs, shell_mode, cmd_args)) |stub_value| {
            return execFromStub(
                allocator,
                stub_value,
                check_exit,
                trace,
                shell_mode,
                capture_shell_state,
                cmd_args,
                stdout_stream,
                stderr_stream,
                max_output_bytes,
                cwd,
            );
        }
    }

    const backend: shell_backend.ShellBackend = switch (shell_backend_kind) {
        .zsh => .{ .zsh = .{ .bin = shell_bin, .rc = shell_rc } },
        .bash => .{ .bash = .{ .bin = shell_bin, .rc = shell_rc } },
    };

    var shell_state_capture: ?ExecShellStateCapture = null;
    defer if (shell_state_capture) |*cap| cap.deinit(allocator);

    var cmdline_for_exec: ?[]const u8 = null;
    if (shell_mode) {
        cmdline_for_exec = switch (cmd_args[0]) {
            .string => |s| s,
            else => return error.ExpectedString,
        };
    }

    if (capture_shell_state) {
        if (builtin_mod.os.tag == .windows) return error.InvalidOptionValue;
        const cmdline = cmdline_for_exec orelse return error.InvalidOptionValue;
        shell_state_capture = try ExecShellStateCapture.init(allocator, cmdline);
        cmdline_for_exec = shell_state_capture.?.wrapped_cmdline;
    }

    const argv_len: usize = if (shell_mode) backend.execArgvLen(cmd_args.len - 1) else cmd_args.len;
    const argv = try allocator.alloc([]const u8, argv_len);
    defer allocator.free(argv);

    if (shell_mode) {
        const prefix_len = backend.writeExecPrefix(argv);
        argv[prefix_len] = cmdline_for_exec orelse return error.ExpectedString;
        argv[prefix_len + 1] = shell_arg0;
        for (cmd_args[1..], 0..) |arg, i| {
            argv[prefix_len + 2 + i] = switch (arg) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
        }
    } else {
        for (cmd_args, 0..) |arg, i| {
            argv[i] = switch (arg) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
        }
    }

    var timer = try std.time.Timer.start();

    const stdout_behavior = execStreamChildStdIo(stdout_stream);
    const stderr_behavior = execStreamChildStdIo(stderr_stream);
    const output_piped = stdout_behavior == .Pipe or stderr_behavior == .Pipe;

    var stdout_file: std.fs.File = undefined;
    var has_stdout_file = false;
    defer if (has_stdout_file) stdout_file.close();
    var stderr_file: std.fs.File = undefined;
    var has_stderr_file = false;
    defer if (has_stderr_file) stderr_file.close();

    var stdout_redirect: ?ExecFileRedirect = null;
    var stderr_redirect: ?ExecFileRedirect = null;

    switch (stdout_stream) {
        .file => |redirect| stdout_redirect = redirect,
        else => {},
    }
    switch (stderr_stream) {
        .file => |redirect| stderr_redirect = redirect,
        else => {},
    }

    var shared_redirect_file = false;
    if (stdout_redirect) |stdout_r| {
        if (stderr_redirect) |stderr_r| {
            shared_redirect_file = try redirectsShareFile(allocator, cwd, stdout_r, stderr_r);
        }
    }

    if (stdout_redirect) |redirect| {
        stdout_file = try openRedirectFile(cwd, redirect.path, redirect.append);
        has_stdout_file = true;
    }

    if (stderr_redirect) |redirect| {
        if (!shared_redirect_file) {
            stderr_file = try openRedirectFile(cwd, redirect.path, redirect.append);
            has_stderr_file = true;
        }
    }

    const child_allocator = if (detach) std.heap.page_allocator else allocator;
    var child = std.process.Child.init(argv, child_allocator);
    child.stdin_behavior = if (stdin != .none)
        .Pipe
    else if (stdout_behavior == .Inherit or stderr_behavior == .Inherit)
        .Inherit
    else
        .Ignore;
    child.stdout_behavior = stdout_behavior;
    child.stderr_behavior = stderr_behavior;
    child.cwd = cwd;
    child.env_map = if (has_env_map) &env_map else null;

    try child.spawn();

    var has_stdin_thread = false;
    var stdin_thread_joined = false;
    var stdin_thread: std.Thread = undefined;
    var stdin_writer: StdinWriter = undefined;

    errdefer {
        _ = child.kill() catch {};
        if (has_stdin_thread and !stdin_thread_joined) stdin_thread.join();
        _ = child.wait() catch {};
    }

    if (stdin != .none and output_piped and builtin_mod.single_threaded) return error.StdinUnsupported;

    switch (stdin) {
        .none => {},
        .bytes => |bytes| {
            if (output_piped) {
                var stdin_file = child.stdin orelse return error.ChildStdinUnavailable;
                child.stdin = null;
                errdefer stdin_file.close();

                stdin_writer = .{
                    .dst = stdin_file,
                    .src = .{ .bytes = bytes },
                };

                stdin_thread = try std.Thread.spawn(.{}, StdinWriter.threadMain, .{&stdin_writer});
                has_stdin_thread = true;
            } else if (child.stdin) |*stdin_file| {
                stdin_file.writeAll(bytes) catch |err| {
                    if (err != error.BrokenPipe) return err;
                };
                stdin_file.close();
                child.stdin = null;
            }
        },
        .file => |path| {
            if (output_piped) {
                var stdin_file = child.stdin orelse return error.ChildStdinUnavailable;
                child.stdin = null;
                errdefer stdin_file.close();

                var src_file = try openInputFile(cwd, path);
                errdefer src_file.close();

                stdin_writer = .{
                    .dst = stdin_file,
                    .src = .{ .file = src_file },
                };

                stdin_thread = try std.Thread.spawn(.{}, StdinWriter.threadMain, .{&stdin_writer});
                has_stdin_thread = true;
            } else if (child.stdin) |*stdin_file| {
                var src_file = try openInputFile(cwd, path);
                defer src_file.close();

                var buf: [32 * 1024]u8 = undefined;
                while (true) {
                    const n = try src_file.read(buf[0..]);
                    if (n == 0) break;
                    stdin_file.writeAll(buf[0..n]) catch |err| {
                        if (err != error.BrokenPipe) return err;
                        break;
                    };
                }

                stdin_file.close();
                child.stdin = null;
            }
        },
    }

    if (detach) {
        try child.waitForSpawn();
        const pid = child.id;
        detached_exec_wait_state.register(pid) catch {};
        errdefer detached_exec_wait_state.discard(pid);
        try spawnDetachedWaiter(child);
        child = undefined;

        const duration_ms: i64 = @intCast(timer.read() / std.time.ns_per_ms);
        if (trace) {
            emitExecTraceBestEffort(allocator, shell_mode, cmd_args, if (shell_mode) null else argv, cwd, .{ .Unknown = 0 }, duration_ms);
        }

        const pid_i64: i64 = @intCast(pid);
        const entries = try allocator.alloc(MapEntry, 2);
        errdefer {
            for (entries) |*entry| {
                entry.key.deinit(allocator);
                entry.value.deinit(allocator);
            }
            allocator.free(entries);
        }

        entries[0] = .{
            .key = try keywordValue(allocator, "pid"),
            .value = .{ .integer = pid_i64 },
        };
        entries[1] = .{
            .key = try keywordValue(allocator, "duration-ms"),
            .value = .{ .integer = duration_ms },
        };
        return .{ .map = entries };
    }

    var stdout_bytes: ?[]u8 = null;
    var stderr_bytes: ?[]u8 = null;
    errdefer {
        if (stdout_bytes) |buf| allocator.free(buf);
        if (stderr_bytes) |buf| allocator.free(buf);
    }

    if (output_piped) {
        const has_redirect = stdout_stream == .to_stderr or stderr_stream == .to_stdout;
        if (has_redirect) {
            if (stdout_stream == .to_stderr and stderr_stream == .to_stdout) return error.InvalidOptionValue;

            const stdout_sink = execSinkForStdoutPipe(stdout_stream, stderr_stream);
            const stderr_sink = execSinkForStderrPipe(stdout_stream, stderr_stream);

            const want_capture_stdout = stdout_sink == .capture_stdout or stderr_sink == .capture_stdout;
            const want_capture_stderr = stdout_sink == .capture_stderr or stderr_sink == .capture_stderr;

            var stdout_capture = std.array_list.Managed(u8).init(allocator);
            defer stdout_capture.deinit();
            var stderr_capture = std.array_list.Managed(u8).init(allocator);
            defer stderr_capture.deinit();

            if (stdout_behavior == .Pipe and stderr_behavior == .Pipe) {
                var poller = std.Io.poll(allocator, enum { stdout, stderr }, .{
                    .stdout = child.stdout.?,
                    .stderr = child.stderr.?,
                });
                defer poller.deinit();

                while (try poller.poll()) {
                    const out_r = poller.reader(.stdout);
                    const out_buf = out_r.buffered();
                    if (out_buf.len > 0) {
                        try execWriteSink(
                            stdout_sink,
                            out_buf,
                            &stdout_capture,
                            &stderr_capture,
                            max_output_bytes,
                            &stdout_file,
                            &stderr_file,
                            shared_redirect_file,
                        );
                        out_r.seek = 0;
                        out_r.end = 0;
                    }

                    const err_r = poller.reader(.stderr);
                    const err_buf = err_r.buffered();
                    if (err_buf.len > 0) {
                        try execWriteSink(
                            stderr_sink,
                            err_buf,
                            &stdout_capture,
                            &stderr_capture,
                            max_output_bytes,
                            &stdout_file,
                            &stderr_file,
                            shared_redirect_file,
                        );
                        err_r.seek = 0;
                        err_r.end = 0;
                    }
                }
            } else if (stdout_behavior == .Pipe) {
                var poller = std.Io.poll(allocator, enum { stdout }, .{ .stdout = child.stdout.? });
                defer poller.deinit();

                while (try poller.poll()) {
                    const out_r = poller.reader(.stdout);
                    const out_buf = out_r.buffered();
                    if (out_buf.len > 0) {
                        try execWriteSink(
                            stdout_sink,
                            out_buf,
                            &stdout_capture,
                            &stderr_capture,
                            max_output_bytes,
                            &stdout_file,
                            &stderr_file,
                            shared_redirect_file,
                        );
                        out_r.seek = 0;
                        out_r.end = 0;
                    }
                }
            } else {
                var poller = std.Io.poll(allocator, enum { stderr }, .{ .stderr = child.stderr.? });
                defer poller.deinit();

                while (try poller.poll()) {
                    const err_r = poller.reader(.stderr);
                    const err_buf = err_r.buffered();
                    if (err_buf.len > 0) {
                        try execWriteSink(
                            stderr_sink,
                            err_buf,
                            &stdout_capture,
                            &stderr_capture,
                            max_output_bytes,
                            &stdout_file,
                            &stderr_file,
                            shared_redirect_file,
                        );
                        err_r.seek = 0;
                        err_r.end = 0;
                    }
                }
            }

            if (want_capture_stdout) stdout_bytes = try stdout_capture.toOwnedSlice();
            if (want_capture_stderr) stderr_bytes = try stderr_capture.toOwnedSlice();
        } else if (stdout_behavior == .Pipe and stderr_behavior == .Pipe) {
            var poller = std.Io.poll(allocator, enum { stdout, stderr }, .{
                .stdout = child.stdout.?,
                .stderr = child.stderr.?,
            });
            defer poller.deinit();

            while (try poller.poll()) {
                if (stdout_stream == .capture and poller.reader(.stdout).bufferedLen() > max_output_bytes)
                    return errors.failStdoutStreamTooLong(max_output_bytes);
                if (stderr_stream == .capture and poller.reader(.stderr).bufferedLen() > max_output_bytes)
                    return errors.failStderrStreamTooLong(max_output_bytes);

                if (stdout_redirect) |_| {
                    const r = poller.reader(.stdout);
                    const buf = r.buffered();
                    if (buf.len > 0) {
                        try stdout_file.writeAll(buf);
                        r.seek = 0;
                        r.end = 0;
                    }
                }

                if (stderr_redirect) |_| {
                    const r = poller.reader(.stderr);
                    const buf = r.buffered();
                    if (buf.len > 0) {
                        const file = if (shared_redirect_file) stdout_file else stderr_file;
                        try file.writeAll(buf);
                        r.seek = 0;
                        r.end = 0;
                    }
                }
            }

            if (stdout_stream == .capture) stdout_bytes = try poller.toOwnedSlice(.stdout);
            if (stderr_stream == .capture) stderr_bytes = try poller.toOwnedSlice(.stderr);
        } else if (stdout_behavior == .Pipe) {
            var poller = std.Io.poll(allocator, enum { stdout }, .{ .stdout = child.stdout.? });
            defer poller.deinit();

            while (try poller.poll()) {
                if (stdout_stream == .capture and poller.reader(.stdout).bufferedLen() > max_output_bytes)
                    return errors.failStdoutStreamTooLong(max_output_bytes);

                if (stdout_redirect) |_| {
                    const r = poller.reader(.stdout);
                    const buf = r.buffered();
                    if (buf.len > 0) {
                        try stdout_file.writeAll(buf);
                        r.seek = 0;
                        r.end = 0;
                    }
                }
            }

            if (stdout_stream == .capture) stdout_bytes = try poller.toOwnedSlice(.stdout);
        } else {
            var poller = std.Io.poll(allocator, enum { stderr }, .{ .stderr = child.stderr.? });
            defer poller.deinit();

            while (try poller.poll()) {
                if (stderr_stream == .capture and poller.reader(.stderr).bufferedLen() > max_output_bytes)
                    return errors.failStderrStreamTooLong(max_output_bytes);

                if (stderr_redirect) |_| {
                    const r = poller.reader(.stderr);
                    const buf = r.buffered();
                    if (buf.len > 0) {
                        const file = if (shared_redirect_file) stdout_file else stderr_file;
                        try file.writeAll(buf);
                        r.seek = 0;
                        r.end = 0;
                    }
                }
            }

            if (stderr_stream == .capture) stderr_bytes = try poller.toOwnedSlice(.stderr);
        }
    }

    if (has_stdin_thread) {
        stdin_thread.join();
        stdin_thread_joined = true;
        if (stdin_writer.err) |err| return err;
    }

    const term = try child.wait();
    const duration_ms: i64 = @intCast(timer.read() / std.time.ns_per_ms);

    if (trace) emitExecTraceBestEffort(allocator, shell_mode, cmd_args, if (shell_mode) null else argv, cwd, term, duration_ms);

    if (check_exit) {
        switch (term) {
            .Exited => |code| if (code != 0) {
                if (forward_stdout) {
                    if (stdout_bytes) |buf| try writeBytesToPrintStream(.stdout, buf);
                }
                if (forward_stderr) {
                    if (stderr_bytes) |buf| try writeBytesToPrintStream(.stderr, buf);
                }
                return errors.failExecNonZeroExit(term);
            },
            .Signal, .Stopped => {
                if (forward_stdout) {
                    if (stdout_bytes) |buf| try writeBytesToPrintStream(.stdout, buf);
                }
                if (forward_stderr) {
                    if (stderr_bytes) |buf| try writeBytesToPrintStream(.stderr, buf);
                }
                return errors.failExecSignaled(term);
            },
            else => {
                if (forward_stdout) {
                    if (stdout_bytes) |buf| try writeBytesToPrintStream(.stdout, buf);
                }
                if (forward_stderr) {
                    if (stderr_bytes) |buf| try writeBytesToPrintStream(.stderr, buf);
                }
                return errors.failExecFailed(term);
            },
        }
    }

    const entries_len: usize = if (capture_shell_state) 9 else 7;
    const entries = try allocator.alloc(MapEntry, entries_len);
    var count: usize = 0;
    errdefer {
        for (entries[0..count]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[count] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = execExitValue(term),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = execSignalValue(term),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "duration-ms"),
        .value = .{ .integer = duration_ms },
    };
    count += 1;

    var stdout_b64_owned: ?[]u8 = null;
    errdefer if (stdout_b64_owned) |buf| allocator.free(buf);

    const stdout_str: ?[]u8 = if (stdout_bytes) |buf| if (std.unicode.utf8ValidateSlice(buf)) buf else null else null;
    entries[count] = .{
        .key = try keywordValue(allocator, "out"),
        .value = if (stdout_str) |s| .{ .string = s } else .nil,
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "out-b64"),
        .value = .nil,
    };
    if (stdout_bytes) |buf| {
        const out_b64 = try base64Alloc(allocator, buf);
        stdout_b64_owned = out_b64;
        entries[count].value = .{ .string = out_b64 };
        stdout_b64_owned = null;
    }
    count += 1;

    var stderr_b64_owned: ?[]u8 = null;
    errdefer if (stderr_b64_owned) |buf| allocator.free(buf);

    const stderr_str: ?[]u8 = if (stderr_bytes) |buf| if (std.unicode.utf8ValidateSlice(buf)) buf else null else null;
    entries[count] = .{
        .key = try keywordValue(allocator, "err"),
        .value = if (stderr_str) |s| .{ .string = s } else .nil,
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "err-b64"),
        .value = .nil,
    };
    if (stderr_bytes) |buf| {
        const err_b64 = try base64Alloc(allocator, buf);
        stderr_b64_owned = err_b64;
        entries[count].value = .{ .string = err_b64 };
        stderr_b64_owned = null;
    }
    count += 1;

    if (forward_stdout) {
        if (stdout_bytes) |buf| try writeBytesToPrintStream(.stdout, buf);
    }
    if (forward_stderr) {
        if (stderr_bytes) |buf| try writeBytesToPrintStream(.stderr, buf);
    }

    if (stdout_bytes) |buf| {
        if (stdout_str == null) allocator.free(buf);
    }
    if (stderr_bytes) |buf| {
        if (stderr_str == null) allocator.free(buf);
    }

    if (capture_shell_state) {
        var base_env_owned: ?std.process.EnvMap = null;
        defer if (base_env_owned) |*map| map.deinit();

        const base_env: *const std.process.EnvMap = if (has_env_map) &env_map else blk: {
            base_env_owned = try std.process.getEnvMap(allocator);
            break :blk &base_env_owned.?;
        };

        const cap = shell_state_capture orelse return error.InvalidOptionValue;

        const cwd_value = cap.readCwdValue(allocator);
        entries[count] = .{
            .key = try keywordValue(allocator, "cwd"),
            .value = cwd_value,
        };
        count += 1;

        const env_entries = try cap.readEnvDeltaMapAlloc(allocator, base_env);
        entries[count] = .{
            .key = try keywordValue(allocator, "env"),
            .value = .{ .map = env_entries },
        };
        count += 1;
    }

    return .{ .map = entries };
}

// Detached `exec` would otherwise leak zombie processes on POSIX; reaping in a detached thread
// keeps the parent responsive while ensuring the exit status is collected.
const DetachedExecWaitEntry = struct {
    done: bool = false,
    term: std.process.Child.Term = .{ .Unknown = 0 },
};

const DetachedExecWaitState = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    map: std.AutoHashMapUnmanaged(std.process.Child.Id, DetachedExecWaitEntry) = .{},

    fn pidsAlloc(self: *DetachedExecWaitState, allocator: std.mem.Allocator) std.mem.Allocator.Error![]std.process.Child.Id {
        const pids = blk: {
            self.mutex.lock();
            defer self.mutex.unlock();

            const count = self.map.count();
            const pids_buf = try allocator.alloc(std.process.Child.Id, count);
            var i: usize = 0;
            var it = self.map.iterator();
            while (it.next()) |entry| {
                pids_buf[i] = entry.key_ptr.*;
                i += 1;
            }

            break :blk pids_buf;
        };

        std.sort.insertion(
            std.process.Child.Id,
            pids,
            {},
            struct {
                fn lessThan(_: void, a: std.process.Child.Id, b: std.process.Child.Id) bool {
                    return a < b;
                }
            }.lessThan,
        );

        return pids;
    }

    fn register(self: *DetachedExecWaitState, pid: std.process.Child.Id) std.mem.Allocator.Error!void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.map.getPtr(pid)) |entry| {
            entry.* = .{};
            return;
        }
        try self.map.put(std.heap.page_allocator, pid, .{});
    }

    fn complete(self: *DetachedExecWaitState, pid: std.process.Child.Id, term: std.process.Child.Term) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.map.getPtr(pid)) |entry| {
            entry.done = true;
            entry.term = term;
            self.cond.broadcast();
        }
    }

    fn discard(self: *DetachedExecWaitState, pid: std.process.Child.Id) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        _ = self.map.remove(pid);
    }

    fn waitFor(self: *DetachedExecWaitState, pid: std.process.Child.Id) ?std.process.Child.Term {
        self.mutex.lock();
        defer self.mutex.unlock();

        while (true) {
            const entry = self.map.getPtr(pid) orelse return null;
            if (entry.done) {
                const term = entry.term;
                _ = self.map.remove(pid);
                return term;
            }
            self.cond.wait(&self.mutex);
        }
    }
};

var detached_exec_wait_state: DetachedExecWaitState = .{};

const DetachedWaiter = struct {
    child: std.process.Child,

    fn threadMain(self: *DetachedWaiter) void {
        const pid = self.child.id;
        const term = self.child.wait() catch std.process.Child.Term{ .Unknown = 0 };
        detached_exec_wait_state.complete(pid, term);
        std.heap.page_allocator.destroy(self);
    }
};

fn spawnDetachedWaiter(child: std.process.Child) anyerror!void {
    if (builtin_mod.single_threaded) return error.DetachUnsupported;

    const waiter = try std.heap.page_allocator.create(DetachedWaiter);
    errdefer std.heap.page_allocator.destroy(waiter);
    waiter.* = .{ .child = child };

    var thread = try std.Thread.spawn(.{}, DetachedWaiter.threadMain, .{waiter});
    thread.detach();
}

fn execStubValueFor(stubs: []const MapEntry, shell_mode: bool, cmd_args: []const Value) ?Value {
    var i = stubs.len;
    while (i > 0) {
        i -= 1;
        if (execStubKeyMatches(shell_mode, cmd_args, stubs[i].key)) return stubs[i].value;
    }
    return null;
}

fn execStubKeyMatches(shell_mode: bool, cmd_args: []const Value, key: Value) bool {
    const items = switch (key) {
        .vector => |vec| vec,
        .list => |list_items| list_items,
        else => return false,
    };

    if (shell_mode) {
        if (items.len != cmd_args.len + 1) return false;
        switch (items[0]) {
            .keyword => |kw| if (!std.mem.eql(u8, kw, "shell")) return false,
            else => return false,
        }
        for (cmd_args, 0..) |arg, idx| {
            const want = switch (arg) {
                .string => |s| s,
                else => return false,
            };
            const got = switch (items[idx + 1]) {
                .string => |s| s,
                else => return false,
            };
            if (!std.mem.eql(u8, got, want)) return false;
        }
        return true;
    }

    if (items.len != cmd_args.len) return false;
    for (cmd_args, 0..) |arg, idx| {
        const want = switch (arg) {
            .string => |s| s,
            else => return false,
        };
        const got = switch (items[idx]) {
            .string => |s| s,
            else => return false,
        };
        if (!std.mem.eql(u8, got, want)) return false;
    }
    return true;
}

fn pipeStubValueFor(stubs: []const MapEntry, cmd_args: []const Value) ?Value {
    var i = stubs.len;
    while (i > 0) {
        i -= 1;
        if (pipeStubKeyMatches(cmd_args, stubs[i].key)) return stubs[i].value;
    }
    return null;
}

fn pipeStubStageMatches(cmd_stage: Value, key_stage: Value) bool {
    const cmd_items = switch (cmd_stage) {
        .vector => |items| items,
        .list => |items| items,
        else => return false,
    };
    const key_items = switch (key_stage) {
        .vector => |items| items,
        .list => |items| items,
        else => return false,
    };

    if (cmd_items.len != key_items.len) return false;
    for (cmd_items, 0..) |cmd_item, idx| {
        const cmd_str = switch (cmd_item) {
            .string => |s| s,
            else => return false,
        };
        const key_str = switch (key_items[idx]) {
            .string => |s| s,
            else => return false,
        };
        if (!std.mem.eql(u8, cmd_str, key_str)) return false;
    }
    return true;
}

fn pipeStubKeyMatches(cmd_args: []const Value, key: Value) bool {
    const stages = switch (key) {
        .vector => |items| items,
        .list => |items| items,
        else => return false,
    };

    if (stages.len != cmd_args.len) return false;
    for (cmd_args, 0..) |cmd, idx| {
        if (!pipeStubStageMatches(cmd, stages[idx])) return false;
    }
    return true;
}

fn stubOutputBytes(
    allocator: std.mem.Allocator,
    stub_entries: []const MapEntry,
    text_key: []const u8,
    b64_key: []const u8,
    owned: *?[]u8,
) anyerror![]const u8 {
    if (mapKeywordOptionalString(stub_entries, b64_key)) |encoded| {
        const decoded = base64DecodeAlloc(allocator, encoded) catch |err| switch (err) {
            error.InvalidCharacter, error.InvalidPadding => return error.InvalidOptionValue,
            else => return err,
        };
        owned.* = decoded;
        return decoded;
    }

    if (mapKeywordOptionalString(stub_entries, text_key)) |s| return s;
    return "";
}

fn appendExecStreamEntries(
    allocator: std.mem.Allocator,
    entries: []MapEntry,
    count: *usize,
    stream: ExecStream,
    bytes: []const u8,
    text_key: []const u8,
    b64_key: []const u8,
) anyerror!void {
    if (stream == .capture) {
        var key_text: Value = try keywordValue(allocator, text_key);
        errdefer key_text.deinit(allocator);

        var value_text: Value = .nil;
        errdefer value_text.deinit(allocator);
        if (std.unicode.utf8ValidateSlice(bytes)) {
            value_text = .{ .string = try allocator.dupe(u8, bytes) };
        }

        entries[count.*] = .{ .key = key_text, .value = value_text };
        key_text = .nil;
        value_text = .nil;
        count.* += 1;

        var key_b64: Value = try keywordValue(allocator, b64_key);
        errdefer key_b64.deinit(allocator);

        var value_b64: Value = .{ .string = try base64Alloc(allocator, bytes) };
        errdefer value_b64.deinit(allocator);

        entries[count.*] = .{ .key = key_b64, .value = value_b64 };
        key_b64 = .nil;
        value_b64 = .nil;
        count.* += 1;
        return;
    }

    entries[count.*] = .{
        .key = try keywordValue(allocator, text_key),
        .value = .nil,
    };
    count.* += 1;

    entries[count.*] = .{
        .key = try keywordValue(allocator, b64_key),
        .value = .nil,
    };
    count.* += 1;
}

fn execFromStub(
    allocator: std.mem.Allocator,
    stub_value: Value,
    check_exit: bool,
    trace: bool,
    shell_mode: bool,
    capture_shell_state: bool,
    cmd_args: []const Value,
    stdout_stream: ExecStream,
    stderr_stream: ExecStream,
    max_output_bytes: usize,
    cwd: ?[]const u8,
) anyerror!Value {
    const stub_entries = switch (stub_value) {
        .map => |entries| entries,
        else => return error.ExpectedMap,
    };

    const exit_i64 = mapKeywordOptionalInt(stub_entries, "exit") orelse 0;
    if (exit_i64 < 0 or exit_i64 > 255) return error.InvalidOptionValue;
    const exit_code: u8 = @intCast(exit_i64);

    const signal_i64 = mapKeywordOptionalInt(stub_entries, "signal");
    const signal_code: ?u32 = if (signal_i64) |sig| blk: {
        if (sig < 0) return error.InvalidOptionValue;
        break :blk std.math.cast(u32, sig) orelse return error.InvalidOptionValue;
    } else null;

    const duration_i64 = mapKeywordOptionalInt(stub_entries, "duration-ms") orelse 0;
    if (duration_i64 < 0) return error.InvalidOptionValue;

    var stdout_bytes_owned: ?[]u8 = null;
    defer if (stdout_bytes_owned) |buf| allocator.free(buf);
    const stdout_bytes = try stubOutputBytes(allocator, stub_entries, "out", "out-b64", &stdout_bytes_owned);

    var stderr_bytes_owned: ?[]u8 = null;
    defer if (stderr_bytes_owned) |buf| allocator.free(buf);
    const stderr_bytes = try stubOutputBytes(allocator, stub_entries, "err", "err-b64", &stderr_bytes_owned);

    const term: std.process.Child.Term = if (signal_code) |sig| .{ .Signal = @intCast(sig) } else .{ .Exited = exit_code };

    if (trace) emitExecTraceBestEffort(allocator, shell_mode, cmd_args, null, cwd, term, duration_i64);

    if (check_exit) {
        switch (term) {
            .Exited => |code| if (code != 0) return errors.failExecNonZeroExit(term),
            .Signal, .Stopped => return errors.failExecSignaled(term),
            else => return errors.failExecFailed(term),
        }
    }

    const has_redirect = stdout_stream == .to_stderr or stderr_stream == .to_stdout;
    if (has_redirect and stdout_stream == .to_stderr and stderr_stream == .to_stdout) return error.InvalidOptionValue;

    var stdout_file: std.fs.File = undefined;
    var has_stdout_file = false;
    defer if (has_stdout_file) stdout_file.close();

    var stderr_file: std.fs.File = undefined;
    var has_stderr_file = false;
    defer if (has_stderr_file) stderr_file.close();

    var stdout_redirect: ?ExecFileRedirect = null;
    var stderr_redirect: ?ExecFileRedirect = null;

    switch (stdout_stream) {
        .file => |redirect| stdout_redirect = redirect,
        else => {},
    }
    switch (stderr_stream) {
        .file => |redirect| stderr_redirect = redirect,
        else => {},
    }

    var shared_redirect_file = false;
    if (stdout_redirect) |stdout_r| {
        if (stderr_redirect) |stderr_r| {
            shared_redirect_file = try redirectsShareFile(allocator, cwd, stdout_r, stderr_r);
        }
    }

    if (stdout_redirect) |redirect| {
        stdout_file = try openRedirectFile(cwd, redirect.path, redirect.append);
        has_stdout_file = true;
    }

    if (stderr_redirect) |redirect| {
        if (!shared_redirect_file) {
            stderr_file = try openRedirectFile(cwd, redirect.path, redirect.append);
            has_stderr_file = true;
        }
    }

    var stdout_capture = std.array_list.Managed(u8).init(allocator);
    defer stdout_capture.deinit();
    var stderr_capture = std.array_list.Managed(u8).init(allocator);
    defer stderr_capture.deinit();

    var stdout_captured_owned: ?[]u8 = null;
    defer if (stdout_captured_owned) |buf| allocator.free(buf);
    var stderr_captured_owned: ?[]u8 = null;
    defer if (stderr_captured_owned) |buf| allocator.free(buf);

    const stdout_sink = execSinkForStdoutPipe(stdout_stream, stderr_stream);
    const stderr_sink = execSinkForStderrPipe(stdout_stream, stderr_stream);

    const want_capture_stdout = stdout_sink == .capture_stdout or stderr_sink == .capture_stdout;
    const want_capture_stderr = stdout_sink == .capture_stderr or stderr_sink == .capture_stderr;

    if (has_redirect) {
        try execWriteSinkStub(
            stdout_sink,
            stdout_bytes,
            &stdout_capture,
            &stderr_capture,
            max_output_bytes,
            &stdout_file,
            &stderr_file,
            shared_redirect_file,
        );
        try execWriteSinkStub(
            stderr_sink,
            stderr_bytes,
            &stdout_capture,
            &stderr_capture,
            max_output_bytes,
            &stdout_file,
            &stderr_file,
            shared_redirect_file,
        );

        if (want_capture_stdout) stdout_captured_owned = try stdout_capture.toOwnedSlice();
        if (want_capture_stderr) stderr_captured_owned = try stderr_capture.toOwnedSlice();
    } else {
        if (stdout_redirect != null) try stdout_file.writeAll(stdout_bytes);
        if (stderr_redirect != null) {
            const file: *std.fs.File = if (shared_redirect_file) &stdout_file else &stderr_file;
            try file.writeAll(stderr_bytes);
        }

        if (stdout_stream == .capture and stdout_bytes.len > max_output_bytes)
            return errors.failStdoutStreamTooLong(max_output_bytes);
        if (stderr_stream == .capture and stderr_bytes.len > max_output_bytes)
            return errors.failStderrStreamTooLong(max_output_bytes);
    }

    const entries_len: usize = if (capture_shell_state) 9 else 7;
    const entries = try allocator.alloc(MapEntry, entries_len);
    var count: usize = 0;
    errdefer {
        for (entries[0..count]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[count] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = execExitValue(term),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = execSignalValue(term),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "duration-ms"),
        .value = .{ .integer = duration_i64 },
    };
    count += 1;

    const stdout_out_bytes = if (stdout_captured_owned) |buf| buf else stdout_bytes;
    const stderr_out_bytes = if (stderr_captured_owned) |buf| buf else stderr_bytes;
    try appendExecStreamEntries(allocator, entries, &count, stdout_stream, stdout_out_bytes, "out", "out-b64");
    try appendExecStreamEntries(allocator, entries, &count, stderr_stream, stderr_out_bytes, "err", "err-b64");

    if (capture_shell_state) {
        const cwd_value = mapKeywordValue(stub_entries, "cwd") orelse .nil;
        entries[count] = .{
            .key = try keywordValue(allocator, "cwd"),
            .value = switch (cwd_value) {
                .string => |s| .{ .string = try allocator.dupe(u8, s) },
                .nil => .nil,
                else => return error.ExpectedString,
            },
        };
        count += 1;

        const env_value = mapKeywordValue(stub_entries, "env") orelse .nil;
        var env_out: Value = .nil;
        errdefer env_out.deinit(allocator);
        switch (env_value) {
            .map => env_out = try env_value.clone(allocator),
            .nil => env_out = .{ .map = try allocator.alloc(MapEntry, 0) },
            else => return error.ExpectedMap,
        }

        entries[count] = .{
            .key = try keywordValue(allocator, "env"),
            .value = env_out,
        };
        count += 1;
        env_out = .nil;
    }

    return .{ .map = entries };
}

const PipeArgv = struct {
    argv: []const []const u8,
};

fn termFromStubExitSignal(exit_i64: i64, signal_i64: ?i64) anyerror!std.process.Child.Term {
    if (exit_i64 < 0 or exit_i64 > 255) return error.InvalidOptionValue;
    const exit_code: u8 = @intCast(exit_i64);

    const signal_code: ?u32 = if (signal_i64) |sig| blk: {
        if (sig < 0) return error.InvalidOptionValue;
        break :blk std.math.cast(u32, sig) orelse return error.InvalidOptionValue;
    } else null;

    return if (signal_code) |sig| .{ .Signal = @intCast(sig) } else .{ .Exited = exit_code };
}

fn pipeStubTermFromStageValue(stage_value: Value) anyerror!std.process.Child.Term {
    const stage_entries = switch (stage_value) {
        .map => |entries| entries,
        else => return error.ExpectedMap,
    };

    const exit_i64 = mapKeywordOptionalInt(stage_entries, "exit") orelse 0;
    const signal_i64 = mapKeywordOptionalInt(stage_entries, "signal");
    return termFromStubExitSignal(exit_i64, signal_i64);
}

fn pipeFromStub(
    allocator: std.mem.Allocator,
    stub_value: Value,
    check_exit: bool,
    trace: bool,
    cmd_args: []const Value,
    stdout_stream: ExecStream,
    stderr_stream: ExecStream,
    max_output_bytes: usize,
    cwd: ?[]const u8,
    forward_stdout: bool,
    forward_stderr: bool,
) anyerror!Value {
    const stub_entries = switch (stub_value) {
        .map => |entries| entries,
        else => return error.ExpectedMap,
    };

    const duration_ms = mapKeywordOptionalInt(stub_entries, "duration-ms") orelse 0;
    if (duration_ms < 0) return error.InvalidOptionValue;

    var stdout_bytes_owned: ?[]u8 = null;
    defer if (stdout_bytes_owned) |buf| allocator.free(buf);
    const stdout_bytes = try stubOutputBytes(allocator, stub_entries, "out", "out-b64", &stdout_bytes_owned);

    var stderr_bytes_owned: ?[]u8 = null;
    defer if (stderr_bytes_owned) |buf| allocator.free(buf);
    const stderr_bytes = try stubOutputBytes(allocator, stub_entries, "err", "err-b64", &stderr_bytes_owned);

    const stage_count = cmd_args.len;
    if (stage_count < 2) return errors.failExpectedArity("pipe", 2, null, stage_count);

    const default_exit_i64 = mapKeywordOptionalInt(stub_entries, "exit") orelse 0;
    const default_signal_i64 = mapKeywordOptionalInt(stub_entries, "signal");
    const default_term = try termFromStubExitSignal(default_exit_i64, default_signal_i64);

    const terms = try allocator.alloc(std.process.Child.Term, stage_count);
    defer allocator.free(terms);

    if (mapKeywordValue(stub_entries, "stages")) |stages_value| {
        const stage_values = switch (stages_value) {
            .vector => |items| items,
            .list => |items| items,
            else => return error.ExpectedVector,
        };
        if (stage_values.len != stage_count) return error.InvalidOptionValue;

        for (stage_values, 0..) |stage_value, idx| {
            terms[idx] = try pipeStubTermFromStageValue(stage_value);
        }
    } else {
        for (0..stage_count) |idx| {
            terms[idx] = if (idx + 1 == stage_count) default_term else .{ .Exited = 0 };
        }
    }

    const has_redirect = stdout_stream == .to_stderr or stderr_stream == .to_stdout;
    if (has_redirect and stdout_stream == .to_stderr and stderr_stream == .to_stdout) return error.InvalidOptionValue;

    var stdout_file: std.fs.File = undefined;
    var has_stdout_file = false;
    defer if (has_stdout_file) stdout_file.close();

    var stderr_file: std.fs.File = undefined;
    var has_stderr_file = false;
    defer if (has_stderr_file) stderr_file.close();

    var stdout_redirect: ?ExecFileRedirect = null;
    var stderr_redirect: ?ExecFileRedirect = null;

    switch (stdout_stream) {
        .file => |redirect| stdout_redirect = redirect,
        else => {},
    }
    switch (stderr_stream) {
        .file => |redirect| stderr_redirect = redirect,
        else => {},
    }

    var shared_redirect_file = false;
    if (stdout_redirect) |stdout_r| {
        if (stderr_redirect) |stderr_r| {
            shared_redirect_file = try redirectsShareFile(allocator, cwd, stdout_r, stderr_r);
        }
    }

    if (stdout_redirect) |redirect| {
        stdout_file = try openRedirectFile(cwd, redirect.path, redirect.append);
        has_stdout_file = true;
    }

    if (stderr_redirect) |redirect| {
        if (!shared_redirect_file) {
            stderr_file = try openRedirectFile(cwd, redirect.path, redirect.append);
            has_stderr_file = true;
        }
    }

    var stdout_capture = std.array_list.Managed(u8).init(allocator);
    defer stdout_capture.deinit();
    var stderr_capture = std.array_list.Managed(u8).init(allocator);
    defer stderr_capture.deinit();

    var stdout_captured_owned: ?[]u8 = null;
    defer if (stdout_captured_owned) |buf| allocator.free(buf);
    var stderr_captured_owned: ?[]u8 = null;
    defer if (stderr_captured_owned) |buf| allocator.free(buf);

    const stdout_sink = execSinkForStdoutPipe(stdout_stream, stderr_stream);
    const stderr_sink = execSinkForStderrPipe(stdout_stream, stderr_stream);

    const want_capture_stdout = stdout_sink == .capture_stdout or stderr_sink == .capture_stdout;
    const want_capture_stderr = stdout_sink == .capture_stderr or stderr_sink == .capture_stderr;

    if (has_redirect) {
        try execWriteSinkStub(
            stdout_sink,
            stdout_bytes,
            &stdout_capture,
            &stderr_capture,
            max_output_bytes,
            &stdout_file,
            &stderr_file,
            shared_redirect_file,
        );
        try execWriteSinkStub(
            stderr_sink,
            stderr_bytes,
            &stdout_capture,
            &stderr_capture,
            max_output_bytes,
            &stdout_file,
            &stderr_file,
            shared_redirect_file,
        );

        if (want_capture_stdout) stdout_captured_owned = try stdout_capture.toOwnedSlice();
        if (want_capture_stderr) stderr_captured_owned = try stderr_capture.toOwnedSlice();
    } else {
        if (stdout_redirect != null) try stdout_file.writeAll(stdout_bytes);
        if (stderr_redirect != null) {
            const file: *std.fs.File = if (shared_redirect_file) &stdout_file else &stderr_file;
            try file.writeAll(stderr_bytes);
        }

        if (stdout_stream == .capture and stdout_bytes.len > max_output_bytes)
            return errors.failStdoutStreamTooLong(max_output_bytes);
        if (stderr_stream == .capture and stderr_bytes.len > max_output_bytes)
            return errors.failStderrStreamTooLong(max_output_bytes);
    }

    const stdout_out_bytes = if (stdout_captured_owned) |buf| buf else stdout_bytes;
    const stderr_out_bytes = if (stderr_captured_owned) |buf| buf else stderr_bytes;

    if (trace) {
        const argvs = try allocator.alloc(PipeArgv, stage_count);
        var argvs_built: usize = 0;
        defer {
            for (argvs[0..argvs_built]) |owned| allocator.free(owned.argv);
            allocator.free(argvs);
        }

        for (cmd_args, 0..) |cmd, idx| {
            const argv = try argvFromCommandValue(allocator, cmd);
            argvs[idx] = .{ .argv = argv };
            argvs_built += 1;
        }

        emitPipeTraceBestEffort(allocator, argvs, terms, cwd, duration_ms);
    }

    if (check_exit) {
        if (pipeCheckError(terms)) |err| {
            if (forward_stdout) try writeBytesToPrintStream(.stdout, stdout_out_bytes);
            if (forward_stderr) try writeBytesToPrintStream(.stderr, stderr_out_bytes);
            return err;
        }
    }

    var stages_value = try pipeStagesValue(allocator, terms);
    errdefer stages_value.deinit(allocator);

    const entries = try allocator.alloc(MapEntry, 8);
    var count: usize = 0;
    errdefer {
        for (entries[0..count]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[count] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = pipeExitValue(terms),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = pipeSignalValue(terms),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "duration-ms"),
        .value = .{ .integer = duration_ms },
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "stages"),
        .value = stages_value,
    };
    stages_value = .nil;
    count += 1;

    try appendExecStreamEntries(allocator, entries, &count, stdout_stream, stdout_out_bytes, "out", "out-b64");
    try appendExecStreamEntries(allocator, entries, &count, stderr_stream, stderr_out_bytes, "err", "err-b64");

    if (forward_stdout) try writeBytesToPrintStream(.stdout, stdout_out_bytes);
    if (forward_stderr) try writeBytesToPrintStream(.stderr, stderr_out_bytes);

    return .{ .map = entries };
}

const PipeForwarder = struct {
    src: std.fs.File,
    dst: std.fs.File,
    err: ?anyerror = null,

    fn threadMain(self: *PipeForwarder) void {
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = self.src.read(&buf) catch |err| {
                self.err = err;
                break;
            };
            if (n == 0) break;

            self.dst.writeAll(buf[0..n]) catch |err| {
                if (err != error.BrokenPipe) self.err = err;
                break;
            };
        }

        self.dst.close();
        self.src.close();
    }
};

const PipeDrainer = struct {
    src: std.fs.File,
    redirect: ?std.fs.File,
    capture: bool,
    out: std.array_list.Managed(u8),
    max_capture_bytes: usize,
    capture_total: ?*std.atomic.Value(usize) = null,
    too_long_error: anyerror,
    err: ?anyerror = null,

    fn captureBudget(self: *PipeDrainer, chunk_len: usize) usize {
        if (self.capture_total) |counter| {
            const prev = counter.fetchAdd(chunk_len, .seq_cst);
            if (prev >= self.max_capture_bytes) return 0;
            return @min(chunk_len, self.max_capture_bytes - prev);
        }

        const cur = self.out.items.len;
        if (cur >= self.max_capture_bytes) return 0;
        return @min(chunk_len, self.max_capture_bytes - cur);
    }

    fn threadMain(self: *PipeDrainer) void {
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = self.src.read(&buf) catch |read_err| {
                if (self.err == null) self.err = read_err;
                break;
            };
            if (n == 0) break;

            const chunk = buf[0..n];

            if (self.redirect) |file| {
                file.writeAll(chunk) catch |write_err| {
                    if (self.err == null) self.err = write_err;
                };
            }

            if (!self.capture) continue;

            const allowed = self.captureBudget(chunk.len);

            if (allowed > 0) {
                self.out.appendSlice(chunk[0..allowed]) catch |append_err| {
                    if (self.err == null) self.err = append_err;
                    self.capture = false;
                };
            }

            if (allowed < chunk.len and self.err == null) {
                self.err = self.too_long_error;
            }
        }

        self.src.close();
    }
};

fn argvFromCommandValue(allocator: std.mem.Allocator, cmd: Value) anyerror![]const []const u8 {
    const items = switch (cmd) {
        .vector => |vec| vec,
        .list => |list_items| list_items,
        else => return error.ExpectedVector,
    };
    if (items.len == 0) return errors.failExpectedArity("command", 1, null, items.len);

    const argv = try allocator.alloc([]const u8, items.len);
    errdefer allocator.free(argv);

    for (items, 0..) |item, i| {
        argv[i] = switch (item) {
            .string => |s| s,
            else => return error.ExpectedString,
        };
    }
    return argv;
}

fn pipeExitValue(terms: []const std.process.Child.Term) Value {
    var last_nonzero: ?u8 = null;
    for (terms) |term| {
        const code = switch (term) {
            .Exited => |exit_code| exit_code,
            else => return .nil,
        };
        if (code != 0) last_nonzero = code;
    }
    return .{ .integer = @intCast(last_nonzero orelse 0) };
}

fn pipeSignalValue(terms: []const std.process.Child.Term) Value {
    for (terms) |term| {
        switch (term) {
            .Signal => |sig| return .{ .integer = @intCast(sig) },
            .Stopped => |sig| return .{ .integer = @intCast(sig) },
            else => {},
        }
    }
    return .nil;
}

fn pipeCheckError(terms: []const std.process.Child.Term) ?anyerror {
    var nonzero_term: ?std.process.Child.Term = null;
    var signal_term: ?std.process.Child.Term = null;
    var saw_other = false;

    for (terms) |term| {
        switch (term) {
            .Exited => |code| {
                if (code != 0) nonzero_term = term;
            },
            .Signal, .Stopped => {
                if (signal_term == null) signal_term = term;
            },
            else => saw_other = true,
        }
    }

    if (signal_term) |term| return errors.failExecSignaled(term);
    if (saw_other) return errors.failExecFailed(.{ .Exited = 0 });
    if (nonzero_term) |term| return errors.failExecNonZeroExit(term);
    return null;
}

fn stageResultValue(allocator: std.mem.Allocator, term: std.process.Child.Term) anyerror!Value {
    const entries = try allocator.alloc(MapEntry, 2);
    var count: usize = 0;
    errdefer {
        for (entries[0..count]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[count] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = execExitValue(term),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = execSignalValue(term),
    };
    count += 1;

    return .{ .map = entries };
}

fn pipeStagesValue(allocator: std.mem.Allocator, terms: []const std.process.Child.Term) anyerror!Value {
    const out = try allocator.alloc(Value, terms.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*item| item.deinit(allocator);
        allocator.free(out);
    }

    for (terms) |term| {
        out[i] = try stageResultValue(allocator, term);
        i += 1;
    }

    return .{ .vector = out };
}

fn builtinPipe(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    if (builtin_mod.single_threaded) return error.PipelineUnsupported;
    if (args.len < 2) return errors.failExpectedArity("pipe", 2, null, args.len);

    var cwd: ?[]const u8 = activeExecCwd();
    var trace = activeExecTrace();
    var check_exit = true;
    var stdout_stream: ExecStream = .inherit;
    var stderr_stream: ExecStream = .inherit;
    var forward_stdout = false;
    var forward_stderr = false;
    var max_output_bytes: usize = 1024 * 1024;
    var stdin: ExecStdin = .none;
    var stdin_owned: ?[]u8 = null;
    defer if (stdin_owned) |buf| allocator.free(buf);

    var env_map: std.process.EnvMap = undefined;
    var has_env_map = false;
    defer if (has_env_map) env_map.deinit();
    try applyExecContextEnv(allocator, active_exec_context, &env_map, &has_env_map);

    var cmd_args: []const Value = args;
    switch (args[0]) {
        .map => |options| {
            cmd_args = args[1..];
            if (cmd_args.len < 2) return errors.failExpectedArity("pipe", 2, null, cmd_args.len);
            try applyPipeOptions(
                allocator,
                options,
                &cwd,
                &check_exit,
                &trace,
                &stdout_stream,
                &stderr_stream,
                &max_output_bytes,
                &stdin,
                &stdin_owned,
                &env_map,
                &has_env_map,
            );
        },
        else => {},
    }

    if (active_exec_pipe_protocol_mode) {
        forward_stdout = stdout_stream == .inherit;
        forward_stderr = stderr_stream == .inherit;
        if (forward_stdout) stdout_stream = .capture;
        if (forward_stderr) stderr_stream = .capture;
    }

    if (cmd_args.len < 2) return errors.failExpectedArity("pipe", 2, null, cmd_args.len);
    const stage_count = cmd_args.len;

    if (active_pipe_stub) |stubs| {
        if (pipeStubValueFor(stubs, cmd_args)) |stub_value| {
            return pipeFromStub(
                allocator,
                stub_value,
                check_exit,
                trace,
                cmd_args,
                stdout_stream,
                stderr_stream,
                max_output_bytes,
                cwd,
                forward_stdout,
                forward_stderr,
            );
        }
    }

    var timer = try std.time.Timer.start();

    const argvs = try allocator.alloc(PipeArgv, stage_count);
    var argvs_built: usize = 0;
    defer {
        for (argvs[0..argvs_built]) |owned| allocator.free(owned.argv);
        allocator.free(argvs);
    }

    for (cmd_args, 0..) |cmd, idx| {
        const argv = try argvFromCommandValue(allocator, cmd);
        argvs[idx] = .{ .argv = argv };
        argvs_built += 1;
    }

    const stdout_behavior_last = execStreamChildStdIo(stdout_stream);
    const stderr_behavior_all = execStreamChildStdIo(stderr_stream);
    const output_inherits = stdout_behavior_last == .Inherit or stderr_behavior_all == .Inherit;

    var stdout_file: std.fs.File = undefined;
    var has_stdout_file = false;
    defer if (has_stdout_file) stdout_file.close();
    var stderr_file: std.fs.File = undefined;
    var has_stderr_file = false;
    defer if (has_stderr_file) stderr_file.close();

    var stdout_redirect: ?ExecFileRedirect = null;
    var stderr_redirect: ?ExecFileRedirect = null;
    switch (stdout_stream) {
        .file => |redirect| stdout_redirect = redirect,
        else => {},
    }
    switch (stderr_stream) {
        .file => |redirect| stderr_redirect = redirect,
        else => {},
    }

    var shared_redirect_file = false;
    if (stdout_redirect) |stdout_r| {
        if (stderr_redirect) |stderr_r| {
            shared_redirect_file = try redirectsShareFile(allocator, cwd, stdout_r, stderr_r);
        }
    }

    if (stdout_redirect) |redirect| {
        stdout_file = try openRedirectFile(cwd, redirect.path, redirect.append);
        has_stdout_file = true;
    }
    if (stderr_redirect) |redirect| {
        if (!shared_redirect_file) {
            stderr_file = try openRedirectFile(cwd, redirect.path, redirect.append);
            has_stderr_file = true;
        }
    }

    var children = try allocator.alloc(std.process.Child, stage_count);
    defer allocator.free(children);

    var spawned: usize = 0;
    errdefer {
        for (children[0..spawned]) |*child| {
            _ = child.kill() catch {};
            _ = child.wait() catch {};
        }
    }

    for (0..stage_count) |idx| {
        children[idx] = std.process.Child.init(argvs[idx].argv, allocator);
        var child = &children[idx];
        child.cwd = cwd;
        child.env_map = if (has_env_map) &env_map else null;

        child.stdin_behavior = if (idx == 0) blk: {
            if (stdin != .none) break :blk .Pipe;
            if (output_inherits) break :blk .Inherit;
            break :blk .Ignore;
        } else .Pipe;

        child.stdout_behavior = if (idx + 1 < stage_count) .Pipe else stdout_behavior_last;
        child.stderr_behavior = stderr_behavior_all;

        try child.spawn();
        spawned += 1;
    }

    const forwarder_count = stage_count - 1;
    const forwarders = try allocator.alloc(PipeForwarder, forwarder_count);
    defer allocator.free(forwarders);
    const forwarder_threads = try allocator.alloc(std.Thread, forwarder_count);
    defer allocator.free(forwarder_threads);

    var forwarders_started: usize = 0;
    var forwarder_threads_joined = false;
    errdefer {
        if (!forwarder_threads_joined) {
            for (forwarder_threads[0..forwarders_started]) |t| t.join();
        }
    }

    for (0..forwarder_count) |idx| {
        const src = children[idx].stdout orelse return error.ChildStdoutUnavailable;
        children[idx].stdout = null;
        const dst = children[idx + 1].stdin orelse return error.ChildStdinUnavailable;
        children[idx + 1].stdin = null;

        forwarders[idx] = .{ .src = src, .dst = dst, .err = null };
        forwarder_threads[idx] = std.Thread.spawn(.{}, PipeForwarder.threadMain, .{&forwarders[idx]}) catch |err| {
            forwarders[idx].dst.close();
            forwarders[idx].src.close();
            return err;
        };
        forwarders_started += 1;
    }

    var stdin_thread_joined = false;
    var has_stdin_thread = false;
    var stdin_thread: std.Thread = undefined;
    var stdin_writer: StdinWriter = undefined;
    errdefer {
        if (has_stdin_thread and !stdin_thread_joined) stdin_thread.join();
    }

    switch (stdin) {
        .none => {},
        .bytes => |bytes| {
            var stdin_file = children[0].stdin orelse return error.ChildStdinUnavailable;
            children[0].stdin = null;
            errdefer stdin_file.close();
            stdin_writer = .{ .dst = stdin_file, .src = .{ .bytes = bytes } };
            stdin_thread = try std.Thread.spawn(.{}, StdinWriter.threadMain, .{&stdin_writer});
            has_stdin_thread = true;
        },
        .file => |path| {
            var stdin_file = children[0].stdin orelse return error.ChildStdinUnavailable;
            children[0].stdin = null;
            errdefer stdin_file.close();

            var src_file = try openInputFile(cwd, path);
            errdefer src_file.close();

            stdin_writer = .{ .dst = stdin_file, .src = .{ .file = src_file } };
            stdin_thread = try std.Thread.spawn(.{}, StdinWriter.threadMain, .{&stdin_writer});
            has_stdin_thread = true;
        },
    }

    var stdout_bytes: ?[]u8 = null;
    var stderr_bytes: ?[]u8 = null;
    errdefer {
        if (stdout_bytes) |buf| allocator.free(buf);
        if (stderr_bytes) |buf| allocator.free(buf);
    }

    const stdout_sink = execSinkForStdoutPipe(stdout_stream, stderr_stream);
    const stderr_sink = execSinkForStderrPipe(stdout_stream, stderr_stream);

    const stdout_capture_target = execCaptureTargetForSink(stdout_sink);
    const stderr_capture_target = execCaptureTargetForSink(stderr_sink);
    const shared_capture_target: ?ExecStreamTarget = if (stdout_capture_target != null and stderr_capture_target != null and stdout_capture_target.? == stderr_capture_target.?)
        stdout_capture_target.?
    else
        null;

    var stdout_capture_total = std.atomic.Value(usize).init(0);
    var stderr_capture_total = std.atomic.Value(usize).init(0);

    var stdout_drainer: PipeDrainer = undefined;
    var has_stdout_drainer = false;
    var stdout_thread_joined = false;
    var stdout_thread: std.Thread = undefined;
    errdefer {
        if (has_stdout_drainer and !stdout_thread_joined) stdout_thread.join();
        if (has_stdout_drainer) stdout_drainer.out.deinit();
    }

    if (children[stage_count - 1].stdout) |stdout_pipe| {
        children[stage_count - 1].stdout = null;

        const redirect_file: ?std.fs.File = execRedirectFileForSink(stdout_sink, &stdout_file, &stderr_file, shared_redirect_file);
        const too_long_error: anyerror = if (stdout_capture_target) |target| switch (target) {
            .stdout => error.StdoutStreamTooLong,
            .stderr => error.StderrStreamTooLong,
        } else error.StdoutStreamTooLong;
        const capture_total: ?*std.atomic.Value(usize) = if (stdout_capture_target != null and shared_capture_target != null and stdout_capture_target.? == shared_capture_target.?) switch (stdout_capture_target.?) {
            .stdout => &stdout_capture_total,
            .stderr => &stderr_capture_total,
        } else null;

        stdout_drainer = .{
            .src = stdout_pipe,
            .redirect = redirect_file,
            .capture = stdout_capture_target != null,
            .out = std.array_list.Managed(u8).init(allocator),
            .max_capture_bytes = max_output_bytes,
            .capture_total = capture_total,
            .too_long_error = too_long_error,
            .err = null,
        };
        stdout_thread = std.Thread.spawn(.{}, PipeDrainer.threadMain, .{&stdout_drainer}) catch |err| {
            stdout_pipe.close();
            stdout_drainer.out.deinit();
            return err;
        };
        has_stdout_drainer = true;
    }

    var stderr_drainers: ?[]PipeDrainer = null;
    var stderr_threads: ?[]std.Thread = null;
    var stderr_started: usize = 0;
    errdefer {
        if (stderr_threads) |threads| {
            for (threads[0..stderr_started]) |t| t.join();
            allocator.free(threads);
        }
        if (stderr_drainers) |drainers| {
            for (drainers[0..stderr_started]) |*d| d.out.deinit();
            allocator.free(drainers);
        }
    }

    if (stderr_behavior_all == .Pipe) {
        const redirect_file: ?std.fs.File = execRedirectFileForSink(stderr_sink, &stdout_file, &stderr_file, shared_redirect_file);
        const too_long_error: anyerror = if (stderr_capture_target) |target| switch (target) {
            .stdout => error.StdoutStreamTooLong,
            .stderr => error.StderrStreamTooLong,
        } else error.StderrStreamTooLong;
        const capture_total: ?*std.atomic.Value(usize) = if (stderr_capture_target) |target| switch (target) {
            .stdout => &stdout_capture_total,
            .stderr => &stderr_capture_total,
        } else null;

        const drainers = try allocator.alloc(PipeDrainer, stage_count);
        const threads = try allocator.alloc(std.Thread, stage_count);
        stderr_drainers = drainers;
        stderr_threads = threads;

        for (0..stage_count) |idx| {
            var stderr_pipe = children[idx].stderr orelse return error.ChildStderrUnavailable;
            children[idx].stderr = null;

            drainers[idx] = .{
                .src = stderr_pipe,
                .redirect = redirect_file,
                .capture = stderr_capture_target != null,
                .out = std.array_list.Managed(u8).init(allocator),
                .max_capture_bytes = max_output_bytes,
                .capture_total = capture_total,
                .too_long_error = too_long_error,
                .err = null,
            };

            threads[idx] = std.Thread.spawn(.{}, PipeDrainer.threadMain, .{&drainers[idx]}) catch |err| {
                stderr_pipe.close();
                drainers[idx].out.deinit();
                return err;
            };
            stderr_started += 1;
        }
    }

    const terms = try allocator.alloc(std.process.Child.Term, stage_count);
    defer allocator.free(terms);
    for (children, 0..) |*child, idx| {
        terms[idx] = try child.wait();
    }

    if (has_stdin_thread) {
        stdin_thread.join();
        stdin_thread_joined = true;
        if (stdin_writer.err) |err| return err;
    }

    for (forwarder_threads[0..forwarders_started]) |t| t.join();
    forwarder_threads_joined = true;
    for (forwarders[0..forwarders_started]) |fwd| {
        if (fwd.err) |err| return err;
    }

    if (has_stdout_drainer) {
        stdout_thread.join();
        stdout_thread_joined = true;
        if (stdout_drainer.err) |err| return pipeDrainerError(max_output_bytes, err);
        if (stdout_capture_target != null) {
            stdout_bytes = try stdout_drainer.out.toOwnedSlice();
        }
        stdout_drainer.out.deinit();
        has_stdout_drainer = false;
    }

    if (stderr_threads) |threads| {
        for (threads[0..stderr_started]) |t| t.join();
        allocator.free(threads);
        stderr_threads = null;
    }

    if (stderr_drainers) |drainers| {
        if (stderr_capture_target != null) {
            var total_len: usize = 0;
            for (drainers) |*d| {
                if (d.err) |err| return pipeDrainerError(max_output_bytes, err);
                total_len += d.out.items.len;
            }

            const combined_buf = try allocator.alloc(u8, total_len);
            stderr_bytes = combined_buf;

            var offset: usize = 0;
            for (drainers) |*d| {
                const slice = d.out.items;
                std.mem.copyForwards(u8, combined_buf[offset..][0..slice.len], slice);
                offset += slice.len;
                d.out.deinit();
            }
        } else {
            for (drainers) |*d| {
                if (d.err) |err| return pipeDrainerError(max_output_bytes, err);
                d.out.deinit();
            }
        }
        allocator.free(drainers);
        stderr_drainers = null;
    }

    if (shared_capture_target) |target| {
        const stdout_buf: []const u8 = if (stdout_bytes) |buf| buf else "";
        const stderr_buf: []const u8 = if (stderr_bytes) |buf| buf else "";
        const combined = try concatBytesAlloc(allocator, stdout_buf, stderr_buf);

        if (stdout_bytes) |buf| allocator.free(buf);
        if (stderr_bytes) |buf| allocator.free(buf);

        if (target == .stdout) {
            stdout_bytes = combined;
            stderr_bytes = null;
        } else {
            stderr_bytes = combined;
            stdout_bytes = null;
        }
    }

    const duration_ms: i64 = @intCast(timer.read() / std.time.ns_per_ms);

    if (trace) emitPipeTraceBestEffort(allocator, argvs, terms, cwd, duration_ms);

    if (check_exit) {
        if (pipeCheckError(terms)) |err| {
            if (forward_stdout) {
                if (stdout_bytes) |buf| try writeBytesToPrintStream(.stdout, buf);
            }
            if (forward_stderr) {
                if (stderr_bytes) |buf| try writeBytesToPrintStream(.stderr, buf);
            }
            return err;
        }
    }

    var stages_value = try pipeStagesValue(allocator, terms);
    errdefer stages_value.deinit(allocator);

    const entries = try allocator.alloc(MapEntry, 8);
    var count: usize = 0;
    errdefer {
        for (entries[0..count]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[count] = .{
        .key = try keywordValue(allocator, "exit"),
        .value = pipeExitValue(terms),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "signal"),
        .value = pipeSignalValue(terms),
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "duration-ms"),
        .value = .{ .integer = duration_ms },
    };
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "stages"),
        .value = stages_value,
    };
    stages_value = .nil;
    count += 1;

    var stdout_b64_owned: ?[]u8 = null;
    errdefer if (stdout_b64_owned) |buf| allocator.free(buf);

    const stdout_for_b64: ?[]const u8 = stdout_bytes;
    const stdout_str: ?[]u8 = if (stdout_bytes) |buf| if (std.unicode.utf8ValidateSlice(buf)) buf else null else null;
    entries[count] = .{
        .key = try keywordValue(allocator, "out"),
        .value = if (stdout_str) |s| .{ .string = s } else .nil,
    };
    if (stdout_str != null) stdout_bytes = null;
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "out-b64"),
        .value = .nil,
    };
    if (stdout_for_b64) |buf| {
        const out_b64 = try base64Alloc(allocator, buf);
        stdout_b64_owned = out_b64;
        entries[count].value = .{ .string = out_b64 };
        stdout_b64_owned = null;
    }
    count += 1;

    var stderr_b64_owned: ?[]u8 = null;
    errdefer if (stderr_b64_owned) |buf| allocator.free(buf);

    const stderr_for_b64: ?[]const u8 = stderr_bytes;
    const stderr_str: ?[]u8 = if (stderr_bytes) |buf| if (std.unicode.utf8ValidateSlice(buf)) buf else null else null;
    entries[count] = .{
        .key = try keywordValue(allocator, "err"),
        .value = if (stderr_str) |s| .{ .string = s } else .nil,
    };
    if (stderr_str != null) stderr_bytes = null;
    count += 1;

    entries[count] = .{
        .key = try keywordValue(allocator, "err-b64"),
        .value = .nil,
    };
    if (stderr_for_b64) |buf| {
        const err_b64 = try base64Alloc(allocator, buf);
        stderr_b64_owned = err_b64;
        entries[count].value = .{ .string = err_b64 };
        stderr_b64_owned = null;
    }
    count += 1;

    if (forward_stdout) {
        if (stdout_for_b64) |buf| try writeBytesToPrintStream(.stdout, buf);
    }
    if (forward_stderr) {
        if (stderr_for_b64) |buf| try writeBytesToPrintStream(.stderr, buf);
    }

    if (stdout_bytes) |buf| allocator.free(buf);
    if (stderr_bytes) |buf| allocator.free(buf);

    return .{ .map = entries };
}

fn applyPipeOptions(
    allocator: std.mem.Allocator,
    options: []const MapEntry,
    cwd: *?[]const u8,
    check_exit: *bool,
    trace: *bool,
    stdout_stream: *ExecStream,
    stderr_stream: *ExecStream,
    max_output_bytes: *usize,
    stdin: *ExecStdin,
    stdin_owned: *?[]u8,
    env_map: *std.process.EnvMap,
    has_env_map: *bool,
) anyerror!void {
    var stdio_set = false;
    var stdio_value: ExecStream = .capture;
    var stdout_set = false;
    var stderr_set = false;
    var stdout_value: ExecStream = .capture;
    var stderr_value: ExecStream = .capture;

    for (options) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => return error.ExpectedKeyword,
        };

        if (std.mem.eql(u8, key, "cwd")) {
            cwd.* = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "check")) {
            check_exit.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "trace")) {
            trace.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "stdio")) {
            const kw = switch (entry.value) {
                .keyword => |out| out,
                else => return error.ExpectedKeyword,
            };
            const stream = execStreamFromKeyword(kw) orelse return error.UnknownOption;
            stdio_set = true;
            stdio_value = stream;
            continue;
        }

        if (std.mem.eql(u8, key, "stdout")) {
            stdout_set = true;
            stdout_value = try execStreamFromValueForKey("stdout", entry.value);
            continue;
        }

        if (std.mem.eql(u8, key, "stderr")) {
            stderr_set = true;
            stderr_value = try execStreamFromValueForKey("stderr", entry.value);
            continue;
        }

        if (std.mem.eql(u8, key, "max-output-bytes")) {
            const max_bytes_i64 = switch (entry.value) {
                .integer => |v| v,
                else => return error.ExpectedInteger,
            };
            const max_bytes = std.math.cast(usize, max_bytes_i64) orelse return error.InvalidOptionValue;
            if (max_bytes == 0) return error.InvalidOptionValue;
            max_output_bytes.* = max_bytes;
            continue;
        }

        if (std.mem.eql(u8, key, "stdin")) {
            if (stdin_owned.*) |buf| {
                allocator.free(buf);
                stdin_owned.* = null;
            }

            stdin.* = .{ .bytes = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            } };
            continue;
        }

        if (std.mem.eql(u8, key, "stdin-b64")) {
            if (stdin_owned.*) |buf| allocator.free(buf);
            stdin_owned.* = null;

            const encoded = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };

            const decoded = base64DecodeAlloc(allocator, encoded) catch |err| switch (err) {
                error.InvalidCharacter, error.InvalidPadding => return error.InvalidOptionValue,
                else => return err,
            };
            stdin_owned.* = decoded;
            stdin.* = .{ .bytes = decoded };
            continue;
        }

        if (std.mem.eql(u8, key, "stdin-file")) {
            if (stdin_owned.*) |buf| {
                allocator.free(buf);
                stdin_owned.* = null;
            }

            stdin.* = .{ .file = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            } };
            continue;
        }

        if (std.mem.eql(u8, key, "env")) {
            const env_entries = switch (entry.value) {
                .map => |entries| entries,
                else => return error.ExpectedMap,
            };

            if (!has_env_map.*) {
                env_map.* = try std.process.getEnvMap(allocator);
                has_env_map.* = true;
            }

            for (env_entries) |env_entry| {
                const env_key = try envKeySlice(env_entry.key);
                switch (env_entry.value) {
                    .string => |s| try env_map.put(env_key, s),
                    .nil => env_map.remove(env_key),
                    else => return error.ExpectedString,
                }
            }

            continue;
        }

        return error.UnknownOption;
    }

    if (stdio_set) {
        stdout_stream.* = stdio_value;
        stderr_stream.* = stdio_value;
    }
    if (stdout_set) stdout_stream.* = stdout_value;
    if (stderr_set) stderr_stream.* = stderr_value;
    if (stdout_stream.* == .to_stderr and stderr_stream.* == .to_stdout) return error.InvalidOptionValue;
}

fn applyExecOptions(
    allocator: std.mem.Allocator,
    options: []const MapEntry,
    cwd: *?[]const u8,
    shell_mode: *bool,
    capture_shell_state: *bool,
    shell_backend_kind: *ShellBackendKind,
    shell_backend_overridden: *bool,
    shell_bin: *[]const u8,
    shell_bin_overridden: *bool,
    shell_rc: *bool,
    check_exit: *bool,
    detach: *bool,
    trace: *bool,
    stdout_stream: *ExecStream,
    stderr_stream: *ExecStream,
    max_output_bytes: *usize,
    stdin: *ExecStdin,
    stdin_owned: *?[]u8,
    env_map: *std.process.EnvMap,
    has_env_map: *bool,
) anyerror!void {
    var stdio_set = false;
    var stdio_value: ExecStream = .capture;
    var stdout_set = false;
    var stderr_set = false;
    var stdout_value: ExecStream = .capture;
    var stderr_value: ExecStream = .capture;

    for (options) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => return error.ExpectedKeyword,
        };

        if (std.mem.eql(u8, key, "cwd")) {
            cwd.* = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "shell")) {
            shell_mode.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "capture-shell-state")) {
            capture_shell_state.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "shell-backend")) {
            shell_backend_overridden.* = true;
            const kw = switch (entry.value) {
                .keyword => |out| out,
                else => return error.ExpectedKeyword,
            };
            shell_backend_kind.* = shellBackendKindFromKeyword(kw) orelse return error.InvalidOptionValue;
            if (!shell_bin_overridden.*) {
                shell_bin.* = defaultShellBinForBackend(shell_backend_kind.*);
            }
            continue;
        }

        if (std.mem.eql(u8, key, "shell-bin")) {
            shell_bin.* = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };
            shell_bin_overridden.* = true;
            continue;
        }

        if (std.mem.eql(u8, key, "shell-rc")) {
            shell_rc.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "check")) {
            check_exit.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "detach")) {
            detach.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "trace")) {
            trace.* = switch (entry.value) {
                .boolean => |b| b,
                else => return error.ExpectedBoolean,
            };
            continue;
        }

        if (std.mem.eql(u8, key, "stdio")) {
            const kw = switch (entry.value) {
                .keyword => |out| out,
                else => return error.ExpectedKeyword,
            };
            const stream = execStreamFromKeyword(kw) orelse return error.UnknownOption;
            stdio_set = true;
            stdio_value = stream;
            continue;
        }

        if (std.mem.eql(u8, key, "stdout")) {
            stdout_set = true;
            stdout_value = try execStreamFromValueForKey("stdout", entry.value);
            continue;
        }

        if (std.mem.eql(u8, key, "stderr")) {
            stderr_set = true;
            stderr_value = try execStreamFromValueForKey("stderr", entry.value);
            continue;
        }

        if (std.mem.eql(u8, key, "max-output-bytes")) {
            const max_bytes_i64 = switch (entry.value) {
                .integer => |v| v,
                else => return error.ExpectedInteger,
            };
            const max_bytes = std.math.cast(usize, max_bytes_i64) orelse return error.InvalidOptionValue;
            if (max_bytes == 0) return error.InvalidOptionValue;
            max_output_bytes.* = max_bytes;
            continue;
        }

        if (std.mem.eql(u8, key, "stdin")) {
            if (stdin_owned.*) |buf| {
                allocator.free(buf);
                stdin_owned.* = null;
            }

            stdin.* = .{ .bytes = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            } };
            continue;
        }

        if (std.mem.eql(u8, key, "stdin-b64")) {
            if (stdin_owned.*) |buf| allocator.free(buf);
            stdin_owned.* = null;

            const encoded = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            };

            const decoded = base64DecodeAlloc(allocator, encoded) catch |err| switch (err) {
                error.InvalidCharacter, error.InvalidPadding => return error.InvalidOptionValue,
                else => return err,
            };
            stdin_owned.* = decoded;
            stdin.* = .{ .bytes = decoded };
            continue;
        }

        if (std.mem.eql(u8, key, "stdin-file")) {
            if (stdin_owned.*) |buf| {
                allocator.free(buf);
                stdin_owned.* = null;
            }

            stdin.* = .{ .file = switch (entry.value) {
                .string => |s| s,
                else => return error.ExpectedString,
            } };
            continue;
        }

        if (std.mem.eql(u8, key, "env")) {
            const env_entries = switch (entry.value) {
                .map => |entries| entries,
                else => return error.ExpectedMap,
            };

            if (!has_env_map.*) {
                env_map.* = try std.process.getEnvMap(allocator);
                has_env_map.* = true;
            }

            for (env_entries) |env_entry| {
                const env_key = try envKeySlice(env_entry.key);
                switch (env_entry.value) {
                    .string => |s| try env_map.put(env_key, s),
                    .nil => env_map.remove(env_key),
                    else => return error.ExpectedString,
                }
            }

            continue;
        }

        return error.UnknownOption;
    }

    if (shell_rc.* and !shell_mode.*) return error.InvalidOptionValue;
    if (shell_bin_overridden.* and !shell_mode.*) return error.InvalidOptionValue;
    if (shell_backend_overridden.* and !shell_mode.*) return error.InvalidOptionValue;
    if (capture_shell_state.* and !shell_mode.*) return error.InvalidOptionValue;

    if (stdio_set) {
        stdout_stream.* = stdio_value;
        stderr_stream.* = stdio_value;
    }
    if (stdout_set) stdout_stream.* = stdout_value;
    if (stderr_set) stderr_stream.* = stderr_value;
    if (stdout_stream.* == .to_stderr and stderr_stream.* == .to_stdout) return error.InvalidOptionValue;
}

fn envKeySlice(value: Value) anyerror![]const u8 {
    return switch (value) {
        .string => |s| s,
        .keyword => |kw| kw,
        .symbol => |sym| sym,
        else => error.ExpectedString,
    };
}

fn shellShouldPersistEnvKey(key: []const u8) bool {
    if (std.mem.eql(u8, key, "SHLVL")) return false;
    if (std.mem.eql(u8, key, "_")) return false;
    if (std.mem.eql(u8, key, "PWD")) return false;
    return true;
}

fn shellEnvDeltaEntryLessThan(a: MapEntry, b: MapEntry) bool {
    const a_key = switch (a.key) {
        .keyword => |kw| kw,
        else => "",
    };
    const b_key = switch (b.key) {
        .keyword => |kw| kw,
        else => "",
    };
    return std.mem.lessThan(u8, a_key, b_key);
}

fn shellComputeEnvDeltaMapAlloc(
    scratch_allocator: std.mem.Allocator,
    result_allocator: std.mem.Allocator,
    base_env: *const std.process.EnvMap,
    env_output: []const u8,
) std.mem.Allocator.Error![]MapEntry {
    var current_env = std.process.EnvMap.init(scratch_allocator);
    defer current_env.deinit();

    // Note: `command env` output is newline-separated; values containing newlines won't round-trip.
    var lines = std.mem.splitScalar(u8, env_output, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trimRight(u8, line, "\r");
        if (trimmed.len == 0) continue;
        const idx = std.mem.indexOfScalar(u8, trimmed, '=') orelse continue;
        if (idx == 0) continue;

        const key = trimmed[0..idx];
        if (!shellShouldPersistEnvKey(key)) continue;
        const value = trimmed[idx + 1 ..];
        try current_env.put(key, value);
    }

    var delta = std.array_list.Managed(MapEntry).init(result_allocator);
    errdefer {
        for (delta.items) |*entry| {
            entry.key.deinit(result_allocator);
            entry.value.deinit(result_allocator);
        }
        delta.deinit();
    }

    var current_it = current_env.iterator();
    while (current_it.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;

        const base_value = base_env.get(key);
        if (base_value) |base| {
            if (std.mem.eql(u8, base, value)) continue;
        }

        const key_copy = try result_allocator.dupe(u8, key);
        errdefer result_allocator.free(key_copy);
        const value_copy = try result_allocator.dupe(u8, value);
        errdefer result_allocator.free(value_copy);
        try delta.append(.{
            .key = .{ .keyword = key_copy },
            .value = .{ .string = value_copy },
        });
    }

    var base_it = base_env.iterator();
    while (base_it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!shellShouldPersistEnvKey(key)) continue;
        if (current_env.get(key) != null) continue;

        const key_copy = try result_allocator.dupe(u8, key);
        errdefer result_allocator.free(key_copy);
        try delta.append(.{
            .key = .{ .keyword = key_copy },
            .value = .nil,
        });
    }

    // Insertion sort keeps output stable and avoids relying on std.sort APIs.
    var idx: usize = 1;
    while (idx < delta.items.len) : (idx += 1) {
        var j: usize = idx;
        while (j > 0) : (j -= 1) {
            if (!shellEnvDeltaEntryLessThan(delta.items[j], delta.items[j - 1])) break;
            const tmp = delta.items[j - 1];
            delta.items[j - 1] = delta.items[j];
            delta.items[j] = tmp;
        }
    }

    return try delta.toOwnedSlice();
}

fn getTempDirPathAlloc(allocator: std.mem.Allocator) ![]u8 {
    if (std.process.getEnvVarOwned(allocator, "TMPDIR") catch null) |tmpdir| return tmpdir;
    if (builtin_mod.os.tag == .windows) {
        if (std.process.getEnvVarOwned(allocator, "TEMP") catch null) |tmpdir| return tmpdir;
        if (std.process.getEnvVarOwned(allocator, "TMP") catch null) |tmpdir| return tmpdir;
        return try allocator.dupe(u8, ".");
    }
    return try allocator.dupe(u8, "/tmp");
}

const ExecShellStateCapture = struct {
    tmp_dir: []u8,
    pwd_file_name: []u8,
    pwd_file_path: []u8,
    env_file_name: []u8,
    env_file_path: []u8,
    wrapped_cmdline: []u8,

    fn init(allocator: std.mem.Allocator, cmdline: []const u8) !ExecShellStateCapture {
        var tmp_dir = try getTempDirPathAlloc(allocator);
        errdefer allocator.free(tmp_dir);

        if (!std.fs.path.isAbsolute(tmp_dir)) {
            const tmp_dir_abs = std.fs.cwd().realpathAlloc(allocator, tmp_dir) catch null;
            if (tmp_dir_abs) |abs| {
                allocator.free(tmp_dir);
                tmp_dir = abs;
            }
        }

        var nonce: [8]u8 = undefined;
        std.crypto.random.bytes(&nonce);
        const nonce_hex = std.fmt.bytesToHex(nonce, .lower);

        const pwd_file_name = try std.fmt.allocPrint(allocator, "zsh-lisp-exec-pwd-{s}.txt", .{nonce_hex[0..]});
        errdefer allocator.free(pwd_file_name);

        const env_file_name = try std.fmt.allocPrint(allocator, "zsh-lisp-exec-env-{s}.txt", .{nonce_hex[0..]});
        errdefer allocator.free(env_file_name);

        const pwd_file_path = try std.fs.path.join(allocator, &.{ tmp_dir, pwd_file_name });
        errdefer allocator.free(pwd_file_path);

        const env_file_path = try std.fs.path.join(allocator, &.{ tmp_dir, env_file_name });
        errdefer allocator.free(env_file_path);

        const capture_flags: std.fs.File.CreateFlags = .{
            .truncate = true,
            .exclusive = true,
            .mode = if (builtin_mod.os.tag == .windows) 0 else 0o600,
        };
        {
            var file = try std.fs.createFileAbsolute(pwd_file_path, capture_flags);
            file.close();
        }

        {
            var file = try std.fs.createFileAbsolute(env_file_path, capture_flags);
            file.close();
        }

        var pwd_quoted = std.array_list.Managed(u8).init(allocator);
        defer pwd_quoted.deinit();
        try shellQuoteWrite(pwd_quoted.writer(), pwd_file_path);

        var env_quoted = std.array_list.Managed(u8).init(allocator);
        defer env_quoted.deinit();
        try shellQuoteWrite(env_quoted.writer(), env_file_path);

        const wrapped_cmdline = try std.fmt.allocPrint(
            allocator,
            "{s}\n__zsh_lisp_code=$?\nprintf '%s\\n' \"$PWD\" >| {s}\ncommand env >| {s}\nexit $__zsh_lisp_code\n",
            .{ cmdline, pwd_quoted.items, env_quoted.items },
        );
        errdefer allocator.free(wrapped_cmdline);

        return .{
            .tmp_dir = tmp_dir,
            .pwd_file_name = pwd_file_name,
            .pwd_file_path = pwd_file_path,
            .env_file_name = env_file_name,
            .env_file_path = env_file_path,
            .wrapped_cmdline = wrapped_cmdline,
        };
    }

    fn deinit(self: *ExecShellStateCapture, allocator: std.mem.Allocator) void {
        if (std.fs.openDirAbsolute(self.tmp_dir, .{}) catch null) |dir| {
            var tmp = dir;
            defer tmp.close();
            tmp.deleteFile(self.pwd_file_name) catch {};
            tmp.deleteFile(self.env_file_name) catch {};
        }

        allocator.free(self.wrapped_cmdline);
        allocator.free(self.tmp_dir);
        allocator.free(self.pwd_file_name);
        allocator.free(self.pwd_file_path);
        allocator.free(self.env_file_name);
        allocator.free(self.env_file_path);
    }

    fn readCwdValue(self: ExecShellStateCapture, allocator: std.mem.Allocator) Value {
        var file = std.fs.openFileAbsolute(self.pwd_file_path, .{}) catch return .nil;
        defer file.close();

        const bytes = file.readToEndAlloc(allocator, 64 * 1024) catch return .nil;
        defer allocator.free(bytes);

        const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
        if (trimmed.len == 0) return .nil;
        const owned = allocator.dupe(u8, trimmed) catch return .nil;
        return .{ .string = owned };
    }

    fn readEnvDeltaMapAlloc(
        self: ExecShellStateCapture,
        allocator: std.mem.Allocator,
        base_env: *const std.process.EnvMap,
    ) std.mem.Allocator.Error![]MapEntry {
        var file = std.fs.openFileAbsolute(self.env_file_path, .{}) catch return allocator.alloc(MapEntry, 0);
        defer file.close();

        const bytes = file.readToEndAlloc(allocator, 64 * 1024 * 1024) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return allocator.alloc(MapEntry, 0),
        };
        defer allocator.free(bytes);

        const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
        if (trimmed.len == 0) return allocator.alloc(MapEntry, 0);

        var scratch_arena = std.heap.ArenaAllocator.init(allocator);
        defer scratch_arena.deinit();

        return shellComputeEnvDeltaMapAlloc(scratch_arena.allocator(), allocator, base_env, trimmed);
    }
};

const StdinWriter = struct {
    dst: std.fs.File,
    src: Source,
    err: ?anyerror = null,

    const Source = union(enum) {
        bytes: []const u8,
        file: std.fs.File,
    };

    fn threadMain(self: *StdinWriter) void {
        defer self.dst.close();
        switch (self.src) {
            .bytes => |bytes| {
                self.dst.writeAll(bytes) catch |err| {
                    if (err != error.BrokenPipe) self.err = err;
                };
            },
            .file => |src_file| {
                var src = src_file;
                defer src.close();

                var buf: [32 * 1024]u8 = undefined;
                while (true) {
                    const n = src.read(buf[0..]) catch |err| {
                        self.err = err;
                        break;
                    };
                    if (n == 0) break;
                    self.dst.writeAll(buf[0..n]) catch |err| {
                        if (err != error.BrokenPipe) self.err = err;
                        break;
                    };
                }
            },
        }
    }
};

fn execExitValue(term: std.process.Child.Term) Value {
    return switch (term) {
        .Exited => |code| .{ .integer = @intCast(code) },
        else => .nil,
    };
}

fn execSignalValue(term: std.process.Child.Term) Value {
    return switch (term) {
        .Signal => |sig| .{ .integer = @intCast(sig) },
        .Stopped => |sig| .{ .integer = @intCast(sig) },
        else => .nil,
    };
}

fn builtinIs(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    _ = allocator;
    if (args.len != 1) return errors.failExpectedArity("is", 1, 1, args.len);
    if (isTruthy(args[0])) return .{ .boolean = true };
    return error.AssertionFailed;
}

fn builtinList(allocator: std.mem.Allocator, args: []const Value) anyerror!Value {
    const out = try allocator.alloc(Value, args.len);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |*item| item.deinit(allocator);
        allocator.free(out);
    }
    while (i < args.len) : (i += 1) {
        out[i] = try args[i].clone(allocator);
    }
    return .{ .list = out };
}

fn evalRunTests(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 1 and items.len != 2) return errors.failExpectedArity("run-tests", 0, 1, items.len - 1);

    var options_value: Value = .nil;
    defer options_value.deinit(allocator);

    var filter: ?[]const u8 = null;
    var snapshot_file: ?[]const u8 = null;
    var update_snapshots = false;
    if (items.len == 2) {
        options_value = try eval(allocator, env, items[1]);

        const entries = switch (options_value) {
            .map => |map_entries| map_entries,
            else => return error.ExpectedMap,
        };

        for (entries) |entry| {
            const key = switch (entry.key) {
                .keyword => |kw| kw,
                else => return error.ExpectedKeyword,
            };

            if (std.mem.eql(u8, key, "filter")) {
                filter = switch (entry.value) {
                    .string => |s| s,
                    else => return error.ExpectedString,
                };
                continue;
            }

            if (std.mem.eql(u8, key, "snapshot-file")) {
                snapshot_file = switch (entry.value) {
                    .string => |s| s,
                    else => return error.ExpectedString,
                };
                continue;
            }

            if (std.mem.eql(u8, key, "update-snapshots")) {
                update_snapshots = switch (entry.value) {
                    .boolean => |b| b,
                    else => return error.ExpectedBoolean,
                };
                continue;
            }

            return error.UnknownOption;
        }
    }

    const root = rootEnv(env);

    if (snapshot_file) |snapshot_path| {
        var loaded = try loadSnapshotMapAlloc(allocator, snapshot_path);
        errdefer loaded.deinit(allocator);
        try root.setOwned(snapshots_binding_name, loaded);
        loaded = .nil;

        var snapshot_path_owned: ?[]u8 = try allocator.dupe(u8, snapshot_path);
        errdefer if (snapshot_path_owned) |buf| allocator.free(buf);
        try root.setOwned(snapshot_file_binding_name, .{ .string = snapshot_path_owned.? });
        snapshot_path_owned = null;
        try root.set(update_snapshots_binding_name, .{ .boolean = update_snapshots });
        try root.set(snapshots_used_binding_name, .{ .boolean = false });
    }

    var fixtures = try ownedTestFixtures(allocator, root);
    defer fixtures.deinit(allocator);

    const tests_value = root.get(test_registry_name) orelse {
        const empty_failures = try allocator.alloc(Value, 0);
        const empty_results = try allocator.alloc(Value, 0);
        return makeTestSummary(allocator, 0, 0, 0, empty_failures, empty_results);
    };
    const tests = switch (tests_value) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };

    const snapshot = try allocator.alloc(Value, tests.len);
    var snapshot_len: usize = 0;
    defer {
        for (snapshot[0..snapshot_len]) |*name| name.deinit(allocator);
        allocator.free(snapshot);
    }

    for (tests) |test_name| {
        if (filter) |needle| {
            const sym_name = switch (test_name) {
                .symbol => |sym| sym,
                else => continue,
            };
            if (std.mem.indexOf(u8, sym_name, needle) == null) continue;
        }

        snapshot[snapshot_len] = try test_name.clone(allocator);
        snapshot_len += 1;
    }

    var failures = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (failures.items) |*failure| failure.deinit(allocator);
        failures.deinit();
    }

    var results = std.array_list.Managed(Value).init(allocator);
    errdefer {
        for (results.items) |*result| result.deinit(allocator);
        results.deinit();
    }

    var passed: i64 = 0;
    var failed: i64 = 0;

    for (snapshot[0..snapshot_len]) |test_name| {
        const sym_name = switch (test_name) {
            .symbol => |sym| sym,
            else => {
                failed += 1;
                try appendTestResult(allocator, &results, "<invalid-test>", "InvalidTestName", null);
                try appendFailure(allocator, &failures, "<invalid-test>", "InvalidTestName", null);
                continue;
            },
        };

        const bound = root.get(sym_name) orelse {
            failed += 1;
            try appendTestResult(allocator, &results, sym_name, "UnboundTest", null);
            try appendFailure(allocator, &failures, sym_name, "UnboundTest", null);
            continue;
        };

        const func = switch (bound) {
            .lambda => |ptr| ptr,
            else => {
                failed += 1;
                try appendTestResult(allocator, &results, sym_name, "NotCallable", null);
                try appendFailure(allocator, &failures, sym_name, "NotCallable", null);
                continue;
            },
        };

        var test_err: ?anyerror = null;
        var test_err_message: ?[]u8 = null;
        defer if (test_err_message) |buf| allocator.free(buf);

        if (fixtures.before_each) |callable| {
            callCallable0Discard(allocator, callable) catch |err| {
                test_err = err;
                test_err_message = errorMessageAlloc(allocator, err);
            };
        }

        if (test_err == null) {
            var out = callLambda(allocator, null, func, &.{}) catch |err| blk: {
                test_err = err;
                test_err_message = errorMessageAlloc(allocator, err);
                break :blk .nil;
            };
            out.deinit(allocator);
        }

        if (fixtures.after_each) |callable| {
            callCallable0Discard(allocator, callable) catch |err| {
                if (test_err == null) {
                    test_err = err;
                    test_err_message = errorMessageAlloc(allocator, err);
                }
            };
        }

        if (test_err) |err| {
            failed += 1;
            try appendTestResult(allocator, &results, sym_name, @errorName(err), null);
            try appendFailure(allocator, &failures, sym_name, @errorName(err), test_err_message);
            test_err_message = null;
        } else {
            passed += 1;
            try appendTestResult(allocator, &results, sym_name, null, null);
        }
    }

    if (update_snapshots) {
        if (snapshot_file) |snapshot_path| {
            const used = if (root.get(snapshots_used_binding_name)) |used_value| switch (used_value) {
                .boolean => |b| b,
                else => false,
            } else false;

            if (used) {
                const snapshots_value = root.get(snapshots_binding_name) orelse return error.SnapshotNotConfigured;
                const snapshot_entries = switch (snapshots_value) {
                    .map => |entries| entries,
                    else => return error.ExpectedMap,
                };
                try writeSnapshotFile(allocator, snapshot_path, snapshot_entries);
            }
        }
    }

    const failures_slice = try failures.toOwnedSlice();
    const results_slice = try results.toOwnedSlice();
    return makeTestSummary(allocator, @intCast(snapshot_len), passed, failed, failures_slice, results_slice);
}

fn makeTestSummary(
    allocator: std.mem.Allocator,
    total: i64,
    passed: i64,
    failed: i64,
    failures: []Value,
    results: []Value,
) anyerror!Value {
    var failures_owned: ?[]Value = failures;
    errdefer if (failures_owned) |slice| {
        for (slice) |*failure| failure.deinit(allocator);
        allocator.free(slice);
    };

    var results_owned: ?[]Value = results;
    errdefer if (results_owned) |slice| {
        for (slice) |*result| result.deinit(allocator);
        allocator.free(slice);
    };

    const entries = try allocator.alloc(MapEntry, 5);
    var i: usize = 0;
    errdefer {
        for (entries[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[i] = .{
        .key = try keywordValue(allocator, "total"),
        .value = .{ .integer = total },
    };
    i += 1;

    entries[i] = .{
        .key = try keywordValue(allocator, "passed"),
        .value = .{ .integer = passed },
    };
    i += 1;

    entries[i] = .{
        .key = try keywordValue(allocator, "failed"),
        .value = .{ .integer = failed },
    };
    i += 1;

    entries[i] = .{
        .key = try keywordValue(allocator, "failures"),
        .value = .{ .vector = failures_owned.? },
    };
    failures_owned = null;
    i += 1;

    entries[i] = .{
        .key = try keywordValue(allocator, "results"),
        .value = .{ .vector = results_owned.? },
    };
    results_owned = null;
    i += 1;

    return .{ .map = entries };
}

fn appendFailure(
    allocator: std.mem.Allocator,
    failures: *std.array_list.Managed(Value),
    name: []const u8,
    err_name: []const u8,
    message_owned: ?[]u8,
) anyerror!void {
    try appendTestResult(allocator, failures, name, err_name, message_owned);
}

fn makeTestResultMap(
    allocator: std.mem.Allocator,
    name: []const u8,
    err_name: ?[]const u8,
    message_owned: ?[]u8,
) anyerror!Value {
    var message = message_owned;
    errdefer if (message) |buf| allocator.free(buf);

    const entries_len: usize = if (message != null) 3 else 2;
    const entries = try allocator.alloc(MapEntry, entries_len);
    var i: usize = 0;
    errdefer {
        for (entries[0..i]) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }

    entries[i] = .{
        .key = try keywordValue(allocator, "name"),
        .value = try symbolValue(allocator, name),
    };
    i += 1;

    entries[i] = .{
        .key = try keywordValue(allocator, "error"),
        .value = if (err_name) |err| try stringValue(allocator, err) else .nil,
    };
    i += 1;

    if (message) |buf| {
        entries[i] = .{
            .key = try keywordValue(allocator, "message"),
            .value = .{ .string = buf },
        };
        message = null;
        i += 1;
    }

    return .{ .map = entries };
}

fn appendTestResult(
    allocator: std.mem.Allocator,
    results: *std.array_list.Managed(Value),
    name: []const u8,
    err_name: ?[]const u8,
    message_owned: ?[]u8,
) anyerror!void {
    var result = try makeTestResultMap(allocator, name, err_name, message_owned);
    errdefer result.deinit(allocator);
    try results.append(result);
}

fn errorMessageAlloc(allocator: std.mem.Allocator, err: anyerror) ?[]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    errors.writeError(out.writer(), err) catch return null;

    return out.toOwnedSlice() catch return null;
}

fn keywordValue(allocator: std.mem.Allocator, name: []const u8) anyerror!Value {
    return .{ .keyword = try allocator.dupe(u8, name) };
}

fn symbolValue(allocator: std.mem.Allocator, name: []const u8) anyerror!Value {
    return .{ .symbol = try allocator.dupe(u8, name) };
}

fn stringValue(allocator: std.mem.Allocator, bytes: []const u8) anyerror!Value {
    return .{ .string = try allocator.dupe(u8, bytes) };
}

fn base64Alloc(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const size = encoder.calcSize(bytes.len);
    const buf = try allocator.alloc(u8, size);
    _ = encoder.encode(buf, bytes);
    return buf;
}

fn base64DecodeAlloc(allocator: std.mem.Allocator, encoded: []const u8) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const decoded_size = try decoder.calcSizeForSlice(encoded);
    const buf = try allocator.alloc(u8, decoded_size);
    errdefer allocator.free(buf);
    try decoder.decode(buf, encoded);
    return buf;
}

fn rootEnv(env: *Env) *Env {
    var current = env;
    while (current.parent) |parent| current = parent;
    return current;
}

fn registerTest(allocator: std.mem.Allocator, root: *Env, name: []const u8) anyerror!void {
    const maybe_tests = root.get(test_registry_name);
    if (maybe_tests) |tests_value| {
        const tests = switch (tests_value) {
            .vector => |vec| vec,
            else => return error.ExpectedVector,
        };

        for (tests) |test_name| {
            if (isSymbol(test_name, name)) return;
        }

        const out = try allocator.alloc(Value, tests.len + 1);
        var i: usize = 0;
        errdefer {
            for (out[0..i]) |*item| item.deinit(allocator);
            allocator.free(out);
        }

        for (tests) |test_name| {
            out[i] = try test_name.clone(allocator);
            i += 1;
        }
        out[i] = try symbolValue(allocator, name);
        i += 1;

        try root.setOwned(test_registry_name, .{ .vector = out });
        return;
    }

    const out = try allocator.alloc(Value, 1);
    out[0] = try symbolValue(allocator, name);
    errdefer {
        out[0].deinit(allocator);
        allocator.free(out);
    }
    try root.setOwned(test_registry_name, .{ .vector = out });
}

fn evalOne(allocator: std.mem.Allocator, env: *Env, input: []const u8) anyerror!Value {
    var ast = try @import("reader.zig").readOne(allocator, input);
    defer ast.deinit(allocator);
    return eval(allocator, env, ast);
}

fn mapKeywordValue(entries: []const MapEntry, key: []const u8) ?Value {
    for (entries) |entry| {
        const kw = switch (entry.key) {
            .keyword => |name| name,
            else => continue,
        };
        if (std.mem.eql(u8, kw, key)) return entry.value;
    }
    return null;
}

fn mapKeywordOptionalInt(entries: []const MapEntry, key: []const u8) ?i64 {
    const value = mapKeywordValue(entries, key) orelse return null;
    return switch (value) {
        .integer => |v| v,
        .nil => null,
        else => null,
    };
}

fn mapKeywordInt(entries: []const MapEntry, key: []const u8) ?i64 {
    const value = mapKeywordValue(entries, key) orelse return null;
    return switch (value) {
        .integer => |v| v,
        else => null,
    };
}

fn mapKeywordOptionalString(entries: []const MapEntry, key: []const u8) ?[]const u8 {
    const value = mapKeywordValue(entries, key) orelse return null;
    return switch (value) {
        .string => |s| s,
        .nil => null,
        else => null,
    };
}

fn mapKeywordString(entries: []const MapEntry, key: []const u8) ?[]const u8 {
    const value = mapKeywordValue(entries, key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn mapKeywordVector(entries: []const MapEntry, key: []const u8) ?[]const Value {
    const value = mapKeywordValue(entries, key) orelse return null;
    return switch (value) {
        .vector => |vec| vec,
        .nil => null,
        else => null,
    };
}

test "eval supports quote, arithmetic, and let*" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "'a");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .symbol);
        try std.testing.expect(std.mem.eql(u8, out.symbol, "a"));
    }

    {
        var out = try evalOne(allocator, env, "(+ 1 2 3)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [a 1 b 2] (+ a b))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }
}

test "eval supports set!" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(do (def! x 1) (set! x 2) x)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [x 1] (do (set! x 2) x))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(do (ns foo) (def! x 1) (set! x 2) x)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    try std.testing.expectError(error.UnboundSymbol, evalOne(allocator, env, "(set! y 1)"));
}

test "initCoreEnv defines *args* as empty vector" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "*args*");
    defer out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(out) == .vector);
    try std.testing.expectEqual(@as(usize, 0), out.vector.len);
}

test "initCoreEnv loads prelude helpers" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const builtin = @import("builtin");

    {
        var out = try evalOne(allocator, env, "(inc 1)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(dec 2)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(not nil)");
        defer out.deinit(allocator);
        try std.testing.expect(out.boolean);
    }

    if (builtin.os.tag != .windows and !builtin.single_threaded) {
        var out = try evalOne(allocator, env, "(exec-parallel [[\"true\"] [\"true\"]])");
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 2), out.vector.len);

        for (out.vector) |item| {
            try std.testing.expect(std.meta.activeTag(item) == .map);
            try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(item.map, "exit"));
            try std.testing.expect(mapKeywordOptionalInt(item.map, "signal") == null);
        }
    }
}

test "str concatenates values into a string" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(str)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(str nil \"a\" 1 'b)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("a1b", out.string);
    }
}

test "pr-str renders values into a string" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(pr-str)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(pr-str \"a\" 1 'b)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("\"a\" 1 b", out.string);
    }
}

test "pr-str prints maps and sets in canonical order" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(pr-str {:b 2 :a 1})");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{:a 1 :b 2}", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(pr-str (assoc nil :b 2 :a 1))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{:a 1 :b 2}", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(pr-str #{2 1})");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("#{1 2}", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(pr-str (conj #{} 2 1))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("#{1 2}", out.string);
    }
}

test "string/split splits strings by a delimiter" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(string/split \"a,b,c\" \",\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 3), out.vector.len);
        try std.testing.expect(std.meta.activeTag(out.vector[0]) == .string);
        try std.testing.expect(std.meta.activeTag(out.vector[1]) == .string);
        try std.testing.expect(std.meta.activeTag(out.vector[2]) == .string);
        try std.testing.expectEqualStrings("a", out.vector[0].string);
        try std.testing.expectEqualStrings("b", out.vector[1].string);
        try std.testing.expectEqualStrings("c", out.vector[2].string);
    }

    {
        var out = try evalOne(allocator, env, "(string/split \"a,,b\" \",\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 3), out.vector.len);
        try std.testing.expect(std.meta.activeTag(out.vector[0]) == .string);
        try std.testing.expect(std.meta.activeTag(out.vector[1]) == .string);
        try std.testing.expect(std.meta.activeTag(out.vector[2]) == .string);
        try std.testing.expectEqualStrings("a", out.vector[0].string);
        try std.testing.expectEqualStrings("", out.vector[1].string);
        try std.testing.expectEqualStrings("b", out.vector[2].string);
    }

    {
        var out = try evalOne(allocator, env, "(string/split \"abc\" \",\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 1), out.vector.len);
        try std.testing.expect(std.meta.activeTag(out.vector[0]) == .string);
        try std.testing.expectEqualStrings("abc", out.vector[0].string);
    }

    try std.testing.expectError(error.InvalidSplitDelimiter, evalOne(allocator, env, "(string/split \"a\" \"\")"));
}

test "string/join joins values with a delimiter" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(string/join \",\" [\"a\" \"b\" \"c\"])");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("a,b,c", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(string/join [\"a\" \"b\" \"c\"])");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("abc", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(string/join \",\" (list 1 nil 2))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("1,,2", out.string);
    }
}

test "shell/quote returns a single shell token" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(shell/quote \"\")");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("''", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/quote nil)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("''", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/quote \"hello world\")");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("'hello world'", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/quote \"a'b\")");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("'a'\"'\"'b'", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/quote 123)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("'123'", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/quote :k)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("':k'", out.string);
    }
}

test "shell/template builds a shell commandline from a template and args" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(shell/template \"echo {}\" \"hi\")");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("echo 'hi'", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/template \"echo {} {}\" 1 :k)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("echo '1' ':k'", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(shell/template \"{{}}\")");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{}", out.string);
    }

    try std.testing.expectError(error.ShellTemplateArityMismatch, evalOne(allocator, env, "(shell/template \"{}\" \"a\" \"b\")"));
    try std.testing.expectError(error.ShellTemplateArityMismatch, evalOne(allocator, env, "(shell/template \"{}\")"));
    try std.testing.expectError(error.InvalidShellTemplate, evalOne(allocator, env, "(shell/template \"{\")"));
    try std.testing.expectError(error.InvalidShellTemplate, evalOne(allocator, env, "(shell/template \"}\")"));
}

test "print and println write to stdout and return nil" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var stdout = std.io.Writer.Allocating.init(allocator);
        defer stdout.deinit();
        var stderr = std.io.Writer.Allocating.init(allocator);
        defer stderr.deinit();

        const prev_out = setStdoutWriter(&stdout.writer);
        defer _ = setStdoutWriter(prev_out);
        const prev_err = setStderrWriter(&stderr.writer);
        defer _ = setStderrWriter(prev_err);

        var out = try evalOne(allocator, env, "(print \"hello\" 1 :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
        try std.testing.expectEqualStrings("hello 1 :a", stdout.written());
    }

    {
        var stdout = std.io.Writer.Allocating.init(allocator);
        defer stdout.deinit();
        var stderr = std.io.Writer.Allocating.init(allocator);
        defer stderr.deinit();

        const prev_out = setStdoutWriter(&stdout.writer);
        defer _ = setStdoutWriter(prev_out);
        const prev_err = setStderrWriter(&stderr.writer);
        defer _ = setStderrWriter(prev_err);

        var out = try evalOne(allocator, env, "(println \"hello\" 1 :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
        try std.testing.expectEqualStrings("hello 1 :a\n", stdout.written());
    }
}

test "eprint and eprintln write to stderr and return nil" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var stdout = std.io.Writer.Allocating.init(allocator);
        defer stdout.deinit();
        var stderr = std.io.Writer.Allocating.init(allocator);
        defer stderr.deinit();

        const prev_out = setStdoutWriter(&stdout.writer);
        defer _ = setStdoutWriter(prev_out);
        const prev_err = setStderrWriter(&stderr.writer);
        defer _ = setStderrWriter(prev_err);

        var out = try evalOne(allocator, env, "(eprint \"hello\" 1 :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
        try std.testing.expectEqualStrings("hello 1 :a", stderr.written());
    }

    {
        var stdout = std.io.Writer.Allocating.init(allocator);
        defer stdout.deinit();
        var stderr = std.io.Writer.Allocating.init(allocator);
        defer stderr.deinit();

        const prev_out = setStdoutWriter(&stdout.writer);
        defer _ = setStdoutWriter(prev_out);
        const prev_err = setStderrWriter(&stderr.writer);
        defer _ = setStderrWriter(prev_err);

        var out = try evalOne(allocator, env, "(eprintln \"hello\" 1 :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
        try std.testing.expectEqualStrings("hello 1 :a\n", stderr.written());
    }
}

test "json/parse parses JSON into core values" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(get (json/parse \"{\\\"a\\\": 1}\") \"a\")");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get (json/parse \"{\\\"f\\\": 1.5}\") \"f\")");
        defer out.deinit(allocator);
        try std.testing.expectApproxEqAbs(@as(f64, 1.5), out.float, 0.000001);
    }

    {
        var out = try evalOne(
            allocator,
            env,
            "(get (json/parse \"{\\\"xs\\\": [1, 2, 3]}\") \"xs\")",
        );
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 3), out.vector.len);
        try std.testing.expectEqual(@as(i64, 1), out.vector[0].integer);
        try std.testing.expectEqual(@as(i64, 2), out.vector[1].integer);
        try std.testing.expectEqual(@as(i64, 3), out.vector[2].integer);
    }

    {
        var out = try evalOne(allocator, env, "(pr-str (json/parse \"{\\\"b\\\": 2, \\\"a\\\": 1}\"))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{\"a\" 1 \"b\" 2}", out.string);
    }
}

test "json/stringify serializes core values to JSON" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(json/stringify {:b true :a 1})");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{\"a\":1,\"b\":true}", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(json/stringify {:status :ok})");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{\"status\":\"ok\"}", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(json/stringify [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("[1,2,3]", out.string);
    }

    {
        var out = try evalOne(allocator, env, "(json/stringify (json/parse \"{\\\"a\\\": 1, \\\"b\\\": [2]}\"))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("{\"a\":1,\"b\":[2]}", out.string);
    }
}

test "collection builtins: count/first/rest/nth/get/assoc/dissoc" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(count nil)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count (list 1 2 3))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count {:a 1 :b 2})");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count #{1 2 3})");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count \"hi\")");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(first nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(first [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(first (list 1 2 3))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(rest nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 0), out.list.len);
    }

    {
        var out = try evalOne(allocator, env, "(rest [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 2), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 3), out.list[1].integer);
    }

    {
        var out = try evalOne(allocator, env, "(nth [1 2 3] 1)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(nth [1 2 3] 99 nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    try std.testing.expectError(error.IndexOutOfBounds, evalOne(allocator, env, "(nth [1 2 3] 99)"));

    {
        var out = try evalOne(allocator, env, "(get {:a 1 :b 2} :a)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get {:a 1 :b 2} :c)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(get {:a 1 :b 2} :c 123)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 123), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get (list 1 2) 0)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get [1 2] 1)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get (assoc nil :a 1) :a)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(get (assoc {:a 1} :a 2) :a)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count (assoc {:a 1} :a 2))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    try std.testing.expectError(error.ExpectedEvenKeyValues, evalOne(allocator, env, "(assoc {:a 1} :b 2 :c)"));

    {
        var out = try evalOne(allocator, env, "(get (dissoc {:a 1 :b 2} :a) :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(get (dissoc {:a 1 :b 2} :a) :b)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(count (dissoc {:a 1 :b 2} :a))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(dissoc nil :a)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(let* [m {:a 1 :b 2} m2 (assoc m :a 99)] (= m {:a 1 :b 2}))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var out = try evalOne(allocator, env, "(let* [m {:a 1 :b 2} m2 (dissoc m :a)] (= m {:a 1 :b 2}))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }
}

test "collection builtins: conj" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(conj [1 2] 3 4)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 4), out.vector.len);
        try std.testing.expectEqual(@as(i64, 1), out.vector[0].integer);
        try std.testing.expectEqual(@as(i64, 2), out.vector[1].integer);
        try std.testing.expectEqual(@as(i64, 3), out.vector[2].integer);
        try std.testing.expectEqual(@as(i64, 4), out.vector[3].integer);
    }

    {
        var out = try evalOne(allocator, env, "(conj (list 1 2) 3 4)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 4), out.list.len);
        try std.testing.expectEqual(@as(i64, 4), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 3), out.list[1].integer);
        try std.testing.expectEqual(@as(i64, 1), out.list[2].integer);
        try std.testing.expectEqual(@as(i64, 2), out.list[3].integer);
    }

    {
        var out = try evalOne(allocator, env, "(conj nil 1 2)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 2), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 1), out.list[1].integer);
    }

    {
        var out = try evalOne(allocator, env, "(conj #{1 2} 2 3)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .set);
        try std.testing.expectEqual(@as(usize, 3), out.set.len);
        var expected_items = [_]Value{ .{ .integer = 1 }, .{ .integer = 2 }, .{ .integer = 3 } };
        try std.testing.expect(Value.eql(out, .{ .set = expected_items[0..] }));
    }

    {
        var out = try evalOne(allocator, env, "(let* [v [1 2] v2 (conj v 3)] (= v [1 2]))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var out = try evalOne(allocator, env, "(let* [l (list 1 2) l2 (conj l 3)] (= l (list 1 2)))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var out = try evalOne(allocator, env, "(let* [s #{1 2} s2 (conj s 3)] (= s #{1 2}))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    try std.testing.expectError(error.ExpectedCollection, evalOne(allocator, env, "(conj 1 2)"));
}

test "collection builtins: map" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(def! inc (fn* [x] (+ x 1)))");
        defer out.deinit(allocator);
    }

    {
        var out = try evalOne(allocator, env, "(map inc [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 3), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 3), out.list[1].integer);
        try std.testing.expectEqual(@as(i64, 4), out.list[2].integer);
    }

    {
        var out = try evalOne(allocator, env, "(map inc (list 1 2 3))");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 3), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 3), out.list[1].integer);
        try std.testing.expectEqual(@as(i64, 4), out.list[2].integer);
    }

    {
        var out = try evalOne(allocator, env, "(map inc nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 0), out.list.len);
    }

    try std.testing.expectError(error.NotCallable, evalOne(allocator, env, "(map 1 [1])"));
    try std.testing.expectError(error.ExpectedSequence, evalOne(allocator, env, "(map inc {:a 1})"));
}

test "collection builtins: filter" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(def! is2 (fn* [x] (= x 2)))");
        defer out.deinit(allocator);
    }

    {
        var out = try evalOne(allocator, env, "(filter is2 [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 1), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
    }

    {
        var out = try evalOne(allocator, env, "(filter is2 (list 1 2 3))");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 1), out.list.len);
        try std.testing.expectEqual(@as(i64, 2), out.list[0].integer);
    }

    {
        var out = try evalOne(allocator, env, "(filter is2 nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 0), out.list.len);
    }

    try std.testing.expectError(error.NotCallable, evalOne(allocator, env, "(filter 1 [1])"));
    try std.testing.expectError(error.ExpectedSequence, evalOne(allocator, env, "(filter is2 {:a 1})"));
}

test "collection builtins: reduce" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(reduce + [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce + (list 1 2 3))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce + [])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce + nil)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce + 10 [])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 10), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce + [42])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(reduce (fn* [a b] (+ a b)) 10 [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 16), out.integer);
    }

    try std.testing.expectError(error.NotCallable, evalOne(allocator, env, "(reduce 1 [1 2])"));
    try std.testing.expectError(error.ExpectedSequence, evalOne(allocator, env, "(reduce + {:a 1})"));
    try std.testing.expectError(error.ExpectedArity, evalOne(allocator, env, "(reduce +)"));
}

test "core builtins: atom/deref/reset!/swap!" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(deref (atom 1))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [a (atom 0)] (reset! a 2) (deref a))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [a (atom 0)] (swap! a (fn* [x] (+ x 1))) (deref a))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [a (atom 1)] (swap! a (fn* [x y z] (+ x y z)) 2 3) (deref a))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(deref (atom))");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    try std.testing.expectError(error.ExpectedAtom, evalOne(allocator, env, "(deref 1)"));
    try std.testing.expectError(error.ExpectedAtom, evalOne(allocator, env, "(reset! 1 2)"));
    try std.testing.expectError(error.ExpectedArity, evalOne(allocator, env, "(reset! (atom 0))"));
    try std.testing.expectError(error.ExpectedAtom, evalOne(allocator, env, "(swap! 1 (fn* [x] x))"));
    try std.testing.expectError(error.NotCallable, evalOne(allocator, env, "(swap! (atom 0) 1)"));
    try std.testing.expectError(error.ExpectedArity, evalOne(allocator, env, "(swap! (atom 0))"));
}

test "core builtins: apply" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(apply + [1 2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(apply + 1 [2 3])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 6), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(apply list 1 [2 3])");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 3), out.list.len);
        try std.testing.expectEqual(@as(i64, 1), out.list[0].integer);
        try std.testing.expectEqual(@as(i64, 2), out.list[1].integer);
        try std.testing.expectEqual(@as(i64, 3), out.list[2].integer);
    }

    {
        var out = try evalOne(allocator, env, "(apply list nil)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .list);
        try std.testing.expectEqual(@as(usize, 0), out.list.len);
    }

    {
        var out = try evalOne(allocator, env, "(apply (fn* [x y] (+ x y)) [1 2])");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    try std.testing.expectError(error.ExpectedSequence, evalOne(allocator, env, "(apply + 1 2)"));
    try std.testing.expectError(error.NotCallable, evalOne(allocator, env, "(apply 1 [2 3])"));
    try std.testing.expectError(error.ExpectedArity, evalOne(allocator, env, "(apply +)"));
}

test "slurp reads file contents" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "input.txt", .data = "hello\n" });

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "input.txt" });
    defer allocator.free(path);

    const path_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(path) });
    defer allocator.free(path_literal);

    const source = try std.fmt.allocPrint(allocator, "(slurp {s})", .{path_literal});
    defer allocator.free(source);

    var out = try evalOne(allocator, env, source);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .string);
    try std.testing.expectEqualStrings("hello\n", out.string);
}

test "spit writes file contents and supports :append" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..] });
    defer allocator.free(dir_path);

    const file_path = try std.fs.path.join(allocator, &.{ dir_path, "out.txt" });
    defer allocator.free(file_path);

    const dir_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(dir_path) });
    defer allocator.free(dir_literal);

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec {{:cwd {s}}} (spit \"out.txt\" \"a\"))",
            .{dir_literal},
        );
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);

        const written = try std.fs.cwd().readFileAlloc(allocator, file_path, 1024);
        defer allocator.free(written);
        try std.testing.expectEqualStrings("a", written);
    }

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec {{:cwd {s}}} (spit {{:append true}} \"out.txt\" \"b\"))",
            .{dir_literal},
        );
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);

        const written = try std.fs.cwd().readFileAlloc(allocator, file_path, 1024);
        defer allocator.free(written);
        try std.testing.expectEqualStrings("ab", written);
    }
}

test "path builtins: join/dirname/basename" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const expected_join = try std.fs.path.join(allocator, &.{ "foo", "bar", "baz.txt" });
    defer allocator.free(expected_join);

    {
        var out = try evalOne(allocator, env, "(path/join \"foo\" \"bar\" \"baz.txt\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings(expected_join, out.string);
    }

    {
        var out = try evalOne(allocator, env, "(path/dirname (path/join \"foo\" \"bar\" \"baz.txt\"))");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        const expected_dir = std.fs.path.dirname(expected_join) orelse ".";
        try std.testing.expectEqualStrings(expected_dir, out.string);
    }

    {
        var out = try evalOne(allocator, env, "(path/basename (path/join \"foo\" \"bar\" \"baz.txt\"))");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        const expected_base = std.fs.path.basename(expected_join);
        try std.testing.expectEqualStrings(expected_base, out.string);
    }

    {
        var out = try evalOne(allocator, env, "(path/dirname \"foo\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings(".", out.string);
    }
}

test "path/exists? checks filesystem existence and respects with-exec :cwd" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "file.txt", .data = "hello\n" });
    try tmp.dir.makeDir("dir");

    const base_path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..] });
    defer allocator.free(base_path);

    const file_path = try std.fs.path.join(allocator, &.{ base_path, "file.txt" });
    defer allocator.free(file_path);

    const dir_path = try std.fs.path.join(allocator, &.{ base_path, "dir" });
    defer allocator.free(dir_path);

    const missing_path = try std.fs.path.join(allocator, &.{ base_path, "missing.txt" });
    defer allocator.free(missing_path);

    const file_path_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(file_path) });
    defer allocator.free(file_path_literal);

    const dir_path_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(dir_path) });
    defer allocator.free(dir_path_literal);

    const missing_path_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(missing_path) });
    defer allocator.free(missing_path_literal);

    const base_path_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(base_path) });
    defer allocator.free(base_path_literal);

    {
        const source = try std.fmt.allocPrint(allocator, "(path/exists? {s})", .{file_path_literal});
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .boolean);
        try std.testing.expect(out.boolean);
    }

    {
        const source = try std.fmt.allocPrint(allocator, "(path/exists? {s})", .{dir_path_literal});
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .boolean);
        try std.testing.expect(out.boolean);
    }

    {
        const source = try std.fmt.allocPrint(allocator, "(path/exists? {s})", .{missing_path_literal});
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .boolean);
        try std.testing.expect(!out.boolean);
    }

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec {{:cwd {s}}} (path/exists? \"file.txt\"))",
            .{base_path_literal},
        );
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .boolean);
        try std.testing.expect(out.boolean);
    }
}

test "path/expand-user expands ~ and respects with-exec :env" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(path/expand-user \"foo\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings("foo", out.string);
    }

    {
        var out = try evalOne(
            allocator,
            env,
            "(with-exec {:env {\"HOME\" \"home\"}} (path/expand-user \"~\"))",
        );
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings("home", out.string);
    }

    {
        const expected = try std.fs.path.join(allocator, &.{ "home", "a" });
        defer allocator.free(expected);

        var out = try evalOne(
            allocator,
            env,
            "(with-exec {:env {\"HOME\" \"home\"}} (path/expand-user \"~/a\"))",
        );
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings(expected, out.string);
    }

    try std.testing.expectError(error.TildeUserUnsupported, evalOne(allocator, env, "(path/expand-user \"~root\")"));
    try std.testing.expectError(
        error.HomeNotFound,
        evalOne(
            allocator,
            env,
            "(with-exec {:env {\"HOME\" nil \"USERPROFILE\" nil \"HOMEDRIVE\" nil \"HOMEPATH\" nil}} (path/expand-user \"~\"))",
        ),
    );
}

test "time builtins: now-ms and sleep-ms" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(time/now-ms)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .integer);
    }

    {
        var out = try evalOne(allocator, env, "(time/sleep-ms 0)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    try std.testing.expectError(error.ExpectedNonNegativeInteger, evalOne(allocator, env, "(time/sleep-ms -1)"));
}

test "env/get reads env vars and supports default" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const missing_key = "ZSH_LISP_TEST_ENV_GET_MISSING_0D9E1775C6374C7FB2B8570F9426E2B1";

    {
        var out = try evalOne(allocator, env, "(env/get \"" ++ missing_key ++ "\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(env/get \"" ++ missing_key ++ "\" \"fallback\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings("fallback", out.string);
    }

    {
        var out = try evalOne(
            allocator,
            env,
            "(with-exec {:env {\"ZSH_LISP_TEST_ENV_GET_OVERRIDE\" \"overridden\"}} (env/get \"ZSH_LISP_TEST_ENV_GET_OVERRIDE\"))",
        );
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings("overridden", out.string);
    }

    {
        var out = try evalOne(
            allocator,
            env,
            "(with-exec {:env {\"ZSH_LISP_TEST_ENV_GET_OVERRIDE\" \"overridden\"}} (with-exec {:env {\"ZSH_LISP_TEST_ENV_GET_OVERRIDE\" nil}} (env/get \"ZSH_LISP_TEST_ENV_GET_OVERRIDE\" \"fallback\")))",
        );
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .string);
        try std.testing.expectEqualStrings("fallback", out.string);
    }
}

test "zsh/glob expands patterns in :cwd" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "a.txt", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "b.txt", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "c.md", .data = "" });

    const dir_path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..] });
    defer allocator.free(dir_path);

    const dir_literal = try printer.valueToStringAlloc(allocator, .{ .string = @constCast(dir_path) });
    defer allocator.free(dir_literal);

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec {{:cwd {s}}} (zsh/glob \"*.txt\"))",
            .{dir_literal},
        );
        defer allocator.free(source);

        var out = evalOne(allocator, env, source) catch |err| {
            if (err == error.FileNotFound) return error.SkipZigTest;
            return err;
        };
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 2), out.vector.len);
        try std.testing.expectEqualStrings("a.txt", out.vector[0].string);
        try std.testing.expectEqualStrings("b.txt", out.vector[1].string);
    }

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec {{:cwd {s}}} (zsh/glob \"*.does-not-exist\"))",
            .{dir_literal},
        );
        defer allocator.free(source);

        var out = evalOne(allocator, env, source) catch |err| {
            if (err == error.FileNotFound) return error.SkipZigTest;
            return err;
        };
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 0), out.vector.len);
    }
}

test "eval supports set literals" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "#{(+ 1 1) 3}");
    defer out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(out) == .set);
    try std.testing.expectEqual(@as(usize, 2), out.set.len);
    try std.testing.expectEqual(@as(i64, 2), out.set[0].integer);
    try std.testing.expectEqual(@as(i64, 3), out.set[1].integer);
}

test "eval dedupes set elements after evaluation" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "#{(+ 1 1) 2}");
    defer out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(out) == .set);
    try std.testing.expectEqual(@as(usize, 1), out.set.len);
    try std.testing.expectEqual(@as(i64, 2), out.set[0].integer);
}

test "eval dedupes map keys after evaluation" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "{(+ 1 1) \"a\" 2 \"b\"}");
    defer out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(usize, 1), out.map.len);
    try std.testing.expectEqual(@as(i64, 2), out.map[0].key.integer);
    try std.testing.expectEqualStrings("b", out.map[0].value.string);
}

test "eql compares maps and sets ignoring order" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(= #{1 2 3} #{3 2 1})");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var out = try evalOne(allocator, env, "(= {:a 1 :b 2} {:b 2 :a 1})");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }
}

test "eval supports if, do, and def!" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(if false 1 2)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(if false 1)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(do (def! a 4) (+ a 1))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 5), out.integer);
    }
}

test "eval supports and/or" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(and)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var out = try evalOne(allocator, env, "(or)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var out = try evalOne(allocator, env, "(and 1 2 3)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(or nil false 2 3)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [x 0] (and false (set! x 1)) x)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [x 0] (or true (set! x 1)) x)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [x 0] (or nil (set! x 1)) x)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }
}

test "if skips allocations for literal string/keyword conditions" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const reader_mod = @import("reader.zig");
    var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    const fail_allocator = failing.allocator();

    {
        var ast = try reader_mod.readOne(allocator, "(if \"x\" 1 2)");
        defer ast.deinit(allocator);

        var out = try eval(fail_allocator, env, ast);
        defer out.deinit(fail_allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var ast = try reader_mod.readOne(allocator, "(if :k 1 2)");
        defer ast.deinit(allocator);

        var out = try eval(fail_allocator, env, ast);
        defer out.deinit(fail_allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }
}

test "compiled eval supports and/or" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const reader_mod = @import("reader.zig");
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    {
        var ast = try reader_mod.readOne(allocator, "(and)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(allocator, env, compiled);
        defer out.deinit(allocator);
        try std.testing.expectEqual(true, out.boolean);
    }

    {
        var ast = try reader_mod.readOne(allocator, "(or)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(allocator, env, compiled);
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    {
        var ast = try reader_mod.readOne(allocator, "(let* [x 0] (and false (set! x 1)) x)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(allocator, env, compiled);
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 0), out.integer);
    }

    {
        var ast = try reader_mod.readOne(allocator, "(let* [x 0] (or nil (set! x 1)) x)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(allocator, env, compiled);
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }
}

test "compiled if skips allocations for literal string/keyword conditions" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const reader_mod = @import("reader.zig");
    var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    const fail_allocator = failing.allocator();

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    {
        var ast = try reader_mod.readOne(allocator, "(if \"x\" 1 2)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(fail_allocator, env, compiled);
        defer out.deinit(fail_allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }

    {
        var ast = try reader_mod.readOne(allocator, "(if :k 1 2)");
        defer ast.deinit(allocator);
        const compiled = try compileExpr(arena.allocator(), &ast);

        var out = try evalCompiled(fail_allocator, env, compiled);
        defer out.deinit(fail_allocator);
        try std.testing.expectEqual(@as(i64, 1), out.integer);
    }
}

test "eval supports fn* with lexical closures" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "((fn* [a] (+ a 1)) 2)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(let* [x 2] ((fn* [y] (+ x y)) 3))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 5), out.integer);
    }
}

test "fn* supports def! and escaping closures without leaks" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(do (def! add1 (fn* [x] (+ x 1))) (add1 2))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(do (def! make-adder (fn* [x] (fn* [y] (+ x y)))) (def! add2 (make-adder 2)) (add2 3))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 5), out.integer);
    }
}

test "fn* bodies compile lazily on first call" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(fn* [] 42)");
    defer out.deinit(allocator);

    const lambda = switch (out) {
        .lambda => |ptr| ptr,
        else => {
            try std.testing.expect(false);
            return;
        },
    };

    try std.testing.expect(lambda.compiled == null);

    var called = try callLambda(allocator, null, lambda, &.{});
    defer called.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), called.integer);

    try std.testing.expect(lambda.compiled != null);
}

test "tiered compilation can interpret calls before compiling" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const prev = setTieredCompileAfterCalls(1);
    defer _ = setTieredCompileAfterCalls(prev);

    var out = try evalOne(allocator, env, "(fn* [] 42)");
    defer out.deinit(allocator);

    const lambda = switch (out) {
        .lambda => |ptr| ptr,
        else => {
            try std.testing.expect(false);
            return;
        },
    };

    try std.testing.expect(lambda.compiled == null);

    var called = try callLambda(allocator, null, lambda, &.{});
    defer called.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), called.integer);

    try std.testing.expect(lambda.compiled == null);

    var called2 = try callLambda(allocator, null, lambda, &.{});
    defer called2.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), called2.integer);

    try std.testing.expect(lambda.compiled != null);
}

test "compiled calls handle stack and heap args paths" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "((fn* [] (let* [x 8] (+ 1 2 3 4 5 6 7 x))))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 36), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "((fn* [] (let* [x 9] (+ 1 2 3 4 5 6 7 8 x))))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 45), out.integer);
    }
}

test "compileExpr skips work for quote and non-compiled forms" {
    const allocator = std.testing.allocator;
    const reader_mod = @import("reader.zig");

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const a = arena.allocator();

    {
        var form = try reader_mod.readOne(allocator, "(quote (a (b c)))");
        defer form.deinit(allocator);

        const compiled = try compileExpr(a, &form);
        const list = switch (compiled) {
            .list => |v| v,
            else => {
                try std.testing.expect(false);
                return;
            },
        };
        try std.testing.expectEqual(Lambda.ListKind.quote, list.kind);
        try std.testing.expectEqual(@as(usize, 0), list.compiled_items.len);
    }

    {
        var form = try reader_mod.readOne(allocator, "(ns user)");
        defer form.deinit(allocator);

        const compiled = try compileExpr(a, &form);
        try std.testing.expect(std.meta.activeTag(compiled) == .raw);
    }

    {
        var form = try reader_mod.readOne(allocator, "(if true 1 2)");
        defer form.deinit(allocator);

        const compiled = try compileExpr(a, &form);
        try std.testing.expect(std.meta.activeTag(compiled) == .list);
    }
}

test "compiled eval respects let*-shadowed call operators" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();
    const reader_mod = @import("reader.zig");

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    var ast = try reader_mod.readOne(allocator, "(let* [+ (fn* [a b] 0)] (+ 1 2))");
    defer ast.deinit(allocator);

    const compiled = try compileExpr(arena.allocator(), &ast);
    var out = try evalCompiled(allocator, env, compiled);
    defer out.deinit(allocator);

    try std.testing.expectEqual(@as(i64, 0), out.integer);
}

test "compileExpr compiles set!" {
    const allocator = std.testing.allocator;
    const reader_mod = @import("reader.zig");

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const a = arena.allocator();

    var form = try reader_mod.readOne(allocator, "(set! x (+ 1 2))");
    defer form.deinit(allocator);

    const compiled = try compileExpr(a, &form);
    const list = switch (compiled) {
        .list => |v| v,
        else => {
            try std.testing.expect(false);
            return;
        },
    };
    try std.testing.expectEqual(Lambda.ListKind.set_bang, list.kind);
    try std.testing.expectEqual(@as(usize, 3), list.compiled_items.len);
    try std.testing.expect(list.head_token != null);
    try std.testing.expect(std.mem.eql(u8, list.head_token.?, "set!"));
}

test "compiler fuzz (random bytes) does not crash" {
    const allocator = std.testing.allocator;
    const reader_diagnostics = @import("reader_diagnostics.zig");

    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();

    const interesting = "#[](){}\"'\\\\; \n\t\r0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ:-+*/=_.";
    const iterations: usize = 200;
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

        var fuzz_reader = reader.Reader.init(input);
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();

        const a = arena.allocator();

        while (true) {
            const before = fuzz_reader.index;
            const next_opt = fuzz_reader.readNext(allocator) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => break,
            };
            if (next_opt == null) break;

            var next = next_opt.?;
            defer next.deinit(allocator);

            _ = try compileExpr(a, &next);

            try std.testing.expect(fuzz_reader.index > before);
        }
    }

    reader_diagnostics.clearReaderErrorContext();
}

test "defmacro! defines a macro and expands during eval" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(do (defmacro! inc (fn* [x] (list '+ x 1))) (inc 2))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 3), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "(do (defmacro! ignore (fn* [x] 2)) (ignore not-defined))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 2), out.integer);
    }
}

test "macroexpand returns expanded form without evaluation" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(do (defmacro! inc (fn* [x] (list '+ x 1))) (macroexpand (inc 2)))");
    defer out.deinit(allocator);

    var expected = try @import("reader.zig").readOne(allocator, "(+ 2 1)");
    defer expected.deinit(allocator);
    try std.testing.expect(Value.eql(out, expected));
}

test "macroexpand returns input when head is not a macro" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(macroexpand (if true 1 2))");
        defer out.deinit(allocator);

        var expected = try @import("reader.zig").readOne(allocator, "(if true 1 2)");
        defer expected.deinit(allocator);
        try std.testing.expect(Value.eql(out, expected));
    }

    {
        var out = try evalOne(allocator, env, "(macroexpand (unknown 1))");
        defer out.deinit(allocator);

        var expected = try @import("reader.zig").readOne(allocator, "(unknown 1)");
        defer expected.deinit(allocator);
        try std.testing.expect(Value.eql(out, expected));
    }
}

test "macros can expand into other macro calls" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(do (defmacro! inc (fn* [x] (list '+ x 1))) (defmacro! twice (fn* [x] (list '+ x x))) (twice (inc 1)))",
    );
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 4), out.integer);
}

test "deftest registers tests and run-tests reports failures" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(
            allocator,
            env,
            "(do (deftest t1 (is true)) (deftest t2 (is (= 1 2))) (run-tests))",
        );
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        const entries = out.map;
        var total: i64 = -1;
        var passed: i64 = -1;
        var failed: i64 = -1;
        for (entries) |entry| {
            switch (entry.key) {
                .keyword => |kw| {
                    if (std.mem.eql(u8, kw, "total")) total = entry.value.integer;
                    if (std.mem.eql(u8, kw, "passed")) passed = entry.value.integer;
                    if (std.mem.eql(u8, kw, "failed")) failed = entry.value.integer;
                },
                else => {},
            }
        }

        try std.testing.expectEqual(@as(i64, 2), total);
        try std.testing.expectEqual(@as(i64, 1), passed);
        try std.testing.expectEqual(@as(i64, 1), failed);
    }
}

test "run-tests supports :filter option" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(
            allocator,
            env,
            "(do (deftest keep-one (is true)) (deftest drop-one (is (= 1 2))) (run-tests {:filter \"keep\"}))",
        );
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqual(@as(i64, 1), mapKeywordInt(out.map, "total") orelse -1);
        try std.testing.expectEqual(@as(i64, 1), mapKeywordInt(out.map, "passed") orelse -1);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "failed") orelse -1);
    }

    {
        var out = try evalOne(
            allocator,
            env,
            "(do (deftest alpha (is true)) (run-tests {:filter \"zzz\"}))",
        );
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "total") orelse -1);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "passed") orelse -1);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "failed") orelse -1);
    }
}

test "use-fixtures runs :before-each and :after-each for each test" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "fixtures.log" });
    defer allocator.free(path);

    const source = try std.fmt.allocPrint(allocator,
        \\(do
        \\  (use-fixtures {{:before-each (fn* [] (exec {{:stdout {{:file "{s}" :append true}}}} "/bin/echo" "before"))
        \\                 :after-each (fn* [] (exec {{:stdout {{:file "{s}" :append true}}}} "/bin/echo" "after"))}})
        \\  (deftest ok (is true))
        \\  (deftest bad (is (= 1 2)))
        \\  (run-tests)
        \\  (exec "/bin/cat" "{s}"))
    , .{ path, path, path });
    defer allocator.free(source);

    var out = try evalOne(allocator, env, source);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings(
        "before\nafter\nbefore\nafter\n",
        mapKeywordOptionalString(out.map, "out") orelse "",
    );
}

test "kill sends a signal to a process" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var child = std.process.Child.init(&.{ "/bin/sleep", "60" }, allocator);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    try child.spawn();
    errdefer {
        _ = child.kill() catch {};
        _ = child.wait() catch {};
    }

    const pid: i64 = @intCast(child.id);
    const source = try std.fmt.allocPrint(allocator, "(kill {d} :term)", .{pid});
    defer allocator.free(source);

    var out = try evalOne(allocator, env, source);
    defer out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(out) == .nil);

    const term = try child.wait();
    switch (term) {
        .Signal => |sig| try std.testing.expectEqual(@as(u32, 15), sig),
        else => return error.UnexpectedTerm,
    }
}

test "kill errors on invalid signal integers" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    _ = evalOne(allocator, env, "(kill 0 200)") catch |err| {
        try std.testing.expect(err == error.InvalidSignal);
        return;
    };
    try std.testing.expect(false);
}

test "exec runs a command and returns a structured result" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec \"/bin/echo\" \"hello\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);

    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expect(mapKeywordOptionalInt(out.map, "signal") == null);
    try std.testing.expect(mapKeywordInt(out.map, "duration-ms") != null);
    try std.testing.expectEqualStrings("hello\n", mapKeywordOptionalString(out.map, "out") orelse "");
    try std.testing.expectEqualStrings("aGVsbG8K", mapKeywordString(out.map, "out-b64") orelse "");
    try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "err") orelse "<missing>");
    try std.testing.expectEqualStrings("", mapKeywordString(out.map, "err-b64") orelse "<missing>");
}

test "exec supports :detach true to spawn a background process" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:detach true :stdio :ignore} \"/bin/sleep\" \"60\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    const pid = mapKeywordInt(out.map, "pid") orelse return error.UnexpectedResult;
    try std.testing.expect(pid > 0);
    try std.testing.expect(mapKeywordInt(out.map, "duration-ms") != null);

    const posix_pid: std.posix.pid_t = std.math.cast(std.posix.pid_t, pid) orelse return error.InvalidPid;
    errdefer posixKillChecked(posix_pid, 15) catch {};

    const source = try std.fmt.allocPrint(allocator, "(kill {d} :term)", .{pid});
    defer allocator.free(source);

    var kill_out = try evalOne(allocator, env, source);
    defer kill_out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(kill_out) == .nil);

    const wait_source = try std.fmt.allocPrint(allocator, "(wait {d})", .{pid});
    defer allocator.free(wait_source);

    var wait_out = try evalOne(allocator, env, wait_source);
    defer wait_out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(wait_out) == .map);
    try std.testing.expectEqual(@as(?i64, 15), mapKeywordOptionalInt(wait_out.map, "signal"));
    try std.testing.expect(mapKeywordOptionalInt(wait_out.map, "exit") == null);
}

test "wait supports multiple pids (args and vector)" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const exec_source = "(exec {:detach true :stdio :ignore} \"/bin/sleep\" \"60\")";

    var arg_pids: [2]i64 = undefined;
    var arg_posix_pids: [2]std.posix.pid_t = undefined;
    var arg_posix_pid_count: usize = 0;
    errdefer {
        for (arg_posix_pids[0..arg_posix_pid_count]) |posix_pid| {
            posixKillChecked(posix_pid, 15) catch {};
        }
    }

    for (arg_pids[0..], 0..) |*pid, i| {
        var out = try evalOne(allocator, env, exec_source);
        defer out.deinit(allocator);

        pid.* = mapKeywordInt(out.map, "pid") orelse return error.UnexpectedResult;

        const posix_pid: std.posix.pid_t = std.math.cast(std.posix.pid_t, pid.*) orelse return error.InvalidPid;
        arg_posix_pids[i] = posix_pid;
        arg_posix_pid_count += 1;
    }

    for (arg_pids) |pid| {
        const kill_source = try std.fmt.allocPrint(allocator, "(kill {d} :term)", .{pid});
        defer allocator.free(kill_source);

        var kill_out = try evalOne(allocator, env, kill_source);
        defer kill_out.deinit(allocator);
    }

    const wait_source = try std.fmt.allocPrint(allocator, "(wait {d} {d})", .{ arg_pids[0], arg_pids[1] });
    defer allocator.free(wait_source);

    var wait_out = try evalOne(allocator, env, wait_source);
    defer wait_out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(wait_out) == .vector);
    try std.testing.expectEqual(@as(usize, 2), wait_out.vector.len);

    for (arg_pids, 0..) |expected_pid, i| {
        const item = wait_out.vector[i];
        try std.testing.expect(std.meta.activeTag(item) == .map);

        try std.testing.expectEqual(expected_pid, mapKeywordInt(item.map, "pid") orelse return error.UnexpectedResult);
        try std.testing.expectEqual(@as(?i64, 15), mapKeywordOptionalInt(item.map, "signal"));
        try std.testing.expect(mapKeywordOptionalInt(item.map, "exit") == null);
    }

    var vec_pids: [2]i64 = undefined;
    var vec_posix_pids: [2]std.posix.pid_t = undefined;
    var vec_posix_pid_count: usize = 0;
    errdefer {
        for (vec_posix_pids[0..vec_posix_pid_count]) |posix_pid| {
            posixKillChecked(posix_pid, 15) catch {};
        }
    }

    for (vec_pids[0..], 0..) |*pid, i| {
        var out = try evalOne(allocator, env, exec_source);
        defer out.deinit(allocator);

        pid.* = mapKeywordInt(out.map, "pid") orelse return error.UnexpectedResult;

        const posix_pid: std.posix.pid_t = std.math.cast(std.posix.pid_t, pid.*) orelse return error.InvalidPid;
        vec_posix_pids[i] = posix_pid;
        vec_posix_pid_count += 1;
    }

    for (vec_pids) |pid| {
        const kill_source = try std.fmt.allocPrint(allocator, "(kill {d} :term)", .{pid});
        defer allocator.free(kill_source);

        var kill_out = try evalOne(allocator, env, kill_source);
        defer kill_out.deinit(allocator);
    }

    const wait_vec_source = try std.fmt.allocPrint(allocator, "(wait [{d} {d}])", .{ vec_pids[0], vec_pids[1] });
    defer allocator.free(wait_vec_source);

    var wait_vec_out = try evalOne(allocator, env, wait_vec_source);
    defer wait_vec_out.deinit(allocator);
    try std.testing.expect(std.meta.activeTag(wait_vec_out) == .vector);
    try std.testing.expectEqual(@as(usize, 2), wait_vec_out.vector.len);

    for (vec_pids, 0..) |expected_pid, i| {
        const item = wait_vec_out.vector[i];
        try std.testing.expect(std.meta.activeTag(item) == .map);

        try std.testing.expectEqual(expected_pid, mapKeywordInt(item.map, "pid") orelse return error.UnexpectedResult);
        try std.testing.expectEqual(@as(?i64, 15), mapKeywordOptionalInt(item.map, "signal"));
        try std.testing.expect(mapKeywordOptionalInt(item.map, "exit") == null);
    }
}

test "wait supports no-arg form (wait all detached exec pids)" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(wait)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 0), out.vector.len);
    }

    const exec_source = "(exec {:detach true :stdio :ignore} \"/bin/sleep\" \"60\")";

    var pids: [2]i64 = undefined;
    var posix_pids: [2]std.posix.pid_t = undefined;
    var posix_pid_count: usize = 0;
    errdefer {
        for (posix_pids[0..posix_pid_count]) |posix_pid| {
            posixKillChecked(posix_pid, 15) catch {};
        }
    }

    for (pids[0..], 0..) |*pid, i| {
        var out = try evalOne(allocator, env, exec_source);
        defer out.deinit(allocator);

        pid.* = mapKeywordInt(out.map, "pid") orelse return error.UnexpectedResult;

        const posix_pid: std.posix.pid_t = std.math.cast(std.posix.pid_t, pid.*) orelse return error.InvalidPid;
        posix_pids[i] = posix_pid;
        posix_pid_count += 1;
    }

    for (pids) |pid| {
        const kill_source = try std.fmt.allocPrint(allocator, "(kill {d} :term)", .{pid});
        defer allocator.free(kill_source);

        var kill_out = try evalOne(allocator, env, kill_source);
        defer kill_out.deinit(allocator);
    }

    std.sort.insertion(
        i64,
        pids[0..],
        {},
        struct {
            fn lessThan(_: void, a: i64, b: i64) bool {
                return a < b;
            }
        }.lessThan,
    );

    {
        var out = try evalOne(allocator, env, "(wait)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 2), out.vector.len);

        for (pids, 0..) |expected_pid, i| {
            const item = out.vector[i];
            try std.testing.expect(std.meta.activeTag(item) == .map);

            try std.testing.expectEqual(expected_pid, mapKeywordInt(item.map, "pid") orelse return error.UnexpectedResult);
            try std.testing.expectEqual(@as(?i64, 15), mapKeywordOptionalInt(item.map, "signal"));
            try std.testing.expect(mapKeywordOptionalInt(item.map, "exit") == null);
        }
    }

    {
        var out = try evalOne(allocator, env, "(wait)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .vector);
        try std.testing.expectEqual(@as(usize, 0), out.vector.len);
    }
}

test "exec supports :stdin option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:stdin \"hello\\n\"} \"/bin/cat\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("hello\n", mapKeywordOptionalString(out.map, "out") orelse "");
    try std.testing.expectEqualStrings("aGVsbG8K", mapKeywordString(out.map, "out-b64") orelse "");
}

test "exec supports :stdin-file option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("work");
    try tmp.dir.writeFile(.{ .sub_path = "work/in.txt", .data = "hello\n" });

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:cwd \"{s}\" :stdin-file \"in.txt\"}} \"/bin/cat\")",
        .{cwd_abs},
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("hello\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "with-exec-stub ignores :stdin-file" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :out \"ok\\n\"}} (exec {:stdin-file \"./nope\"} \"/does/not/exist\"))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "with-exec-stub stubs exec by argv and restores after" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(
            allocator,
            env,
            "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :out \"ok\\n\"}} (exec \"/does/not/exist\"))",
        );
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
        try std.testing.expect(mapKeywordOptionalInt(out.map, "signal") == null);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "duration-ms") orelse -1);
        try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
        try std.testing.expectEqualStrings("b2sK", mapKeywordString(out.map, "out-b64") orelse "");
    }

    _ = evalOne(allocator, env, "(exec \"/does/not/exist\")") catch |err| {
        try std.testing.expect(err == error.FileNotFound);
        return;
    };
    try std.testing.expect(false);
}

test "with-exec-stub stubs exec :shell calls" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(with-exec-stub {[:shell \"echo hi\"] {:exit 0 :out \"hi\\n\"}} (exec {:shell true} \"echo hi\"))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("hi\n", mapKeywordOptionalString(out.map, "out") orelse "");
    try std.testing.expectEqualStrings("aGkK", mapKeywordString(out.map, "out-b64") orelse "");
}

test "with-exec-stub respects :check semantics" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    _ = evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 1}} (exec \"/does/not/exist\"))",
    ) catch |err| {
        try std.testing.expect(err == error.ExecNonZeroExit);
        return;
    };
    try std.testing.expect(false);

    var out = try evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 1}} (exec {:check false} \"/does/not/exist\"))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));
}

test "exec supports :trace to emit a JSON trace event" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev = setTraceWriter(&trace_out.writer);
    defer _ = setTraceWriter(prev);

    var out = try evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :duration-ms 123}} (exec {:trace true} \"/does/not/exist\"))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"kind\":\"exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"shell\":false") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"argv\":[\"/does/not/exist\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"exit\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"duration-ms\":123") != null);
}

test "exec :trace includes source location when available" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev_writer = setTraceWriter(&trace_out.writer);
    defer _ = setTraceWriter(prev_writer);

    const input =
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :duration-ms 1}}\n" ++
        "  (exec {:trace true} \"/does/not/exist\"))";

    var parsed = try @import("reader.zig").readAllWithSourceMap(allocator, input);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const prev_ctx = errors.setSourceContext(.{
        .source_path = "test.zl",
        .source = input,
        .base_offset = 0,
        .source_map = &parsed.source_map,
    });
    defer _ = errors.setSourceContext(prev_ctx);

    try std.testing.expectEqual(@as(usize, 1), parsed.forms.len);

    var out = try eval(allocator, env, parsed.forms[0]);
    defer out.deinit(allocator);

    const trace = trace_out.written();
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"kind\":\"exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"site\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"label\":\"exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"path\":\"test.zl\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"line\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace, "\"column\":4") != null);
}

test "exec :trace emits a trace event even when :check fails" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev = setTraceWriter(&trace_out.writer);
    defer _ = setTraceWriter(prev);

    _ = evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 1 :duration-ms 7}} (exec {:trace true} \"/does/not/exist\"))",
    ) catch |err| {
        try std.testing.expect(err == error.ExecNonZeroExit);
        try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"kind\":\"exec\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"exit\":1") != null);
        try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"duration-ms\":7") != null);
        return;
    };

    try std.testing.expect(false);
}

test "with-exec supports :trace to enable tracing for nested exec calls" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev = setTraceWriter(&trace_out.writer);
    defer _ = setTraceWriter(prev);

    var out = try evalOne(
        allocator,
        env,
        "(with-exec {:trace true} (with-exec-stub {[\"/does/not/exist\"] {:exit 0}} (exec \"/does/not/exist\")))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"kind\":\"exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"argv\":[\"/does/not/exist\"]") != null);
}

test "with-exec-stub enforces :max-output-bytes only when capturing" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    _ = evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :out \"hello\"}} (exec {:max-output-bytes 2} \"/does/not/exist\"))",
    ) catch |err| {
        try std.testing.expect(err == error.StdoutStreamTooLong);
        return;
    };
    try std.testing.expect(false);

    var out = try evalOne(
        allocator,
        env,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0 :out \"hello\"}} (exec {:stdio :ignore :max-output-bytes 2} \"/does/not/exist\"))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
}

test "with-exec-stub supports :stdout/:stderr file redirects" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const out_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "out.txt" });
    defer allocator.free(out_path);
    const both_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "both.txt" });
    defer allocator.free(both_path);

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec-stub {{[\"/does/not/exist\"] {{:exit 0 :out \"hello\\n\"}}}} (exec {{:stdout {{:file \"{s}\"}}}} \"/does/not/exist\"))",
            .{out_path},
        );
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
        try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
        try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "err") orelse "<missing>");
        try std.testing.expectEqualStrings("", mapKeywordString(out.map, "err-b64") orelse "<missing>");

        const contents = try tmp.dir.readFileAlloc(allocator, "out.txt", 16 * 1024);
        defer allocator.free(contents);
        try std.testing.expectEqualStrings("hello\n", contents);
    }

    {
        const source = try std.fmt.allocPrint(
            allocator,
            "(with-exec-stub {{[\"/does/not/exist\"] {{:exit 0 :out \"OUT\" :err \"ERR\"}}}} (exec {{:stdout {{:file \"{s}\"}} :stderr {{:file \"{s}\"}}}} \"/does/not/exist\"))",
            .{ both_path, both_path },
        );
        defer allocator.free(source);

        var out = try evalOne(allocator, env, source);
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
        try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);

        const contents = try tmp.dir.readFileAlloc(allocator, "both.txt", 16 * 1024);
        defer allocator.free(contents);
        try std.testing.expectEqualStrings("OUTERR", contents);
    }
}

test "with-pipe-stub ignores :stdin-file" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 0 :out \"ok\\n\"}} (pipe {:stdio :capture :stdin-file \"./nope\"} [\"/does/not/exist\"] [\"cat\"]))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "with-pipe-stub stubs pipe by argv and restores after" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(
            allocator,
            env,
            "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 0 :out \"ok\\n\"}} (pipe {:stdio :capture} [\"/does/not/exist\"] [\"cat\"]))",
        );
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
        try std.testing.expect(mapKeywordOptionalInt(out.map, "signal") == null);
        try std.testing.expectEqual(@as(i64, 0), mapKeywordInt(out.map, "duration-ms") orelse -1);
        try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
        try std.testing.expectEqualStrings("b2sK", mapKeywordString(out.map, "out-b64") orelse "");

        const stages_value = mapKeywordValue(out.map, "stages") orelse return error.TestExpectedEqual;
        const stage_items = switch (stages_value) {
            .vector => |items| items,
            else => return error.TestExpectedEqual,
        };
        try std.testing.expectEqual(@as(usize, 2), stage_items.len);

        const stage0_entries = switch (stage_items[0]) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };
        const stage1_entries = switch (stage_items[1]) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };
        try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(stage0_entries, "exit"));
        try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(stage1_entries, "exit"));
    }

    _ = evalOne(allocator, env, "(pipe [\"/does/not/exist\"] [\"cat\"])") catch |err| {
        try std.testing.expect(err == error.FileNotFound);
        return;
    };
    try std.testing.expect(false);
}

test "with-pipe-stub respects :check semantics" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    _ = evalOne(
        allocator,
        env,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 1}} (pipe {:stdio :capture} [\"/does/not/exist\"] [\"cat\"]))",
    ) catch |err| {
        try std.testing.expect(err == error.ExecNonZeroExit);
        return;
    };
    try std.testing.expect(false);

    var out = try evalOne(
        allocator,
        env,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:stages [{:exit 1} {:exit 0}] :out \"ok\\n\"}} (pipe {:check false :stdio :capture} [\"/does/not/exist\"] [\"cat\"]))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");

    const stages_value = mapKeywordValue(out.map, "stages") orelse return error.TestExpectedEqual;
    const stage_items = switch (stages_value) {
        .vector => |items| items,
        else => return error.TestExpectedEqual,
    };
    try std.testing.expectEqual(@as(usize, 2), stage_items.len);

    const stage0_entries = switch (stage_items[0]) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };
    const stage1_entries = switch (stage_items[1]) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(stage0_entries, "exit"));
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(stage1_entries, "exit"));
}

test "with-pipe-stub supports :stdout/:stderr file redirects" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const out_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "out.txt" });
    defer allocator.free(out_path);

    const source = try std.fmt.allocPrint(
        allocator,
        "(with-pipe-stub {{[[\"/does/not/exist\"] [\"cat\"]] {{:exit 0 :out \"hello\\n\"}}}} (pipe {{:stdio :capture :stdout {{:file \"{s}\"}}}} [\"/does/not/exist\"] [\"cat\"]))",
        .{out_path},
    );
    defer allocator.free(source);

    var out = try evalOne(allocator, env, source);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
    try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "err") orelse "<missing>");

    const contents = try tmp.dir.readFileAlloc(allocator, "out.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("hello\n", contents);
}

test "with-pipe-stub enforces :max-output-bytes only when capturing" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    _ = evalOne(
        allocator,
        env,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 0 :out \"hello\"}} (pipe {:stdio :capture :max-output-bytes 2} [\"/does/not/exist\"] [\"cat\"]))",
    ) catch |err| {
        try std.testing.expect(err == error.StdoutStreamTooLong);
        return;
    };
    try std.testing.expect(false);

    var out = try evalOne(
        allocator,
        env,
        "(with-pipe-stub {[[\"/does/not/exist\"] [\"cat\"]] {:exit 0 :out \"hello\"}} (pipe {:stdio :ignore :max-output-bytes 2} [\"/does/not/exist\"] [\"cat\"]))",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
}

test "exec errors on non-zero exit by default" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec \"/usr/bin/false\")") catch |err| {
        try std.testing.expect(err == error.ExecNonZeroExit);
        return;
    };
    defer out.deinit(allocator);

    try std.testing.expect(false);
}

test "exec supports :check false to allow non-zero exit" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:check false} \"/usr/bin/false\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));
}

test "exec returns base64 for non-utf8 stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec \"/usr/bin/printf\" \"\\\\377\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);

    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expectEqualStrings("/w==", mapKeywordString(out.map, "out-b64") orelse "");
}

test "exec supports :stdin-b64 option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:stdin-b64 \"/w==\"} \"/bin/cat\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expectEqualStrings("/w==", mapKeywordString(out.map, "out-b64") orelse "");
}

test "exec supports :cwd option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);

    const expected = try std.fmt.allocPrint(allocator, "{s}\n", .{cwd_abs});
    defer allocator.free(expected);

    const input = try std.fmt.allocPrint(allocator, "(exec {{:cwd \"{s}\"}} \"/usr/bin/env\" \"pwd\")", .{cwd_abs});
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings(expected, mapKeywordOptionalString(out.map, "out") orelse "");
}

test "with-exec scopes :cwd and :env for exec and pipe" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(cwd_abs);

    const expected_exec_out = try std.fmt.allocPrint(allocator, "{s}\nbar\n", .{cwd_abs});
    defer allocator.free(expected_exec_out);

    const exec_input = try std.fmt.allocPrint(
        allocator,
        "(with-exec {{:cwd \"{s}\" :env {{:ZSH_LISP_TEST_FOO \"bar\"}}}} (exec \"/bin/sh\" \"-c\" \"pwd; echo \\\"$ZSH_LISP_TEST_FOO\\\"\"))",
        .{cwd_abs},
    );
    defer allocator.free(exec_input);

    var exec_out = try evalOne(allocator, env, exec_input);
    defer exec_out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(exec_out) == .map);
    try std.testing.expectEqualStrings(expected_exec_out, mapKeywordOptionalString(exec_out.map, "out") orelse "");

    const pipe_input = try std.fmt.allocPrint(
        allocator,
        "(with-exec {{:cwd \"{s}\"}} (pipe {{:stdio :capture}} [\"/bin/pwd\"] [\"/bin/cat\"]))",
        .{cwd_abs},
    );
    defer allocator.free(pipe_input);

    var pipe_out = try evalOne(allocator, env, pipe_input);
    defer pipe_out.deinit(allocator);

    const expected_pipe_out = try std.fmt.allocPrint(allocator, "{s}\n", .{cwd_abs});
    defer allocator.free(expected_pipe_out);

    try std.testing.expect(std.meta.activeTag(pipe_out) == .map);
    try std.testing.expectEqualStrings(expected_pipe_out, mapKeywordOptionalString(pipe_out.map, "out") orelse "");

    var override_out = try evalOne(
        allocator,
        env,
        "(with-exec {:env {:ZSH_LISP_TEST_FOO \"bar\"}} (exec {:env {:ZSH_LISP_TEST_FOO \"baz\"}} \"/bin/sh\" \"-c\" \"echo \\\"$ZSH_LISP_TEST_FOO\\\"\"))",
    );
    defer override_out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(override_out) == .map);
    try std.testing.expectEqualStrings("baz\n", mapKeywordOptionalString(override_out.map, "out") orelse "");
}

test "pipe defaults to :stdio :inherit (no capture)" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(pipe [\"/usr/bin/true\"] [\"/usr/bin/true\"])") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);

    const keys = [_][]const u8{ "out", "out-b64", "err", "err-b64" };
    for (keys) |key| {
        const value = mapKeywordValue(out.map, key) orelse {
            try std.testing.expect(false);
            return;
        };
        try std.testing.expect(std.meta.activeTag(value) == .nil);
    }
}

test "exec supports :env option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:env {:ZSH_LISP_TEST_FOO \"bar\"}} \"/usr/bin/env\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    const stdout = mapKeywordOptionalString(out.map, "out") orelse "";
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout, 1, "ZSH_LISP_TEST_FOO=bar\n"));
}

test "exec supports :env nil to unset vars" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const key = "ZSH_LISP_TEST_UNSET_7F574A6C2ACB4E028C59DE6EB6A2E55B";
    const input = "(with-exec {:env {\"" ++ key ++ "\" \"bar\"}} (exec {:env {\"" ++ key ++ "\" nil}} \"/usr/bin/env\"))";

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    const stdout = mapKeywordOptionalString(out.map, "out") orelse "";
    try std.testing.expect(std.mem.indexOf(u8, stdout, key ++ "=") == null);
}

test "exec supports :shell option via zsh" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell true} \"print -r -- $1 | { read -r x; print -r -- $x; }\" \"world\")") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("world\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "exec supports :shell-backend :bash" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(exec {:shell true :shell-backend :bash :shell-bin \"/bin/echo\"} \"HELLO\" \"WORLD\")",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings(
        "--noprofile --norc -o pipefail -c HELLO zsh-lisp WORLD\n",
        mapKeywordOptionalString(out.map, "out") orelse "",
    );
}

test "exec supports :shell-bin to override the shell executable" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:shell true :shell-bin \"/bin/echo\"} \"HELLO\" \"WORLD\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings(
        "-f -o pipefail -c HELLO zsh-lisp WORLD\n",
        mapKeywordOptionalString(out.map, "out") orelse "",
    );
}

test "exec supports :shell-rc to allow zsh startup files" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.writeFile(.{
        .sub_path = ".zshenv",
        .data = "export ZSH_LISP_TEST_ZDOTDIR_MARKER=from_zshenv\n",
    });

    const cmdline = "print -r -- $ZSH_LISP_TEST_ZDOTDIR_MARKER";

    const no_rc_input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:shell true :env {{:ZDOTDIR \"{s}\"}}}} \"{s}\")",
        .{ tmp_abs, cmdline },
    );
    defer allocator.free(no_rc_input);

    var no_rc_out = evalOne(allocator, env, no_rc_input) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer no_rc_out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(no_rc_out) == .map);
    try std.testing.expectEqualStrings("\n", mapKeywordOptionalString(no_rc_out.map, "out") orelse "");

    const rc_input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:shell true :shell-rc true :env {{:ZDOTDIR \"{s}\"}}}} \"{s}\")",
        .{ tmp_abs, cmdline },
    );
    defer allocator.free(rc_input);

    var rc_out = evalOne(allocator, env, rc_input) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer rc_out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(rc_out) == .map);
    try std.testing.expectEqualStrings("from_zshenv\n", mapKeywordOptionalString(rc_out.map, "out") orelse "");
}

test "exec rejects :shell-rc without :shell true" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell-rc true} \"/bin/echo\" \"hi\")") catch |err| {
        try std.testing.expect(err == error.InvalidOptionValue);
        return;
    };
    defer out.deinit(allocator);
    try std.testing.expect(false);
}

test "exec rejects :shell-bin without :shell true" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell-bin \"/bin/echo\"} \"/bin/echo\" \"hi\")") catch |err| {
        try std.testing.expect(err == error.InvalidOptionValue);
        return;
    };
    defer out.deinit(allocator);
    try std.testing.expect(false);
}

test "exec rejects :shell-backend without :shell true" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell-backend :bash} \"/bin/echo\" \"hi\")") catch |err| {
        try std.testing.expect(err == error.InvalidOptionValue);
        return;
    };
    defer out.deinit(allocator);
    try std.testing.expect(false);
}

test "exec rejects :capture-shell-state without :shell true" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:capture-shell-state true} \"/bin/echo\" \"hi\")") catch |err| {
        try std.testing.expect(err == error.InvalidOptionValue);
        return;
    };
    defer out.deinit(allocator);
    try std.testing.expect(false);
}

test "exec rejects :capture-shell-state with :detach true" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell true :detach true :capture-shell-state true :stdio :ignore} \"true\")") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        try std.testing.expect(err == error.InvalidOptionValue);
        return;
    };
    defer out.deinit(allocator);
    try std.testing.expect(false);
}

test "exec :capture-shell-state captures cwd and env delta" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const key = "ZSH_LISP_TEST_CAPTURE_9E3E01E6354E4D8D8A3C1F7D2D4A6D0F";

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    var tmp_abs_quoted = std.array_list.Managed(u8).init(allocator);
    defer tmp_abs_quoted.deinit();
    try shellQuoteWrite(tmp_abs_quoted.writer(), tmp_abs);

    const cmdline = try std.fmt.allocPrint(
        allocator,
        "cd {s}; export {s}=bar",
        .{ tmp_abs_quoted.items, key },
    );
    defer allocator.free(cmdline);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:shell true :capture-shell-state true :check false}} \"{s}\")",
        .{cmdline},
    );
    defer allocator.free(input);

    var out = evalOne(allocator, env, input) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings(tmp_abs, mapKeywordOptionalString(out.map, "cwd") orelse "");

    const env_value = mapKeywordValue(out.map, "env") orelse return error.TestExpectedEqual;
    const env_entries = switch (env_value) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };
    try std.testing.expectEqualStrings("bar", mapKeywordOptionalString(env_entries, key) orelse "");
}

test "exec :shell uses pipefail for pipelines" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:shell true :check false} \"false | true; st=$?; print -r -- ok; exit $st\")") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "exec :shell-backend :bash uses pipefail for pipelines" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(
        allocator,
        env,
        "(exec {:shell true :shell-backend :bash :check false} \"false | true; st=$?; echo ok; exit $st\")",
    ) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("ok\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "exec supports :stdio :ignore for large outputs" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(exec {:stdio :ignore} \"/usr/bin/head\" \"-c\" \"2000000\" \"/dev/zero\")") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
    try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);
}

test "exec supports :max-output-bytes for captured output" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const bytes: usize = 1100000;
    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:max-output-bytes 2000000}} \"/usr/bin/head\" \"-c\" \"{d}\" \"/dev/zero\")",
        .{bytes},
    );
    defer allocator.free(input);

    var out = evalOne(allocator, env, input) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);

    const stdout = mapKeywordOptionalString(out.map, "out") orelse "";
    try std.testing.expectEqual(bytes, stdout.len);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") != null);
}

test "exec supports :stdout {:file ...} to redirect stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const out_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "out.txt" });
    defer allocator.free(out_path);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:stdout {{:file \"{s}\"}}}} \"/bin/echo\" \"hello\")",
        .{out_path},
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
    try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "err") orelse "<missing>");
    try std.testing.expectEqualStrings("", mapKeywordString(out.map, "err-b64") orelse "<missing>");

    const contents = try tmp.dir.readFileAlloc(allocator, "out.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("hello\n", contents);
}

test "exec supports :stderr {:file ... :append true} to append stderr" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const err_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "err.txt" });
    defer allocator.free(err_path);

    {
        const input = try std.fmt.allocPrint(
            allocator,
            "(exec {{:stderr {{:file \"{s}\"}}}} \"/bin/sh\" \"-c\" \"echo first >&2\")",
            .{err_path},
        );
        defer allocator.free(input);

        var out = try evalOne(allocator, env, input);
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "out") orelse "<missing>");
        try std.testing.expectEqualStrings("", mapKeywordString(out.map, "out-b64") orelse "<missing>");
        try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
        try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);
    }

    {
        const input = try std.fmt.allocPrint(
            allocator,
            "(exec {{:stderr {{:file \"{s}\" :append true}}}} \"/bin/sh\" \"-c\" \"echo second >&2\")",
            .{err_path},
        );
        defer allocator.free(input);

        var out = try evalOne(allocator, env, input);
        defer out.deinit(allocator);

        try std.testing.expect(std.meta.activeTag(out) == .map);
        try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "out") orelse "<missing>");
        try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
        try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);
    }

    const contents = try tmp.dir.readFileAlloc(allocator, "err.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("first\nsecond\n", contents);
}

test "exec resolves relative redirect paths against :cwd" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("work");

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:cwd \"{s}\" :stdout {{:file \"out.txt\"}}}} \"/bin/echo\" \"hi\")",
        .{cwd_abs},
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);

    const contents = try tmp.dir.readFileAlloc(allocator, "work/out.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("hi\n", contents);
}

test "exec shares a redirect file target even when paths differ" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("work");
    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const file_abs = try std.fs.path.join(allocator, &[_][]const u8{ cwd_abs, "combined.txt" });
    defer allocator.free(file_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:cwd \"{s}\" :stdout {{:file \"combined.txt\"}} :stderr {{:file \"{s}\"}}}} \"/bin/sh\" \"-c\" \"echo out; echo err >&2\")",
        .{ cwd_abs, file_abs },
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);

    const contents = try tmp.dir.readFileAlloc(allocator, "work/combined.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "out\n"));
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "err\n"));
}

test "exec supports :stderr :stdout to redirect stderr into stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:stderr :stdout} \"/bin/sh\" \"-c\" \"echo hello >&2\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings("hello\n", mapKeywordOptionalString(out.map, "out") orelse "<missing>");
    try std.testing.expectEqualStrings("aGVsbG8K", mapKeywordString(out.map, "out-b64") orelse "<missing>");
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
    try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);
}

test "exec supports :stdout :stderr to redirect stdout into stderr" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(exec {:stdout :stderr} \"/bin/echo\" \"hello\")");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
    try std.testing.expectEqualStrings("hello\n", mapKeywordOptionalString(out.map, "err") orelse "<missing>");
    try std.testing.expectEqualStrings("aGVsbG8K", mapKeywordString(out.map, "err-b64") orelse "<missing>");
}

test "exec supports redirecting stderr into stdout file via :stderr :stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const out_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "combined.txt" });
    defer allocator.free(out_path);

    const input = try std.fmt.allocPrint(
        allocator,
        "(exec {{:stdout {{:file \"{s}\"}} :stderr :stdout}} \"/bin/sh\" \"-c\" \"echo out; echo err >&2\")",
        .{out_path},
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);

    const contents = try tmp.dir.readFileAlloc(allocator, "combined.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "out\n"));
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "err\n"));
}

test "pipe supports redirecting stdout and stderr to files" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const shell_cmd = "echo out; echo err >&2";

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("work");
    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(pipe {{:cwd \"{s}\" :stdout {{:file \"out.txt\"}} :stderr {{:file \"err.txt\"}}}} [\"/bin/sh\" \"-c\" \"{s}\"] [\"/bin/cat\"])",
        .{ cwd_abs, shell_cmd },
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordString(out.map, "out-b64") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
    try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);

    const stdout_contents = try tmp.dir.readFileAlloc(allocator, "work/out.txt", 16 * 1024);
    defer allocator.free(stdout_contents);
    try std.testing.expectEqualStrings("out\n", stdout_contents);

    const stderr_contents = try tmp.dir.readFileAlloc(allocator, "work/err.txt", 16 * 1024);
    defer allocator.free(stderr_contents);
    try std.testing.expectEqualStrings("err\n", stderr_contents);
}

test "pipe supports redirecting stderr into stdout capture via :stderr :stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(
        allocator,
        env,
        "(pipe {:stdio :capture :stderr :stdout} [\"/bin/sh\" \"-c\" \"echo out; echo err >&2\"] [\"/bin/cat\"])",
    );
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));

    const stdout = mapKeywordOptionalString(out.map, "out") orelse "";
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout, 1, "out\n"));
    try std.testing.expect(std.mem.containsAtLeast(u8, stdout, 1, "err\n"));
    try std.testing.expect(mapKeywordString(out.map, "out-b64") != null);

    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);
    try std.testing.expect(mapKeywordString(out.map, "err-b64") == null);
}

test "pipe supports redirecting stderr into stdout file via :stderr :stdout" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const out_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "combined.txt" });
    defer allocator.free(out_path);

    const input = try std.fmt.allocPrint(
        allocator,
        "(pipe {{:stdout {{:file \"{s}\"}} :stderr :stdout}} [\"/bin/sh\" \"-c\" \"echo out; echo err >&2\"] [\"/bin/cat\"])",
        .{out_path},
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);

    const contents = try tmp.dir.readFileAlloc(allocator, "combined.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "out\n"));
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "err\n"));
}

test "pipe shares a redirect file target even when paths differ" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    const shell_cmd = "echo out; echo err >&2";

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makeDir("work");
    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const file_abs = try std.fs.path.join(allocator, &[_][]const u8{ cwd_abs, "combined.txt" });
    defer allocator.free(file_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(pipe {{:cwd \"{s}\" :stdout {{:file \"combined.txt\"}} :stderr {{:file \"{s}\"}}}} [\"/bin/sh\" \"-c\" \"{s}\"] [\"/bin/cat\"])",
        .{ cwd_abs, file_abs, shell_cmd },
    );
    defer allocator.free(input);

    var out = try evalOne(allocator, env, input);
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expect(mapKeywordOptionalString(out.map, "out") == null);
    try std.testing.expect(mapKeywordOptionalString(out.map, "err") == null);

    const contents = try tmp.dir.readFileAlloc(allocator, "work/combined.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "out\n"));
    try std.testing.expect(std.mem.containsAtLeast(u8, contents, 1, "err\n"));
}

test "pipe runs a pipeline and returns a structured result" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(pipe {:stdio :capture} [\"/bin/echo\" \"hello\"] [\"/usr/bin/tr\" \"a-z\" \"A-Z\"])") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);

    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expect(mapKeywordOptionalInt(out.map, "signal") == null);
    try std.testing.expect(mapKeywordInt(out.map, "duration-ms") != null);
    try std.testing.expectEqualStrings("HELLO\n", mapKeywordOptionalString(out.map, "out") orelse "");
    try std.testing.expectEqualStrings("SEVMTE8K", mapKeywordString(out.map, "out-b64") orelse "");
    try std.testing.expectEqualStrings("", mapKeywordOptionalString(out.map, "err") orelse "<missing>");
    try std.testing.expectEqualStrings("", mapKeywordString(out.map, "err-b64") orelse "<missing>");

    const stages = mapKeywordVector(out.map, "stages") orelse {
        try std.testing.expect(false);
        return;
    };
    try std.testing.expectEqual(@as(usize, 2), stages.len);

    for (stages) |stage| {
        const stage_entries = switch (stage) {
            .map => |entries| entries,
            else => {
                try std.testing.expect(false);
                return;
            },
        };

        try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(stage_entries, "exit"));
        try std.testing.expect(mapKeywordOptionalInt(stage_entries, "signal") == null);
    }
}

test "pipe supports :trace to emit a JSON trace event" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev = setTraceWriter(&trace_out.writer);
    defer _ = setTraceWriter(prev);

    var out = evalOne(allocator, env, "(pipe {:trace true :stdio :capture} [\"/bin/echo\" \"hello\"] [\"/usr/bin/tr\" \"a-z\" \"A-Z\"])") catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"kind\":\"pipe\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"argv\":[\"/bin/echo\",\"hello\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"argv\":[\"/usr/bin/tr\",\"a-z\",\"A-Z\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"exit\":0") != null);
}

test "pipe supports :stdin option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(
        allocator,
        env,
        "(pipe {:stdin \"hello\\n\" :stdio :capture} [\"/bin/cat\"] [\"/usr/bin/tr\" \"a-z\" \"A-Z\"])",
    ) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(out.map, "exit"));
    try std.testing.expectEqualStrings("HELLO\n", mapKeywordOptionalString(out.map, "out") orelse "");
    try std.testing.expectEqualStrings("SEVMTE8K", mapKeywordString(out.map, "out-b64") orelse "");
}

test "pipe supports :stdin-file option" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("work");
    try tmp.dir.writeFile(.{ .sub_path = "work/in.txt", .data = "hello\n" });

    const cwd_abs = try tmp.dir.realpathAlloc(allocator, "work");
    defer allocator.free(cwd_abs);

    const input = try std.fmt.allocPrint(
        allocator,
        "(pipe {{:cwd \"{s}\" :stdin-file \"in.txt\" :stdio :capture}} [\"/bin/cat\"] [\"/usr/bin/tr\" \"a-z\" \"A-Z\"])",
        .{cwd_abs},
    );
    defer allocator.free(input);

    var out = evalOne(allocator, env, input) catch |err| {
        if (err == error.FileNotFound) return error.SkipZigTest;
        return err;
    };
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqualStrings("HELLO\n", mapKeywordOptionalString(out.map, "out") orelse "");
}

test "pipe errors on non-zero exit by default" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = evalOne(allocator, env, "(pipe [\"/usr/bin/false\"] [\"/usr/bin/true\"])") catch |err| {
        try std.testing.expect(err == error.ExecNonZeroExit);
        return;
    };
    defer out.deinit(allocator);

    try std.testing.expect(false);
}

test "pipe supports :check false to allow non-zero exit" {
    const builtin = @import("builtin");
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(pipe {:check false} [\"/usr/bin/false\"] [\"/usr/bin/true\"])");
    defer out.deinit(allocator);

    try std.testing.expect(std.meta.activeTag(out) == .map);
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(out.map, "exit"));

    const stages = mapKeywordVector(out.map, "stages") orelse {
        try std.testing.expect(false);
        return;
    };
    try std.testing.expectEqual(@as(usize, 2), stages.len);

    const stage0 = switch (stages[0]) {
        .map => |entries| entries,
        else => {
            try std.testing.expect(false);
            return;
        },
    };
    try std.testing.expectEqual(@as(?i64, 1), mapKeywordOptionalInt(stage0, "exit"));

    const stage1 = switch (stages[1]) {
        .map => |entries| entries,
        else => {
            try std.testing.expect(false);
            return;
        },
    };
    try std.testing.expectEqual(@as(?i64, 0), mapKeywordOptionalInt(stage1, "exit"));
}

test "load evaluates a file (ignores shebang) and returns the last value" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{
        .sub_path = "lib.zl",
        .data =
        \\#!/usr/bin/env zsh-lisp
        \\(def! loaded 41)
        \\(+ loaded 1)
        \\
        ,
    });

    const lib_path = try tmp.dir.realpathAlloc(allocator, "lib.zl");
    defer allocator.free(lib_path);

    const load_expr = try std.fmt.allocPrint(allocator, "(load \"{s}\")", .{lib_path});
    defer allocator.free(load_expr);

    var out = try evalOne(allocator, env, load_expr);
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), out.integer);

    var loaded = try evalOne(allocator, env, "loaded");
    defer loaded.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 41), loaded.integer);
}

test "ns qualifies def! and resolves unqualified symbols" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    {
        var out = try evalOne(allocator, env, "(do (ns foo) (def! a 41) (+ a 1))");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }

    {
        var out = try evalOne(allocator, env, "foo/a");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 41), out.integer);
    }

    _ = evalOne(allocator, env, "(do (ns user) a)") catch |err| {
        try std.testing.expect(err == error.UnboundSymbol);
        return;
    };
    try std.testing.expect(false);
}

test "macroexpand resolves ns-qualified macros" {
    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalOne(allocator, env, "(do (ns foo) (defmacro! inc (fn* [x] (list '+ x 1))) (macroexpand (inc 2)))");
    defer out.deinit(allocator);

    var expected = try @import("reader.zig").readOne(allocator, "(+ 2 1)");
    defer expected.deinit(allocator);
    try std.testing.expect(Value.eql(out, expected));
}

test "load restores the previous namespace" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{
        .sub_path = "lib.zl",
        .data =
        \\(ns foo)
        \\(def! loaded 41)
        \\loaded
        \\
        ,
    });

    var set_ns = try evalOne(allocator, env, "(ns user)");
    defer set_ns.deinit(allocator);

    const lib_path = try tmp.dir.realpathAlloc(allocator, "lib.zl");
    defer allocator.free(lib_path);

    const load_expr = try std.fmt.allocPrint(allocator, "(load \"{s}\")", .{lib_path});
    defer allocator.free(load_expr);

    var out = try evalOne(allocator, env, load_expr);
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 41), out.integer);

    var ns_value = try evalOne(allocator, env, "__zsh_lisp_ns__");
    defer ns_value.deinit(allocator);
    try std.testing.expectEqualStrings("user", ns_value.symbol);

    var loaded = try evalOne(allocator, env, "foo/loaded");
    defer loaded.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 41), loaded.integer);
}

test "load restores the previous namespace on error" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{
        .sub_path = "lib.zl",
        .data =
        \\(ns foo)
        \\nope
        \\
        ,
    });

    var set_ns = try evalOne(allocator, env, "(ns user)");
    defer set_ns.deinit(allocator);

    const lib_path = try tmp.dir.realpathAlloc(allocator, "lib.zl");
    defer allocator.free(lib_path);

    const load_expr = try std.fmt.allocPrint(allocator, "(load \"{s}\")", .{lib_path});
    defer allocator.free(load_expr);

    var out = evalOne(allocator, env, load_expr) catch |err| {
        try std.testing.expect(err == error.UnboundSymbol);

        var ns_value = try evalOne(allocator, env, "__zsh_lisp_ns__");
        defer ns_value.deinit(allocator);
        try std.testing.expectEqualStrings("user", ns_value.symbol);
        return;
    };
    defer out.deinit(allocator);

    try std.testing.expect(false);
}

test "load resolves relative paths against __zsh_lisp_load_dir__ and restores it" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("a");
    try tmp.dir.makePath("b");

    try tmp.dir.writeFile(.{
        .sub_path = "a/nested.zl",
        .data =
        \\42
        \\
        ,
    });
    try tmp.dir.writeFile(.{
        .sub_path = "a/lib.zl",
        .data =
        \\(load "nested.zl")
        \\
        ,
    });
    try tmp.dir.writeFile(.{
        .sub_path = "b/main.zl",
        .data =
        \\nil
        \\
        ,
    });

    const main_path = try tmp.dir.realpathAlloc(allocator, "b/main.zl");
    defer allocator.free(main_path);
    const main_dir = std.fs.path.dirname(main_path) orelse return error.InvalidPath;

    try setLoadDirOwned(allocator, rootEnv(env), main_dir);

    var out = try evalOne(allocator, env, "(load \"../a/lib.zl\")");
    defer out.deinit(allocator);
    try std.testing.expectEqual(@as(i64, 42), out.integer);

    var load_dir = try evalOne(allocator, env, "__zsh_lisp_load_dir__");
    defer load_dir.deinit(allocator);
    try std.testing.expectEqualStrings(main_dir, load_dir.string);
}

test "require loads a file once (canonicalizes paths)" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    const marker_path = try std.fs.path.join(allocator, &[_][]const u8{ tmp_abs, "marker.txt" });
    defer allocator.free(marker_path);
    try tmp.dir.writeFile(.{ .sub_path = "marker.txt", .data = "" });

    const lib_source = try std.fmt.allocPrint(
        allocator,
        "(exec {{:stdout {{:file \"{s}\" :append true}}}} \"/bin/echo\" \"loaded\")\n",
        .{marker_path},
    );
    defer allocator.free(lib_source);
    try tmp.dir.writeFile(.{ .sub_path = "lib.zl", .data = lib_source });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    {
        var out = try evalOne(allocator, env, "(require \"lib.zl\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "(require \"./lib.zl\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }

    const contents = try tmp.dir.readFileAlloc(allocator, "marker.txt", 16 * 1024);
    defer allocator.free(contents);
    try std.testing.expectEqualStrings("loaded\n", contents);
}

test "require errors on circular dependencies" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.writeFile(.{
        .sub_path = "a.zl",
        .data =
        \\(require "b.zl")
        \\(def! a-val 1)
        \\
        ,
    });

    try tmp.dir.writeFile(.{
        .sub_path = "b.zl",
        .data =
        \\(require "a.zl")
        \\(def! b-val 2)
        \\
        ,
    });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    _ = evalOne(allocator, env, "(require \"a.zl\")") catch |err| {
        try std.testing.expect(err == error.CircularRequire);
        return;
    };

    try std.testing.expect(false);
}

test "require resolves paths under .zsh-lisp/deps" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath(".zsh-lisp/deps/foo");
    try tmp.dir.writeFile(.{
        .sub_path = ".zsh-lisp/deps/foo/lib.zl",
        .data =
        \\(def! loaded-from-deps 42)
        \\
        ,
    });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    {
        var out = try evalOne(allocator, env, "(require \"foo/lib.zl\")");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "loaded-from-deps");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

test "load/require accept module symbols (foo.bar => foo/bar.zl)" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! meaning 42)
        \\
        ,
    });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    {
        var out = try evalOne(allocator, env, "(load foo.bar)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
    {
        var out = try evalOne(allocator, env, "(load foo.bar.zl)");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
    {
        var out = try evalOne(allocator, env, "(require foo.bar)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "(require foo.bar.zl)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "foo.bar/meaning");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

test "require supports :as namespace aliases for module symbols" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! meaning 42)
        \\
        ,
    });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    {
        var out = try evalOne(allocator, env, "(ns user)");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("user", out.symbol);
    }
    {
        var out = try evalOne(allocator, env, "(require foo.bar :as fb)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "fb/meaning");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

test "ns supports require directives" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_abs = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_abs);

    try tmp.dir.makePath("foo");
    try tmp.dir.writeFile(.{
        .sub_path = "foo/bar.zl",
        .data =
        \\(ns foo.bar)
        \\(def! meaning 42)
        \\
        ,
    });

    try setLoadDirOwned(allocator, rootEnv(env), tmp_abs);

    {
        var out = try evalOne(allocator, env, "(ns user (require foo.bar :as fb))");
        defer out.deinit(allocator);
        try std.testing.expectEqualStrings("user", out.symbol);
    }
    {
        var out = try evalOne(allocator, env, "fb/meaning");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "load/require resolve paths under $ZSH_LISP_PATH" {
    if (builtin_mod.os.tag == .windows) return error.SkipZigTest;
    if (!builtin_mod.link_libc) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    const env = try initCoreEnv(allocator);
    defer env.teardown();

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
        \\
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

    try setLoadDirOwned(allocator, rootEnv(env), app_abs);

    {
        var out = try evalOne(allocator, env, "(require foo.bar)");
        defer out.deinit(allocator);
        try std.testing.expect(std.meta.activeTag(out) == .nil);
    }
    {
        var out = try evalOne(allocator, env, "foo.bar/meaning");
        defer out.deinit(allocator);
        try std.testing.expectEqual(@as(i64, 42), out.integer);
    }
}

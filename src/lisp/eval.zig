const std = @import("std");
const Env = @import("env.zig").Env;
const MapEntry = @import("value.zig").MapEntry;
const Lambda = @import("value.zig").Lambda;
const Value = @import("value.zig").Value;

pub fn initCoreEnv(allocator: std.mem.Allocator) !*Env {
    const env = try Env.create(allocator, null);
    errdefer env.deinit();

    try env.set("+", .{ .builtin = builtinAdd });
    try env.set("-", .{ .builtin = builtinSub });
    try env.set("*", .{ .builtin = builtinMul });
    try env.set("/", .{ .builtin = builtinDiv });
    try env.set("=", .{ .builtin = builtinEql });
    try env.set("list", .{ .builtin = builtinList });

    return env;
}

pub fn eval(allocator: std.mem.Allocator, env: *Env, form: Value) anyerror!Value {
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
        .string, .keyword => try form.clone(allocator),
        .symbol => |name| {
            const bound = env.get(name) orelse return error.UnboundSymbol;
            return try bound.clone(allocator);
        },
        .list => |items| try evalList(allocator, env, items),
        .vector => |items| .{ .vector = try evalValues(allocator, env, items) },
        .map => |entries| .{ .map = try evalEntries(allocator, env, entries) },
    };
}

fn evalList(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len == 0) return .{ .list = try allocator.alloc(Value, 0) };

    if (isSymbol(items[0], "quote")) return evalQuote(allocator, items);
    if (isSymbol(items[0], "if")) return evalIf(allocator, env, items);
    if (isSymbol(items[0], "do")) return evalDo(allocator, env, items);
    if (isSymbol(items[0], "def!")) return evalDef(allocator, env, items);
    if (isSymbol(items[0], "defmacro!")) return evalDefmacro(allocator, env, items);
    if (isSymbol(items[0], "let*")) return evalLet(allocator, env, items);
    if (isSymbol(items[0], "fn*")) return evalFn(allocator, env, items);
    if (isSymbol(items[0], "macroexpand")) return evalMacroExpand(allocator, env, items);

    var op = try eval(allocator, env, items[0]);
    defer op.deinit(allocator);

    switch (op) {
        .macro => |func| {
            var expanded = try callLambda(allocator, func, items[1..]);
            defer expanded.deinit(allocator);
            return eval(allocator, env, expanded);
        },
        else => {},
    }

    const args = try evalValues(allocator, env, items[1..]);
    defer deinitValues(allocator, args);

    return switch (op) {
        .builtin => |func| try func(allocator, args),
        .lambda => |func| try callLambda(allocator, func, args),
        else => error.NotCallable,
    };
}

fn evalQuote(allocator: std.mem.Allocator, items: []const Value) anyerror!Value {
    if (items.len != 2) return error.ExpectedArity;
    return items[1].clone(allocator);
}

fn evalIf(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3 or items.len > 4) return error.ExpectedArity;

    var cond = try eval(allocator, env, items[1]);
    defer cond.deinit(allocator);

    if (isTruthy(cond)) return eval(allocator, env, items[2]);
    if (items.len == 4) return eval(allocator, env, items[3]);
    return .nil;
}

fn evalDo(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    return evalForms(allocator, env, items[1..]);
}

fn evalDef(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return error.ExpectedArity;

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    var value = try eval(allocator, env, items[2]);
    errdefer value.deinit(allocator);
    try env.set(name, value);
    return value;
}

fn evalDefmacro(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 3) return error.ExpectedArity;

    const name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return error.ExpectedSymbol,
    };

    var fn_value = try eval(allocator, env, items[2]);
    errdefer fn_value.deinit(allocator);

    const lambda = switch (fn_value) {
        .lambda => |ptr| ptr,
        else => return error.ExpectedLambda,
    };
    fn_value = .nil;

    var macro_value: Value = .{ .macro = lambda };
    errdefer macro_value.deinit(allocator);
    try env.set(name, macro_value);
    return macro_value;
}

fn evalLet(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return error.ExpectedArity;

    const bindings = switch (items[1]) {
        .vector => |vec| vec,
        else => return error.ExpectedVector,
    };
    if (bindings.len % 2 != 0) return error.ExpectedEvenBindings;

    const child = try Env.create(allocator, env);
    defer child.deinit();

    var i: usize = 0;
    while (i < bindings.len) : (i += 2) {
        const name = switch (bindings[i]) {
            .symbol => |sym| sym,
            else => return error.ExpectedSymbol,
        };

        var value = try eval(allocator, child, bindings[i + 1]);
        defer value.deinit(allocator);
        try child.set(name, value);
    }

    return evalForms(allocator, child, items[2..]);
}

fn evalMacroExpand(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len != 2) return error.ExpectedArity;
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

        const bound = env.get(head_sym) orelse break;
        const func = switch (bound) {
            .macro => |ptr| ptr,
            else => break,
        };

        var expanded = try callLambda(allocator, func, list_items[1..]);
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

fn envRetainOpaque(ptr: *anyopaque) void {
    const env: *Env = @ptrCast(@alignCast(ptr));
    env.retain();
}

fn envReleaseOpaque(ptr: *anyopaque) void {
    const env: *Env = @ptrCast(@alignCast(ptr));
    env.release();
}

fn evalFn(allocator: std.mem.Allocator, env: *Env, items: []const Value) anyerror!Value {
    if (items.len < 3) return error.ExpectedArity;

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
    return .{ .lambda = lambda };
}

fn callLambda(allocator: std.mem.Allocator, func: *Lambda, args: []const Value) anyerror!Value {
    if (args.len != func.params.len) return error.ExpectedArity;

    const captured_env: *Env = @ptrCast(@alignCast(func.env_ptr));
    const call_env = try Env.create(allocator, captured_env);
    defer call_env.deinit();

    for (func.params, args) |name, arg| {
        try call_env.set(name, arg);
    }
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

        try out.append(.{ .key = key, .value = value });
    }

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

fn isSpecialFormHead(value: Value) bool {
    return isSymbol(value, "quote") or
        isSymbol(value, "if") or
        isSymbol(value, "do") or
        isSymbol(value, "def!") or
        isSymbol(value, "defmacro!") or
        isSymbol(value, "let*") or
        isSymbol(value, "fn*") or
        isSymbol(value, "macroexpand");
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
    if (args.len == 0) return error.ExpectedArity;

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
    if (args.len == 0) return error.ExpectedArity;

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

fn evalOne(allocator: std.mem.Allocator, env: *Env, input: []const u8) anyerror!Value {
    var ast = try @import("reader.zig").readOne(allocator, input);
    defer ast.deinit(allocator);
    return eval(allocator, env, ast);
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

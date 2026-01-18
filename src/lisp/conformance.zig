const std = @import("std");

const eval_mod = @import("eval.zig");
const printer = @import("printer.zig");
const reader = @import("reader.zig");
const Env = @import("env.zig").Env;
const Value = @import("value.zig").Value;

fn evalAllLast(allocator: std.mem.Allocator, env: *Env, input: []const u8) anyerror!Value {
    const forms = try reader.readAll(allocator, input);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    var last: Value = .nil;
    errdefer last.deinit(allocator);

    for (forms) |form| {
        const next = try eval_mod.eval(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }

    return last;
}

fn evalToPrintedAlloc(allocator: std.mem.Allocator, input: []const u8) anyerror![]u8 {
    const env = try eval_mod.initCoreEnv(allocator);
    defer env.teardown();

    var out = try evalAllLast(allocator, env, input);
    defer out.deinit(allocator);

    return try printer.valueToStringAlloc(allocator, out);
}

fn expectEvalPrinted(allocator: std.mem.Allocator, input: []const u8, expected: []const u8) !void {
    const printed = try evalToPrintedAlloc(allocator, input);
    defer allocator.free(printed);
    try std.testing.expectEqualStrings(expected, printed);
}

fn expectEvalError(allocator: std.mem.Allocator, input: []const u8, expected: anyerror) !void {
    const env = try eval_mod.initCoreEnv(allocator);
    defer env.teardown();
    try std.testing.expectError(expected, evalAllLast(allocator, env, input));
}

test "conformance: MAL-inspired core semantics" {
    const allocator = std.testing.allocator;

    try expectEvalPrinted(allocator, "(+ 1 2 3)", "6");
    try expectEvalPrinted(allocator, "(let* [a 1 b 2] (+ a b))", "3");
    try expectEvalPrinted(allocator, "(if true 1 2)", "1");
    try expectEvalPrinted(allocator, "(if false 1 2)", "2");
    try expectEvalPrinted(allocator, "(if nil 1 2)", "2");
    try expectEvalPrinted(allocator, "(do 1 2 3)", "3");

    try expectEvalPrinted(allocator, "(do (def! x 1) (set! x 2) x)", "2");
    try expectEvalPrinted(allocator, "(do (ns foo) (def! x 1) x)", "1");
    try expectEvalPrinted(allocator, "(do (ns foo) (def! x 1) foo/x)", "1");

    try expectEvalPrinted(allocator, "(let* [x 2 f (fn* [y] (+ x y))] (f 3))", "5");
    try expectEvalPrinted(allocator, "(do (defmacro! m (fn* [] 42)) (m))", "42");

    try expectEvalPrinted(allocator, "[1 2 (+ 1 2)]", "[1 2 3]");
    try expectEvalPrinted(allocator, "{:a 1 :b 2}", "{:a 1 :b 2}");
    try expectEvalPrinted(allocator, "{:a 1 :a 2}", "{:a 2}");
    try expectEvalPrinted(allocator, "#{1 2 1}", "#{1 2}");
    try expectEvalPrinted(allocator, "(= #{1 2} #{2 1})", "true");
    try expectEvalPrinted(allocator, "(= {:a 1 :b 2} {:b 2 :a 1})", "true");

    try expectEvalError(allocator, "(let* [f (fn* [x] (if (= x 0) 0 (f (- x 1))))] (f 1))", error.UnboundSymbol);
    try expectEvalError(allocator, "y", error.UnboundSymbol);
}

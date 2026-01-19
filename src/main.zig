const builtin = @import("builtin");
const std = @import("std");
const zsh_lisp = @import("zsh_lisp");
const playground = @import("playground.zig");
const shebang = zsh_lisp.shebang;
const shell_backend = zsh_lisp.shell_backend;

const help =
    \\zsh-lisp (prototype)
    \\
    \\Usage:
    \\  zsh-lisp exec [--cwd <dir>] [--env <KEY=VALUE>]... [--max-output-bytes <n>] [--stdin <text> | --stdin-b64 <b64> | --stdin-file <path>] -- <cmd> [args...]
    \\  zsh-lisp exec --shell [--shell-backend <zsh|bash>] [--shell-bin <path>] [--shell-rc] [--cwd <dir>] [--env <KEY=VALUE>]... [--max-output-bytes <n>] [--stdin <text> | --stdin-b64 <b64> | --stdin-file <path>] -- <cmdline> [args...]
    \\  zsh-lisp check [--ci | --dev] <file>
    \\  zsh-lisp fmt [--drop-comments] [--no-config] [--check | --write] [<file>]
    \\  zsh-lisp run [--trace] [--trace-file <path>] [--eval-backend <interpreted|compiled>] <file> [-- <args...>]
    \\  zsh-lisp test <file> [--filter <substring>] [--update-snapshots] [--json | --junit]
    \\  zsh-lisp koans [<dir>]
    \\  zsh-lisp playground [--host <ip>] [--port <n>]
    \\  zsh-lisp repl
    \\  zsh-lisp shell [--shell-backend <zsh|bash>] [--shell-bin <path>] [--shell-rc]
    \\  zsh-lisp lsp
    \\  zsh-lisp dap
    \\  zsh-lisp cache [--dir <dir>]
    \\  zsh-lisp cache clear [--dir <dir>] [--parse] [--deps] [--all]
    \\  zsh-lisp deps [--dir <dir>]
    \\  zsh-lisp init [<dir>]
    \\  zsh-lisp install [--bin-dir <dir>] [--name <file>]
    \\  zsh-lisp update [--repo <owner/name>] [--tag <tag>] [--bin-dir <dir>] [--name <file>]
    \\  zsh-lisp bench [--startup-iters <n>] [--eval-iters <n>] [--eval-backend <interpreted|compiled>] [--no-startup] [--no-eval] [--check] [--max-startup-p95-ms <n>] [--max-startup-run-p95-ms <n>] [--max-eval-ns-per-op <n>]
    \\
    \\Notes:
    \\  - `exec` prints a JSON object with stdout/stderr (UTF-8 when valid, plus base64).
    \\  - For `exec`, zsh-lisp exits with the child process’s code.
    \\  - `exec --shell` runs `<cmdline>` via a shell backend (`--shell-backend zsh|bash`, default zsh) with `pipefail` enabled,
    \\    with `$0` set to `zsh-lisp` (args start at `$1`). `--shell-bin` overrides the executable; `--shell-rc` allows reading startup files.
    \\  - `test --json` prints a machine-readable JSON summary; `test --junit` prints a JUnit XML report.
    \\  - `test --update-snapshots` updates snapshot files for `(snapshot :key <expr>)` assertions.
    \\  - `repl` history (TTY only): Up/Down arrows, `:history`/`:h`, `:!`/`:!!`, `:!N`, `:!-N`.
    \\  - `repl` shortcut: `:sh <cmdline>` runs a shell commandline via `(exec {:shell true :stdio :inherit :check false} ...)`.
    \\    History file: `$ZSH_LISP_HISTORY`, else `$XDG_STATE_HOME/zsh-lisp/history`, else `$HOME/.zsh-lisp_history`.
    \\  - `repl` stores the last three values in `*1*`/`*2*`/`*3*`, and the last error in `*e*` (a map).
    \\  - `shell` starts a shell-first interactive mode: run shell commandlines by default, and evaluate Lisp with `, <form>`.
    \\    Flags: `--shell-backend zsh|bash`, `--shell-bin <path>`, `--shell-rc`.
    \\  - `playground` starts a local web UI (default: 127.0.0.1 with an ephemeral port).
    \\  - `lsp` runs a minimal LSP server over stdio (supports formatting + completion + hover + diagnostics + go-to-definition).
    \\  - `dap` runs a minimal Debug Adapter Protocol server over stdio (stop-on-error + stack traces).
    \\  - `run` exposes script args as `*args*` (a vector of strings).
    \\  - `run --trace` enables JSON trace events for `exec`/`pipe` (printed to stderr).
    \\  - `run --trace-file <path>` writes JSON trace events for `exec`/`pipe` to a file (one JSON object per line).
    \\  - `run --eval-backend interpreted|compiled` chooses the evaluator backend (default: compiled).
    \\  - If `<file>` begins with `-`, use `zsh-lisp run -- <file>` to stop option parsing.
    \\  - If `<file>` begins with `-`, use `zsh-lisp fmt -- <file>` to stop option parsing.
    \\  - `fmt` prints formatted source to stdout (or use `--check` / `--write`).
    \\  - `fmt --check` exits with non-zero status when formatting would change.
    \\  - `fmt --write` formats files in place.
    \\  - Note: `fmt` refuses to format sources containing `;` comments unless `--drop-comments` is set (drops comments),
    \\    or `.zsh-lisp/config.zl` enables `{:fmt {:drop-comments true}}` (use `--no-config` to ignore).
    \\  - `cache` shows cache locations and can clear `.zsh-lisp/cache` (parse cache) and `.zsh-lisp/deps` (installed deps).
    \\  - `deps` reads `deps.zl`, installs deps into `.zsh-lisp/deps/`, and writes `deps.lock.zl`.
    \\  - `init` creates a small project scaffold: `README.md`, `main.zl`, `tests/basic.zl`, `.gitignore`, `.github/workflows/ci.yml`.
    \\  - `koans` writes a `koans/` directory with small, guided exercises (default: `./koans`).
    \\  - `install` copies the current executable into a bin dir (defaults to `$XDG_BIN_HOME`, else `$HOME/.local/bin`) and warns when it isn't on PATH.
    \\  - `update` downloads a prebuilt binary from GitHub Releases and replaces the current executable in place by default (Windows: downloads `*.new.exe` and prints manual replacement instructions).
    \\  - `bench` runs a small benchmark suite and prints JSON results. Use `--eval-backend compiled` to benchmark compiled eval. Use `--check` to enforce default budgets. Passing any `--max-*` budget flag disables defaults for unspecified budgets (budget flags require `--check`).
    \\
;

pub fn main() u8 {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const tiered_env = std.process.getEnvVarOwned(allocator, "ZSH_LISP_TIERED_COMPILE_AFTER_CALLS") catch |err| switch (err) {
        error.OutOfMemory => return 1,
        error.EnvironmentVariableNotFound => null,
        else => null,
    };
    if (tiered_env) |value| {
        defer allocator.free(value);
        const trimmed = std.mem.trim(u8, value, " \t\r\n");
        const after_calls = std.fmt.parseInt(usize, trimmed, 10) catch {
            std.fs.File.stderr().writeAll("Error: $ZSH_LISP_TIERED_COMPILE_AFTER_CALLS must be a non-negative integer\n") catch {};
            return 2;
        };
        _ = zsh_lisp.lisp.setTieredCompileAfterCalls(after_calls);
    }

    const args_z = std.process.argsAlloc(allocator) catch return 1;
    defer std.process.argsFree(allocator, args_z);

    if (args_z.len < 2) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    const subcommand = argSlice(args_z[1]);
    if (std.mem.eql(u8, subcommand, "-h") or std.mem.eql(u8, subcommand, "--help")) {
        writeHelp(std.fs.File.stdout()) catch {};
        return 0;
    }

    if (std.mem.eql(u8, subcommand, "exec")) {
        return runExec(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "check")) {
        return runCheck(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "fmt")) {
        return runFmt(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "run")) {
        return runScript(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "test")) {
        return runTest(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "koans")) {
        return runKoans(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "playground")) {
        return runPlayground(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "repl")) {
        return runRepl(allocator);
    }

    if (std.mem.eql(u8, subcommand, "shell")) {
        return runShell(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "lsp")) {
        return runLsp(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "dap")) {
        return runDap(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "cache")) {
        return runCache(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "deps")) {
        return runDeps(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "init")) {
        return runInit(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "install")) {
        return runInstall(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "update")) {
        return runUpdate(allocator, args_z);
    }

    if (std.mem.eql(u8, subcommand, "bench")) {
        return runBench(allocator, args_z);
    }

    writeHelp(std.fs.File.stderr()) catch {};
    return 2;
}

fn writeHelp(file: std.fs.File) !void {
    var buffer: [4096]u8 = undefined;
    var file_writer = file.writer(&buffer);
    const writer = &file_writer.interface;
    try writer.writeAll(help);
    try writer.flush();
}

fn usageError() u8 {
    writeHelp(std.fs.File.stderr()) catch {};
    return 2;
}

const ShellBackendKind = enum { zsh, bash };

fn shellBackendKindFromCliArg(backend: []const u8) ?ShellBackendKind {
    if (std.mem.eql(u8, backend, "zsh")) return .zsh;
    if (std.mem.eql(u8, backend, "bash")) return .bash;
    return null;
}

fn shellBackendKeyword(kind: ShellBackendKind) []const u8 {
    return switch (kind) {
        .zsh => "zsh",
        .bash => "bash",
    };
}

const EvalBackend = enum {
    interpreted,
    compiled,
};

fn evalBackendFromCliArg(backend: []const u8) ?EvalBackend {
    if (std.mem.eql(u8, backend, "interpreted")) return .interpreted;
    if (std.mem.eql(u8, backend, "compiled")) return .compiled;
    return null;
}

fn runExec(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var env_map: std.process.EnvMap = undefined;
    var has_env_map = false;
    defer if (has_env_map) env_map.deinit();

    var exec_options: zsh_lisp.ExecOptions = .{};
    var shell_mode = false;
    var shell_backend_kind: ShellBackendKind = .zsh;
    var shell_backend_overridden = false;
    var shell_bin: []const u8 = "zsh";
    var shell_bin_overridden = false;
    var shell_rc = false;
    const shell_arg0 = "zsh-lisp";

    var stdin_owned: ?[]u8 = null;
    defer if (stdin_owned) |buf| allocator.free(buf);

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, arg, "--shell")) {
            shell_mode = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--shell-backend")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            shell_backend_overridden = true;
            const backend = argSlice(args_z[i]);
            shell_backend_kind = shellBackendKindFromCliArg(backend) orelse return usageError();

            if (!shell_bin_overridden) {
                shell_bin = switch (shell_backend_kind) {
                    .zsh => "zsh",
                    .bash => "bash",
                };
            }

            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--shell-bin")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            shell_bin = argSlice(args_z[i]);
            shell_bin_overridden = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--shell-rc")) {
            shell_rc = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-output-bytes")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            exec_options.max_output_bytes = std.fmt.parseInt(usize, argSlice(args_z[i]), 10) catch return usageError();
            if (exec_options.max_output_bytes == 0) return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--stdin")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            if (exec_options.stdin != .none) return usageError();
            exec_options.stdin = .{ .bytes = argSlice(args_z[i]) };
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--stdin-b64")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            if (exec_options.stdin != .none) return usageError();
            stdin_owned = base64DecodeAlloc(allocator, argSlice(args_z[i])) catch |err| switch (err) {
                error.OutOfMemory => {
                    writeJsonError(stdout, "OutOfMemory") catch {};
                    return 1;
                },
                else => return usageError(),
            };
            exec_options.stdin = .{ .bytes = stdin_owned.? };
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--stdin-file")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            if (exec_options.stdin != .none) return usageError();
            exec_options.stdin = .{ .file = argSlice(args_z[i]) };
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--cwd")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            exec_options.cwd = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--env")) {
            i += 1;
            if (i >= args_z.len) return usageError();

            const assignment = argSlice(args_z[i]);
            const eq = std.mem.indexOfScalar(u8, assignment, '=') orelse return usageError();
            if (eq == 0) return usageError();

            if (!has_env_map) {
                env_map = std.process.getEnvMap(allocator) catch |err| {
                    writeJsonError(stdout, @errorName(err)) catch {};
                    return 1;
                };
                has_env_map = true;
                exec_options.env_map = &env_map;
            }

            const key = assignment[0..eq];
            const value = assignment[(eq + 1)..];
            env_map.put(key, value) catch |err| {
                writeJsonError(stdout, @errorName(err)) catch {};
                return 1;
            };

            i += 1;
            continue;
        }

        if (std.mem.startsWith(u8, arg, "--")) {
            return usageError();
        }

        break;
    }

    const cmd_start = i;
    if (args_z.len <= cmd_start) return usageError();

    if (shell_rc and !shell_mode) return usageError();
    if (shell_bin_overridden and !shell_mode) return usageError();
    if (shell_backend_overridden and !shell_mode) return usageError();

    const backend: shell_backend.ShellBackend = switch (shell_backend_kind) {
        .zsh => .{ .zsh = .{ .bin = shell_bin, .rc = shell_rc } },
        .bash => .{ .bash = .{ .bin = shell_bin, .rc = shell_rc } },
    };
    const argv_len: usize = if (shell_mode)
        backend.execArgvLen(args_z.len - (cmd_start + 1))
    else
        args_z.len - cmd_start;

    const argv = allocator.alloc([]const u8, argv_len) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(argv);

    if (shell_mode) {
        const prefix_len = backend.writeExecPrefix(argv);
        argv[prefix_len] = argSlice(args_z[cmd_start]);
        argv[prefix_len + 1] = shell_arg0;
        for (args_z[(cmd_start + 1)..], 0..) |arg_z, idx| {
            argv[prefix_len + 2 + idx] = argSlice(arg_z);
        }
    } else {
        for (argv, 0..) |*slot, idx| {
            slot.* = argSlice(args_z[cmd_start + idx]);
        }
    }

    var result = zsh_lisp.exec(allocator, argv, exec_options) catch |err| {
        writeJsonError(stdout, @errorName(err)) catch {};
        return 1;
    };
    defer result.deinit(allocator);

    const out_utf8: ?[]const u8 = if (std.unicode.utf8ValidateSlice(result.stdout)) result.stdout else null;
    const err_utf8: ?[]const u8 = if (std.unicode.utf8ValidateSlice(result.stderr)) result.stderr else null;

    const out_b64 = base64Alloc(allocator, result.stdout) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(out_b64);
    const err_b64 = base64Alloc(allocator, result.stderr) catch {
        writeJsonError(stdout, "OutOfMemory") catch {};
        return 1;
    };
    defer allocator.free(err_b64);

    const Payload = struct {
        exit: ?u8,
        signal: ?u32,
        duration_ms: u64,
        out: ?[]const u8,
        out_b64: []const u8,
        err: ?[]const u8,
        err_b64: []const u8,
    };

    const payload: Payload = .{
        .exit = result.exitCode(),
        .signal = result.signal(),
        .duration_ms = result.duration_ms,
        .out = out_utf8,
        .out_b64 = out_b64,
        .err = err_utf8,
        .err_b64 = err_b64,
    };

    std.json.Stringify.value(payload, .{}, stdout) catch return 1;
    stdout.writeByte('\n') catch return 1;
    stdout.flush() catch return 1;

    return childExitCode(payload);
}

fn runFmt(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runFmtWithIo(allocator, args_z, stdout, stderr);
}

const FmtMode = enum {
    print,
    check,
    write,
};

fn writeFmtConfigError(stderr: *std.io.Writer, path: []const u8, message: []const u8) void {
    stderr.print("Error: invalid fmt config at {s}: {s}\n", .{ path, message }) catch {};
    stderr.flush() catch {};
}

fn resolveFmtDropCommentsFromConfig(allocator: std.mem.Allocator, fmt_path: ?[]const u8, stderr: *std.io.Writer) ?bool {
    const config_bytes_limit = 1024 * 1024;

    const start_dir_owned = blk: {
        if (fmt_path) |p| {
            const abs_file = std.fs.cwd().realpathAlloc(allocator, p) catch |err| {
                writeReplError(stderr, err);
                return null;
            };
            defer allocator.free(abs_file);

            const dir_slice = std.fs.path.dirname(abs_file) orelse abs_file;
            break :blk allocator.dupe(u8, dir_slice) catch |err| {
                writeReplError(stderr, err);
                return null;
            };
        }

        break :blk std.fs.cwd().realpathAlloc(allocator, ".") catch |err| {
            writeReplError(stderr, err);
            return null;
        };
    };
    defer allocator.free(start_dir_owned);

    var current_dir: []const u8 = start_dir_owned;
    while (true) {
        const candidate = std.fs.path.join(allocator, &.{ current_dir, ".zsh-lisp", "config.zl" }) catch |err| {
            writeReplError(stderr, err);
            return null;
        };
        defer allocator.free(candidate);

        const file_opt = std.fs.openFileAbsolute(candidate, .{}) catch |err| switch (err) {
            error.FileNotFound => null,
            else => {
                writeReplError(stderr, err);
                return null;
            },
        };
        if (file_opt) |file_const| {
            var file = file_const;
            defer file.close();

            const source = file.readToEndAlloc(allocator, config_bytes_limit) catch |err| {
                writeReplError(stderr, err);
                return null;
            };
            defer allocator.free(source);

            const parts = shebang.splitShebang(source);
            const base_offset: usize = if (parts.line) |line| line.len else 0;

            const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
                .source_path = candidate,
                .source = source,
                .base_offset = base_offset,
                .source_map = null,
            });
            defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

            const config_value_opt = zsh_lisp.lisp.readOne(allocator, parts.rest) catch |err| switch (err) {
                error.EmptyInput => blk: {
                    zsh_lisp.lisp.clearReaderErrorContext();
                    break :blk null;
                },
                else => {
                    writeReplError(stderr, err);
                    return null;
                },
            };

            if (config_value_opt) |config_value_const| {
                var config_value = config_value_const;
                defer config_value.deinit(allocator);

                if (std.meta.activeTag(config_value) != .map) {
                    writeFmtConfigError(stderr, candidate, "expected a map like {{:fmt {{:drop-comments true}}}}.");
                    return null;
                }

                if (mapKeywordValue(config_value, "fmt")) |fmt_cfg| {
                    if (std.meta.activeTag(fmt_cfg) != .map) {
                        writeFmtConfigError(stderr, candidate, ":fmt must be a map.");
                        return null;
                    }

                    if (mapKeywordValue(fmt_cfg, "drop-comments")) |drop_value| {
                        return switch (drop_value) {
                            .boolean => |b| b,
                            else => {
                                writeFmtConfigError(stderr, candidate, ":fmt/:drop-comments must be true or false.");
                                return null;
                            },
                        };
                    }
                }
            }
        }

        const parent = std.fs.path.dirname(current_dir) orelse break;
        if (std.mem.eql(u8, parent, current_dir)) break;
        current_dir = parent;
    }

    return false;
}

fn runFmtWithIo(allocator: std.mem.Allocator, args_z: []const [:0]u8, stdout: *std.io.Writer, stderr: *std.io.Writer) u8 {
    const max_bytes = 16 * 1024 * 1024;

    var drop_comments = false;
    var drop_comments_explicit = false;
    var use_config = true;
    var mode: FmtMode = .print;
    var path: ?[]const u8 = null;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);

        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }

        if (std.mem.eql(u8, arg, "--drop-comments")) {
            drop_comments = true;
            drop_comments_explicit = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-config")) {
            use_config = false;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--check")) {
            if (mode != .print) return usageError();
            mode = .check;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--write")) {
            if (mode != .print) return usageError();
            mode = .write;
            i += 1;
            continue;
        }

        if (std.mem.startsWith(u8, arg, "-")) return usageError();

        if (path == null) {
            path = arg;
            i += 1;
            continue;
        }

        return usageError();
    }

    if (i < args_z.len) {
        if (path != null) return usageError();
        path = argSlice(args_z[i]);
        i += 1;
    }

    if (i != args_z.len) return usageError();

    if (mode == .write and path == null) return usageError();

    if (use_config and !drop_comments_explicit) {
        const config_drop = resolveFmtDropCommentsFromConfig(allocator, path, stderr) orelse return 1;
        if (config_drop) drop_comments = true;
    }

    const source = if (path) |p|
        std.fs.cwd().readFileAlloc(allocator, p, max_bytes) catch |err| {
            writeReplError(stderr, err);
            return 1;
        }
    else
        std.fs.File.stdin().readToEndAlloc(allocator, max_bytes) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
    defer allocator.free(source);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_parse_ctx);

    if (mode == .print) {
        formatSourceWithOptions(allocator, source, stdout, .{ .drop_comments = drop_comments }) catch |err| {
            if (err == error.CommentsNotSupported) {
                stderr.writeAll("Error: `fmt` does not preserve comments inside forms yet; refusing to format to avoid dropping them. Use `--drop-comments` to drop comments.\n") catch {};
                flushIfPossible(stderr) catch {};
                return 1;
            }
            writeReplError(stderr, err);
            return 1;
        };

        flushIfPossible(stdout) catch return 1;
        return 0;
    }

    var formatted = std.array_list.Managed(u8).init(allocator);
    defer formatted.deinit();

    formatSourceWithOptions(allocator, source, formatted.writer(), .{ .drop_comments = drop_comments }) catch |err| {
        if (err == error.CommentsNotSupported) {
            stderr.writeAll("Error: `fmt` does not preserve comments inside forms yet; refusing to format to avoid dropping them. Use `--drop-comments` to drop comments.\n") catch {};
            flushIfPossible(stderr) catch {};
            return 1;
        }
        writeReplError(stderr, err);
        return 1;
    };

    const needs_change = !std.mem.eql(u8, formatted.items, source);
    switch (mode) {
        .print => unreachable,
        .check => {
            if (!needs_change) return 0;
            if (path) |p| {
                stderr.print("Not formatted: {s}\n", .{p}) catch {};
                flushIfPossible(stderr) catch {};
            }
            return 1;
        },
        .write => {
            const p = path orelse return usageError();
            if (!needs_change) return 0;

            const stat = std.fs.cwd().statFile(p) catch |err| {
                writeReplError(stderr, err);
                return 1;
            };

            var write_buf: [8192]u8 = undefined;
            var atomic_file = std.fs.cwd().atomicFile(p, .{
                .mode = stat.mode,
                .make_path = false,
                .write_buffer = &write_buf,
            }) catch |err| {
                writeReplError(stderr, err);
                return 1;
            };
            defer atomic_file.deinit();

            atomic_file.file_writer.interface.writeAll(formatted.items) catch |err| {
                writeReplError(stderr, err);
                return 1;
            };
            atomic_file.finish() catch |err| {
                writeReplError(stderr, err);
                return 1;
            };
            return 0;
        },
    }
}

fn runScript(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runScriptWithIo(allocator, args_z, stdout, stderr);
}

const RunProgramOptions = struct {
    trace: bool = false,
    eval_backend: EvalBackend = .compiled,
};

fn runScriptWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    if (args_z.len < 3) {
        writeHelp(std.fs.File.stderr()) catch {};
        return 2;
    }

    var trace = false;
    var trace_file_path: ?[]const u8 = null;
    var eval_backend: EvalBackend = .compiled;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, arg, "--trace")) {
            trace = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--trace-file")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            trace_file_path = argSlice(args_z[i]);
            trace = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--eval-backend")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            const backend = argSlice(args_z[i]);
            eval_backend = evalBackendFromCliArg(backend) orelse return usageError();
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "-")) return usageError();
        break;
    }

    if (i >= args_z.len) return usageError();

    const path = argSlice(args_z[i]);
    i += 1;

    if (i < args_z.len and std.mem.eql(u8, argSlice(args_z[i]), "--")) i += 1;
    const args_start = i;

    const script_args = allocator.alloc([]const u8, args_z.len - args_start) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(script_args);
    for (script_args, 0..) |*slot, idx| slot.* = argSlice(args_z[args_start + idx]);

    const options: RunProgramOptions = .{ .trace = trace, .eval_backend = eval_backend };

    if (trace_file_path) |p| {
        var trace_file = std.fs.cwd().createFile(p, .{ .truncate = true }) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        defer trace_file.close();

        var trace_file_buf: [4096]u8 = undefined;
        var trace_writer = trace_file.writerStreaming(&trace_file_buf);
        const prev_writer = zsh_lisp.lisp.setTraceWriter(&trace_writer.interface);
        defer {
            trace_writer.interface.flush() catch {};
            _ = zsh_lisp.lisp.setTraceWriter(prev_writer);
        }

        return runScriptWithIoInner(allocator, path, script_args, stdout, stderr, options);
    }

    return runScriptWithIoInner(allocator, path, script_args, stdout, stderr, options);
}

fn runScriptWithIoInner(
    allocator: std.mem.Allocator,
    path: []const u8,
    script_args: []const []const u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    options: RunProgramOptions,
) u8 {
    var cache_key_path: ?[]u8 = null;
    defer if (cache_key_path) |buf| allocator.free(buf);

    var cache_key: []const u8 = path;
    cache_key_path = std.fs.cwd().realpathAlloc(allocator, path) catch null;
    if (cache_key_path) |abs| cache_key = abs;

    const stat = std.fs.cwd().statFile(cache_key) catch null;
    if (stat) |s| {
        const mtime: i64 = @intCast(s.mtime);
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const arena_allocator = arena.allocator();

        if (options.eval_backend == .compiled) {
            const cached_opt = zsh_lisp.lisp.readCacheForFileNoCopyCompiledAlloc(arena_allocator, std.fs.cwd(), cache_key, s.size, mtime, null) catch |err| {
                writeReplError(stderr, err);
                return 1;
            };
            if (cached_opt) |cached_const| {
                var cached = cached_const;
                runCachedProgram(
                    arena_allocator,
                    cached.forms,
                    cached.compiled_forms,
                    &cached.source_map,
                    cached.base_offset,
                    path,
                    script_args,
                    stdout,
                    stderr,
                    options,
                ) catch |err| {
                    writeReplError(stderr, err);
                    return 1;
                };
                stdout.flush() catch return 1;
                return 0;
            }
        } else {
            const cached_opt = zsh_lisp.lisp.readCacheForFileNoCopyAlloc(arena_allocator, std.fs.cwd(), cache_key, s.size, mtime, null) catch |err| {
                writeReplError(stderr, err);
                return 1;
            };
            if (cached_opt) |cached_const| {
                var cached = cached_const;
                runCachedProgram(
                    arena_allocator,
                    cached.forms,
                    null,
                    &cached.source_map,
                    cached.base_offset,
                    path,
                    script_args,
                    stdout,
                    stderr,
                    options,
                ) catch |err| {
                    writeReplError(stderr, err);
                    return 1;
                };
                stdout.flush() catch return 1;
                return 0;
            }
        }
    }

    const source = std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    runProgram(allocator, source, path, script_args, stdout, stderr, options) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    stdout.flush() catch return 1;
    return 0;
}

fn evalTopLevelForms(
    allocator: std.mem.Allocator,
    env: *zsh_lisp.lisp.Env,
    forms: []const zsh_lisp.lisp.Value,
    compiled_forms: ?[]const zsh_lisp.lisp.Lambda.CompiledExpr,
    options: RunProgramOptions,
) anyerror!zsh_lisp.lisp.Value {
    if (forms.len == 0) return .nil;

    if (options.trace) {
        const list_items = try allocator.alloc(zsh_lisp.lisp.Value, forms.len + 2);
        list_items[0] = .{ .symbol = try allocator.dupe(u8, "with-exec") };

        const opts_entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, 1);
        opts_entries[0] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "trace") },
            .value = .{ .boolean = true },
        };
        list_items[1] = .{ .map = opts_entries };
        for (forms, 0..) |form, idx| list_items[2 + idx] = form;

        return switch (options.eval_backend) {
            .interpreted => zsh_lisp.lisp.eval(allocator, env, .{ .list = list_items }),
            .compiled => blk: {
                const wrapped = [_]zsh_lisp.lisp.Value{.{ .list = list_items }};
                break :blk zsh_lisp.lisp.evalFormsCompiled(allocator, env, wrapped[0..]);
            },
        };
    }

    if (options.eval_backend == .compiled) {
        if (compiled_forms) |compiled| {
            return zsh_lisp.lisp.evalCompiledForms(allocator, env, compiled);
        }
        return zsh_lisp.lisp.evalFormsCompiled(allocator, env, forms);
    }

    var last: zsh_lisp.lisp.Value = .nil;
    errdefer last.deinit(allocator);
    for (forms) |form| {
        const next = try zsh_lisp.lisp.eval(allocator, env, form);
        last.deinit(allocator);
        last = next;
    }
    return last;
}

fn runBench(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runBenchWithIo(allocator, args_z, stdout, stderr);
}

fn runBenchWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    var startup_iters: usize = 20;
    var eval_iters: usize = 100_000;
    var eval_backend: EvalBackend = .interpreted;
    var run_startup = true;
    var run_eval = true;
    var check_budgets = false;
    var max_startup_p95_ms: ?u64 = null;
    var max_startup_run_p95_ms: ?u64 = null;
    var max_eval_ns_per_op: ?u64 = null;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--no-startup")) {
            run_startup = false;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--no-eval")) {
            run_eval = false;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--startup-iters")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            startup_iters = std.fmt.parseInt(usize, argSlice(args_z[i]), 10) catch return usageError();
            if (startup_iters == 0) return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--eval-iters")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            eval_iters = std.fmt.parseInt(usize, argSlice(args_z[i]), 10) catch return usageError();
            if (eval_iters == 0) return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--eval-backend")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            const backend = argSlice(args_z[i]);
            eval_backend = evalBackendFromCliArg(backend) orelse return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--check")) {
            check_budgets = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-startup-p95-ms")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            max_startup_p95_ms = std.fmt.parseInt(u64, argSlice(args_z[i]), 10) catch return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-startup-run-p95-ms")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            max_startup_run_p95_ms = std.fmt.parseInt(u64, argSlice(args_z[i]), 10) catch return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-eval-ns-per-op")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            max_eval_ns_per_op = std.fmt.parseInt(u64, argSlice(args_z[i]), 10) catch return usageError();
            i += 1;
            continue;
        }

        return usageError();
    }

    if (!run_startup and !run_eval) return usageError();

    var budgets: BenchBudgets = .{
        .max_startup_p95_ms = max_startup_p95_ms,
        .max_startup_run_p95_ms = max_startup_run_p95_ms,
        .max_eval_ns_per_op = max_eval_ns_per_op,
    };

    budgets = benchBudgetsWithDefaults(run_startup, run_eval, check_budgets, budgets);

    if (!validateBenchBudgetFlags(run_startup, run_eval, check_budgets, budgets)) return usageError();

    const output = BenchOutput.collect(allocator, .{
        .startup_iters = startup_iters,
        .eval_iters = eval_iters,
        .eval_backend = eval_backend,
        .run_startup = run_startup,
        .run_eval = run_eval,
    }) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };

    std.json.Stringify.value(output, .{}, stdout) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    stdout.writeByte('\n') catch return 1;
    stdout.flush() catch return 1;

    if (check_budgets) {
        const violations = benchBudgetViolations(output, budgets);
        if (violations.count() != 0) {
            writeBenchBudgetViolations(stderr, violations) catch {};
            stderr.flush() catch {};
            return 1;
        }
    }

    return 0;
}

const BenchOptions = struct {
    startup_iters: usize,
    eval_iters: usize,
    eval_backend: EvalBackend,
    run_startup: bool,
    run_eval: bool,
};

const StartupHelpBench = struct {
    iterations: usize,
    min_ms: u64,
    p50_ms: u64,
    p95_ms: u64,
    max_ms: u64,
};

const StartupRunBench = struct {
    iterations: usize,
    min_ms: u64,
    p50_ms: u64,
    p95_ms: u64,
    max_ms: u64,
};

const StartupBenchSummary = struct {
    min_ms: u64,
    p50_ms: u64,
    p95_ms: u64,
    max_ms: u64,
};

const EvalBench = struct {
    backend: []const u8,
    iterations: usize,
    total_ms: u64,
    ns_per_op: u64,
};

const BenchOutput = struct {
    version: u8 = 3,
    startup_help: ?StartupHelpBench = null,
    startup_run: ?StartupRunBench = null,
    eval: ?EvalBench = null,

    fn collect(allocator: std.mem.Allocator, options: BenchOptions) anyerror!BenchOutput {
        var out: BenchOutput = .{};

        if (options.run_startup) {
            out.startup_help = try benchStartupHelp(allocator, options.startup_iters);
            out.startup_run = try benchStartupRun(allocator, options.startup_iters);
        }

        if (options.run_eval) {
            out.eval = switch (options.eval_backend) {
                .interpreted => try benchEvalInterpreted(allocator, options.eval_iters),
                .compiled => try benchEvalCompiled(allocator, options.eval_iters),
            };
        }

        return out;
    }
};

const BenchBudgets = struct {
    max_startup_p95_ms: ?u64 = null,
    max_startup_run_p95_ms: ?u64 = null,
    max_eval_ns_per_op: ?u64 = null,
};

fn benchBudgetsWithDefaults(run_startup: bool, run_eval: bool, check_budgets: bool, budgets: BenchBudgets) BenchBudgets {
    if (!check_budgets) return budgets;
    if (budgets.max_startup_p95_ms != null or budgets.max_startup_run_p95_ms != null or budgets.max_eval_ns_per_op != null) return budgets;
    return defaultBenchBudgets(run_startup, run_eval);
}

fn defaultBenchBudgets(run_startup: bool, run_eval: bool) BenchBudgets {
    const default_max_startup_p95_ms: u64 = 200;
    const default_max_startup_run_p95_ms: u64 = 300;
    const default_max_eval_ns_per_op: u64 = 250_000;

    return .{
        .max_startup_p95_ms = if (run_startup) default_max_startup_p95_ms else null,
        .max_startup_run_p95_ms = if (run_startup) default_max_startup_run_p95_ms else null,
        .max_eval_ns_per_op = if (run_eval) default_max_eval_ns_per_op else null,
    };
}

const BenchBudgetViolation = struct {
    actual: u64,
    max: u64,
};

const BenchBudgetViolations = struct {
    startup_p95_ms: ?BenchBudgetViolation = null,
    startup_run_p95_ms: ?BenchBudgetViolation = null,
    eval_ns_per_op: ?BenchBudgetViolation = null,

    fn count(self: BenchBudgetViolations) usize {
        var total: usize = 0;
        if (self.startup_p95_ms != null) total += 1;
        if (self.startup_run_p95_ms != null) total += 1;
        if (self.eval_ns_per_op != null) total += 1;
        return total;
    }
};

fn validateBenchBudgetFlags(run_startup: bool, run_eval: bool, check_budgets: bool, budgets: BenchBudgets) bool {
    if (check_budgets) {
        if (budgets.max_startup_p95_ms == null and budgets.max_startup_run_p95_ms == null and budgets.max_eval_ns_per_op == null) return false;
        if (!run_startup and (budgets.max_startup_p95_ms != null or budgets.max_startup_run_p95_ms != null)) return false;
        if (!run_eval and budgets.max_eval_ns_per_op != null) return false;
        return true;
    }

    if (budgets.max_startup_p95_ms != null or budgets.max_startup_run_p95_ms != null or budgets.max_eval_ns_per_op != null) return false;
    return true;
}

fn benchBudgetViolations(output: BenchOutput, budgets: BenchBudgets) BenchBudgetViolations {
    var violations: BenchBudgetViolations = .{};

    if (budgets.max_startup_p95_ms) |max| {
        if (output.startup_help) |bench| {
            if (bench.p95_ms > max) violations.startup_p95_ms = .{ .actual = bench.p95_ms, .max = max };
        }
    }

    if (budgets.max_startup_run_p95_ms) |max| {
        if (output.startup_run) |bench| {
            if (bench.p95_ms > max) violations.startup_run_p95_ms = .{ .actual = bench.p95_ms, .max = max };
        }
    }

    if (budgets.max_eval_ns_per_op) |max| {
        if (output.eval) |bench| {
            if (bench.ns_per_op > max) violations.eval_ns_per_op = .{ .actual = bench.ns_per_op, .max = max };
        }
    }

    return violations;
}

fn writeBenchBudgetViolations(stderr: *std.io.Writer, violations: BenchBudgetViolations) !void {
    if (violations.startup_p95_ms) |v| {
        try stderr.print("bench budget exceeded: startup_help.p95_ms {d}ms > {d}ms\n", .{ v.actual, v.max });
    }
    if (violations.startup_run_p95_ms) |v| {
        try stderr.print("bench budget exceeded: startup_run.p95_ms {d}ms > {d}ms\n", .{ v.actual, v.max });
    }
    if (violations.eval_ns_per_op) |v| {
        try stderr.print("bench budget exceeded: eval.ns_per_op {d}ns > {d}ns\n", .{ v.actual, v.max });
    }
    try stderr.print("FAIL {d} budget(s) exceeded\n", .{violations.count()});
}

fn benchStartupHelp(allocator: std.mem.Allocator, iterations: usize) anyerror!StartupHelpBench {
    const self_path = try std.fs.selfExePathAlloc(allocator);
    defer allocator.free(self_path);

    const argv = [_][]const u8{ self_path, "--help" };
    const durations_ms = try allocator.alloc(u64, iterations);
    defer allocator.free(durations_ms);

    for (durations_ms) |*slot| {
        const duration_ns = try timeChildRunNs(allocator, &argv);
        slot.* = duration_ns / std.time.ns_per_ms;
    }

    insertionSortU64Ascending(durations_ms);

    const summary = startupBenchSummaryFromSortedDurations(durations_ms);

    return .{
        .iterations = iterations,
        .min_ms = summary.min_ms,
        .p50_ms = summary.p50_ms,
        .p95_ms = summary.p95_ms,
        .max_ms = summary.max_ms,
    };
}

fn benchStartupRun(allocator: std.mem.Allocator, iterations: usize) anyerror!StartupRunBench {
    const self_path = try std.fs.selfExePathAlloc(allocator);
    defer allocator.free(self_path);

    var nonce: [8]u8 = undefined;
    std.crypto.random.bytes(&nonce);
    const nonce_hex = std.fmt.bytesToHex(nonce, .lower);

    const bench_dir = try std.fs.path.join(allocator, &.{ ".zsh-lisp", "bench", nonce_hex[0..] });
    defer allocator.free(bench_dir);

    try std.fs.cwd().makePath(bench_dir);
    defer std.fs.cwd().deleteTree(bench_dir) catch {};

    const script_path = try std.fs.path.join(allocator, &.{ bench_dir, "main.zl" });
    defer allocator.free(script_path);

    {
        var file = try std.fs.cwd().createFile(script_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll("(+ 1 2)\n");
    }

    const argv = [_][]const u8{ self_path, "run", "main.zl" };

    _ = try timeChildRunNsWithCwd(allocator, &argv, bench_dir);

    const durations_ms = try allocator.alloc(u64, iterations);
    defer allocator.free(durations_ms);

    for (durations_ms) |*slot| {
        const duration_ns = try timeChildRunNsWithCwd(allocator, &argv, bench_dir);
        slot.* = duration_ns / std.time.ns_per_ms;
    }

    insertionSortU64Ascending(durations_ms);

    const summary = startupBenchSummaryFromSortedDurations(durations_ms);

    return .{
        .iterations = iterations,
        .min_ms = summary.min_ms,
        .p50_ms = summary.p50_ms,
        .p95_ms = summary.p95_ms,
        .max_ms = summary.max_ms,
    };
}

fn benchEvalInterpreted(allocator: std.mem.Allocator, iterations: usize) anyerror!EvalBench {
    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    const form = try zsh_lisp.lisp.readOne(allocator, "(+ 1 2 3 4 5 6 7 8 9 10)");
    defer {
        var tmp = form;
        tmp.deinit(allocator);
    }

    var timer = try std.time.Timer.start();
    for (0..iterations) |_| {
        var value = try zsh_lisp.lisp.eval(allocator, env, form);
        value.deinit(allocator);
    }
    const total_ns = timer.read();
    const iterations_u64: u64 = @intCast(iterations);

    return .{
        .backend = "interpreted",
        .iterations = iterations,
        .total_ms = total_ns / std.time.ns_per_ms,
        .ns_per_op = if (iterations == 0) 0 else total_ns / iterations_u64,
    };
}

fn benchEvalCompiled(allocator: std.mem.Allocator, iterations: usize) anyerror!EvalBench {
    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    var form = try zsh_lisp.lisp.readOne(allocator, "(+ 1 2 3 4 5 6 7 8 9 10)");
    defer form.deinit(allocator);

    const forms = [_]zsh_lisp.lisp.Value{form};
    var compiled = try zsh_lisp.lisp.compileForms(allocator, forms[0..]);
    defer compiled.deinit();

    var warm = try zsh_lisp.lisp.evalCompiledForms(allocator, env, compiled.body);
    warm.deinit(allocator);

    var timer = try std.time.Timer.start();
    for (0..iterations) |_| {
        var value = try zsh_lisp.lisp.evalCompiledForms(allocator, env, compiled.body);
        value.deinit(allocator);
    }
    const total_ns = timer.read();
    const iterations_u64: u64 = @intCast(iterations);

    return .{
        .backend = "compiled",
        .iterations = iterations,
        .total_ms = total_ns / std.time.ns_per_ms,
        .ns_per_op = if (iterations == 0) 0 else total_ns / iterations_u64,
    };
}

fn timeChildRunNs(allocator: std.mem.Allocator, argv: []const []const u8) anyerror!u64 {
    return timeChildRunNsWithCwd(allocator, argv, null);
}

fn timeChildRunNsWithCwd(allocator: std.mem.Allocator, argv: []const []const u8, cwd: ?[]const u8) anyerror!u64 {
    var timer = try std.time.Timer.start();

    var child = std.process.Child.init(argv, allocator);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    child.cwd = cwd;

    try child.spawn();
    const term = try child.wait();
    switch (term) {
        .Exited => |code| if (code != 0) return error.BenchChildFailed,
        else => return error.BenchChildFailed,
    }

    return timer.read();
}

fn startupBenchSummaryFromSortedDurations(durations_ms: []const u64) StartupBenchSummary {
    std.debug.assert(durations_ms.len > 0);

    return .{
        .min_ms = durations_ms[0],
        .max_ms = durations_ms[durations_ms.len - 1],
        .p50_ms = durations_ms[(durations_ms.len - 1) / 2],
        .p95_ms = durations_ms[((durations_ms.len - 1) * 95) / 100],
    };
}

fn insertionSortU64Ascending(values: []u64) void {
    var idx: usize = 1;
    while (idx < values.len) : (idx += 1) {
        var j: usize = idx;
        while (j > 0) : (j -= 1) {
            if (values[j] >= values[j - 1]) break;
            const tmp = values[j - 1];
            values[j - 1] = values[j];
            values[j] = tmp;
        }
    }
}

fn runCheck(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runCheckWithIo(allocator, args_z, stderr);
}

const CheckSeverity = enum {
    @"error",
    warning,
};

fn checkSeverityForDiagnosticKind(kind: zsh_lisp.lisp.DiagnosticKind) CheckSeverity {
    return switch (kind) {
        .unbound_symbol => .@"error",
        .unused_local => .warning,
        .unreachable_form => .warning,
        .suspicious_exec => .@"error",
        .suspicious_exec_arg => .@"error",
        .suspicious_pipe => .@"error",
        .suspicious_pipe_arg => .@"error",
        .unsafe_shell_exec => .@"error",
        .unchecked_exit => .warning,
    };
}

fn runCheckWithIo(allocator: std.mem.Allocator, args_z: []const [:0]u8, stderr: *std.io.Writer) u8 {
    var warnings_as_errors = true;
    var path: ?[]const u8 = null;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);

        if (std.mem.eql(u8, arg, "--ci")) {
            warnings_as_errors = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--dev")) {
            warnings_as_errors = false;
            i += 1;
            continue;
        }

        if (path == null) {
            path = arg;
            i += 1;
            continue;
        }

        return usageError();
    }

    const path_slice = path orelse return usageError();

    const abs_path = std.fs.cwd().realpathAlloc(allocator, path_slice) catch |err| switch (err) {
        error.OutOfMemory => {
            writeReplError(stderr, err);
            return 1;
        },
        else => null,
    };
    defer if (abs_path) |buf| allocator.free(buf);

    const cache_key = abs_path orelse path_slice;

    const source = std.fs.cwd().readFileAlloc(allocator, path_slice, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = path_slice,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_parse_ctx);

    const stat = std.fs.cwd().statFile(cache_key) catch null;
    const mtime: i64 = if (stat) |s| @intCast(s.mtime) else 0;

    var parsed = zsh_lisp.lisp.readAllWithSourceMapCached(allocator, std.fs.cwd(), cache_key, parts.rest, .{
        .source_len = @intCast(source.len),
        .source_mtime = mtime,
        .base_offset = @intCast(base_offset),
    }, null) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer parsed.source_map.deinit(allocator);
    const forms = parsed.forms;
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    const diags = zsh_lisp.lisp.checkFormsWithSourcePath(allocator, forms, cache_key) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(diags);

    if (diags.len == 0) return 0;

    var error_count: usize = 0;
    var warning_count: usize = 0;

    for (diags) |diag| {
        const severity = checkSeverityForDiagnosticKind(diag.kind);
        switch (severity) {
            .@"error" => error_count += 1,
            .warning => warning_count += 1,
        }
        writeCheckDiagnostic(stderr, path_slice, source, base_offset, &parsed.source_map, diag, severity) catch {};
    }

    const fail_count: usize = error_count + (if (warnings_as_errors) warning_count else 0);
    if (fail_count == 0) {
        stderr.print("OK {d} error(s), {d} warning(s)\n", .{ error_count, warning_count }) catch {};
        stderr.flush() catch {};
        return 0;
    }

    if (warnings_as_errors and error_count == 0 and warning_count > 0) {
        stderr.print(
            "FAIL {d} error(s), {d} warning(s) (warnings treated as errors; use `zsh-lisp check --dev` to ignore warnings)\n",
            .{ error_count, warning_count },
        ) catch {};
    } else {
        stderr.print("FAIL {d} error(s), {d} warning(s)\n", .{ error_count, warning_count }) catch {};
    }
    stderr.flush() catch {};
    return 1;
}

const CheckLineColumn = struct {
    line: usize,
    column: usize,
};

fn checkLineColumnFromByteIndex(text: []const u8, byte_index: usize) CheckLineColumn {
    var line: usize = 1;
    var column: usize = 1;

    const limit = @min(byte_index, text.len);
    for (text[0..limit]) |ch| {
        if (ch == '\n') {
            line += 1;
            column = 1;
            continue;
        }
        column += 1;
    }

    return .{ .line = line, .column = column };
}

fn writeCheckDiagnostic(
    stderr: anytype,
    path: []const u8,
    source: []const u8,
    base_offset: usize,
    source_map: *const zsh_lisp.lisp.SourceMap,
    diag: zsh_lisp.lisp.Diagnostic,
    severity: CheckSeverity,
) anyerror!void {
    const severity_text = switch (severity) {
        .@"error" => "Error",
        .warning => "Warning",
    };

    if (spanForSlice(source_map, diag.symbol)) |token_span| {
        const loc = checkLineColumnFromByteIndex(source, base_offset + token_span.start);
        try stderr.print("{s}:{d}:{d}: ", .{ path, loc.line, loc.column });
    }

    switch (diag.kind) {
        .unbound_symbol => try stderr.print("{s}: Unbound symbol: {s}\n", .{ severity_text, diag.symbol }),
        .unused_local => try stderr.print("{s}: Unused local: {s}\n", .{ severity_text, diag.symbol }),
        .unreachable_form => try stderr.print("{s}: Unreachable form: {s}\n", .{ severity_text, diag.symbol }),
        .suspicious_exec => try stderr.print(
            "{s}: Suspicious exec commandline (missing :shell true?): {s}\n",
            .{ severity_text, diag.symbol },
        ),
        .suspicious_exec_arg => try stderr.print(
            "{s}: Suspicious exec argv argument (globs/tilde won't expand without :shell true): {s}\n",
            .{ severity_text, diag.symbol },
        ),
        .suspicious_pipe => try stderr.print(
            "{s}: Suspicious pipe stage commandline (pipe stages are argv; split args or use exec with :shell true): {s}\n",
            .{ severity_text, diag.symbol },
        ),
        .suspicious_pipe_arg => try stderr.print(
            "{s}: Suspicious pipe argv argument (globs/tilde won't expand in pipe stages): {s}\n",
            .{ severity_text, diag.symbol },
        ),
        .unsafe_shell_exec => try stderr.print("{s}: Unsafe :shell exec command (non-literal string): {s}\n", .{ severity_text, diag.symbol }),
        .unchecked_exit => try stderr.print("{s}: Exit checks disabled (:check false)\n", .{severity_text}),
    }
}

fn runTest(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runTestWithIo(allocator, args_z, stdout, stderr);
}

fn runTestWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    const prev_stdout = zsh_lisp.lisp.setStdoutWriter(stdout);
    defer _ = zsh_lisp.lisp.setStdoutWriter(prev_stdout);
    const prev_stderr = zsh_lisp.lisp.setStderrWriter(stderr);
    defer _ = zsh_lisp.lisp.setStderrWriter(prev_stderr);

    var path: ?[]const u8 = null;
    var filter: ?[]const u8 = null;
    var json_output = false;
    var junit_output = false;
    var update_snapshots = false;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--json")) {
            json_output = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--junit")) {
            junit_output = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--update-snapshots")) {
            update_snapshots = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--filter")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            filter = argSlice(args_z[i]);
            i += 1;
            continue;
        }

        if (path == null) {
            path = arg;
            i += 1;
            continue;
        }

        return usageError();
    }

    if (json_output and junit_output) return usageError();

    const path_slice = path orelse return usageError();

    const source = std.fs.cwd().readFileAlloc(allocator, path_slice, 16 * 1024 * 1024) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(source);

    const env = zsh_lisp.lisp.initCoreEnv(allocator) catch return 1;
    defer env.teardown();

    zsh_lisp.lisp.setLoadDirFromPath(allocator, env, path_slice) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = path_slice,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_parse_ctx);

    var parsed = zsh_lisp.lisp.readAllWithSourceMap(allocator, parts.rest) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer parsed.source_map.deinit(allocator);

    const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = path_slice,
        .source = source,
        .base_offset = base_offset,
        .source_map = &parsed.source_map,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

    const forms = parsed.forms;
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    for (forms) |form| {
        var out = zsh_lisp.lisp.eval(allocator, env, form) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        out.deinit(allocator);
    }

    const snapshot_path = testSnapshotFilePathAlloc(allocator, path_slice) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer allocator.free(snapshot_path);

    var run_ast = makeRunTestsForm(allocator, filter, snapshot_path, update_snapshots) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer run_ast.deinit(allocator);

    var summary = zsh_lisp.lisp.eval(allocator, env, run_ast) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer summary.deinit(allocator);

    const failed = mapKeywordInt(summary, "failed") orelse {
        zsh_lisp.lisp.writeValue(stderr, summary) catch {};
        stderr.writeByte('\n') catch {};
        stderr.flush() catch {};
        return 1;
    };
    const total = mapKeywordInt(summary, "total") orelse 0;
    const passed = mapKeywordInt(summary, "passed") orelse 0;

    if (json_output) {
        const json_failures = allocJsonTestFailures(allocator, summary) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        defer allocator.free(json_failures);

        const Payload = struct {
            total: i64,
            passed: i64,
            failed: i64,
            failures: []const JsonTestFailure,
        };

        const payload: Payload = .{
            .total = total,
            .passed = passed,
            .failed = failed,
            .failures = json_failures,
        };

        std.json.Stringify.value(payload, .{}, stdout) catch return 1;
        stdout.writeByte('\n') catch return 1;
        stdout.flush() catch return 1;

        if (failed > 0) {
            writeTestFailures(stderr, summary);
            stderr.flush() catch {};
            return 1;
        }

        return 0;
    }

    if (junit_output) {
        const results = allocTestResults(allocator, summary) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        defer allocator.free(results);

        writeJUnitXml(stdout, path_slice, total, failed, results) catch |err| {
            writeReplError(stderr, err);
            return 1;
        };
        stdout.flush() catch return 1;

        if (failed > 0) {
            writeTestFailures(stderr, summary);
            stderr.flush() catch {};
            return 1;
        }

        return 0;
    }

    if (failed > 0) {
        writeTestFailures(stderr, summary);
        stderr.print("FAIL {d}/{d} tests\n", .{ failed, total }) catch {};
        stderr.flush() catch {};
        return 1;
    }

    stdout.print("PASS {d} tests\n", .{total}) catch return 1;
    stdout.flush() catch return 1;
    return 0;
}

fn runDeps(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runDepsWithIo(allocator, args_z, stdout, stderr);
}

fn runCache(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runCacheWithIo(allocator, args_z, stdout, stderr);
}

fn runInstall(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runInstallWithIo(allocator, args_z, stdout, stderr);
}

fn failWithError(stderr: *std.io.Writer, err: anyerror) u8 {
    stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
    stderr.flush() catch {};
    return 1;
}

fn failWithMessage(stderr: *std.io.Writer, message: []const u8) u8 {
    stderr.writeAll(message) catch {};
    stderr.flush() catch {};
    return 1;
}

fn pathDirIsOnPath(allocator: std.mem.Allocator, bin_dir_input: []const u8, bin_dir_abs: []const u8) bool {
    const path_env = std.process.getEnvVarOwned(allocator, "PATH") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return false,
        else => return true,
    };
    defer allocator.free(path_env);

    const candidate_input = if (std.fs.path.isAbsolute(bin_dir_input)) bin_dir_input else bin_dir_abs;
    const candidates = [_][]const u8{
        trimTrailingPathSeparators(candidate_input),
        trimTrailingPathSeparators(bin_dir_abs),
    };

    var it = std.mem.splitScalar(u8, path_env, std.fs.path.delimiter);
    while (it.next()) |raw| {
        var entry = std.mem.trim(u8, raw, " \t\r\n");
        if (entry.len == 0) continue;
        if (entry.len >= 2 and entry[0] == '"' and entry[entry.len - 1] == '"') entry = entry[1 .. entry.len - 1];
        entry = trimTrailingPathSeparators(entry);
        if (entry.len == 0) continue;

        if (pathDirMatchesAny(entry, candidates[0..])) return true;

        const entry_abs = std.fs.cwd().realpathAlloc(allocator, entry) catch null;
        if (entry_abs) |abs| {
            defer allocator.free(abs);
            if (pathDirMatchesAny(trimTrailingPathSeparators(abs), candidates[0..])) return true;
        }
    }

    return false;
}

fn pathDirMatchesAny(path: []const u8, candidates: []const []const u8) bool {
    for (candidates) |candidate| {
        if (candidate.len == 0) continue;
        if (builtin.os.tag == .windows) {
            if (pathDirEqlWindows(path, candidate)) return true;
        } else {
            if (std.mem.eql(u8, path, candidate)) return true;
        }
    }
    return false;
}

fn pathDirEqlWindows(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const na: u8 = if (ca == '/') '\\' else ca;
        const nb: u8 = if (cb == '/') '\\' else cb;
        if (std.ascii.toLower(na) != std.ascii.toLower(nb)) return false;
    }
    return true;
}

fn trimTrailingPathSeparators(input: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    const seps = if (builtin.os.tag == .windows) "\\/" else "/";
    const without = std.mem.trimRight(u8, trimmed, seps);
    if (without.len == 0 and trimmed.len != 0) return trimmed[0..1];

    if (builtin.os.tag == .windows) {
        if (without.len == 2 and trimmed.len >= 3) {
            if (std.ascii.isAlphabetic(without[0]) and without[1] == ':' and (trimmed[2] == '\\' or trimmed[2] == '/')) {
                return trimmed[0..3];
            }
        }
    }

    return without;
}

fn runCacheWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    var dir_path: []const u8 = ".";

    const action = if (args_z.len >= 3 and std.mem.eql(u8, argSlice(args_z[2]), "clear"))
        CacheAction.clear
    else
        CacheAction.show;

    var clear_parse = false;
    var clear_deps = false;
    var clear_all = false;

    var i: usize = switch (action) {
        .show => 2,
        .clear => 3,
    };
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--dir")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            dir_path = argSlice(args_z[i]);
            i += 1;
            continue;
        }

        switch (action) {
            .show => return usageError(),
            .clear => {
                if (std.mem.eql(u8, arg, "--parse")) {
                    clear_parse = true;
                    i += 1;
                    continue;
                }
                if (std.mem.eql(u8, arg, "--deps")) {
                    clear_deps = true;
                    i += 1;
                    continue;
                }
                if (std.mem.eql(u8, arg, "--all")) {
                    clear_all = true;
                    i += 1;
                    continue;
                }
                return usageError();
            },
        }
    }

    const project_abs = std.fs.cwd().realpathAlloc(allocator, dir_path) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(project_abs);

    var project_dir = std.fs.openDirAbsolute(project_abs, .{}) catch |err| {
        return failWithError(stderr, err);
    };
    defer project_dir.close();

    switch (action) {
        .show => {
            const parse_cache_path = ".zsh-lisp/cache/parse";
            const deps_path = ".zsh-lisp/deps";
            const deps_lock_path = "deps.lock.zl";

            stdout.print("dir: {s}\n", .{project_abs}) catch return 1;
            stdout.print("parse-cache: {s}\n", .{if (dirExists(project_dir, parse_cache_path)) "present" else "missing"}) catch return 1;
            stdout.print("deps-dir: {s}\n", .{if (dirExists(project_dir, deps_path)) "present" else "missing"}) catch return 1;
            stdout.print("deps-lock: {s}\n", .{if (fileExists(project_dir, deps_lock_path)) "present" else "missing"}) catch return 1;
            stdout.flush() catch return 1;
            return 0;
        },
        .clear => {
            if (!clear_all and !clear_parse and !clear_deps) clear_parse = true;

            if (clear_all) {
                removePathIfExists(project_dir, ".zsh-lisp") catch |err| {
                    return failWithError(stderr, err);
                };
                stdout.writeAll("Cleared .zsh-lisp\n") catch return 1;
                stdout.flush() catch return 1;
                return 0;
            }

            if (clear_parse) {
                removePathIfExists(project_dir, ".zsh-lisp/cache") catch |err| {
                    return failWithError(stderr, err);
                };
                stdout.writeAll("Cleared .zsh-lisp/cache\n") catch return 1;
            }

            if (clear_deps) {
                removePathIfExists(project_dir, ".zsh-lisp/deps") catch |err| {
                    return failWithError(stderr, err);
                };
                stdout.writeAll("Cleared .zsh-lisp/deps\n") catch return 1;
            }

            stdout.flush() catch return 1;
            return 0;
        },
    }
}

fn runInstallWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    var bin_dir_arg: ?[]const u8 = null;
    var name_arg: ?[]const u8 = null;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--bin-dir")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            bin_dir_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--name")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            name_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        return usageError();
    }

    const src_path = std.fs.selfExePathAlloc(allocator) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(src_path);

    var bin_dir_owned: ?[]u8 = null;
    defer if (bin_dir_owned) |buf| allocator.free(buf);

    const bin_dir_input: []const u8 = bin_dir_arg orelse blk: {
        const xdg_bin_home = std.process.getEnvVarOwned(allocator, "XDG_BIN_HOME") catch |err| switch (err) {
            error.EnvironmentVariableNotFound => null,
            else => return failWithError(stderr, err),
        };
        if (xdg_bin_home) |dir_path| {
            bin_dir_owned = dir_path;
            break :blk bin_dir_owned.?;
        }

        const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
            error.EnvironmentVariableNotFound => return failWithMessage(stderr, "Error: no default bin dir (set $XDG_BIN_HOME or $HOME, or pass --bin-dir)\n"),
            else => return failWithError(stderr, err),
        };
        defer allocator.free(home);

        bin_dir_owned = std.fs.path.join(allocator, &.{ home, ".local", "bin" }) catch |err| {
            return failWithError(stderr, err);
        };
        break :blk bin_dir_owned.?;
    };

    std.fs.cwd().makePath(bin_dir_input) catch |err| {
        return failWithError(stderr, err);
    };

    const bin_dir_abs = std.fs.cwd().realpathAlloc(allocator, bin_dir_input) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(bin_dir_abs);

    const name = name_arg orelse std.fs.path.basename(src_path);
    if (name.len == 0) return usageError();
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return usageError();
    if (std.mem.indexOfScalar(u8, name, '/') != null) return usageError();
    if (std.mem.indexOfScalar(u8, name, '\\') != null) return usageError();

    const dest_path = std.fs.path.join(allocator, &.{ bin_dir_abs, name }) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(dest_path);

    if (std.mem.eql(u8, src_path, dest_path)) {
        stdout.print("Already installed: {s}\n", .{dest_path}) catch return 1;
        stdout.flush() catch return 1;
        if (!pathDirIsOnPath(allocator, bin_dir_input, bin_dir_abs)) {
            stderr.print("Note: {s} is not on PATH.\n", .{bin_dir_abs}) catch {};
            stderr.flush() catch {};
        }
        return 0;
    }

    var src_file = std.fs.openFileAbsolute(src_path, .{}) catch |err| {
        return failWithError(stderr, err);
    };
    defer src_file.close();

    var dest_dir = std.fs.openDirAbsolute(bin_dir_abs, .{}) catch |err| {
        return failWithError(stderr, err);
    };
    defer dest_dir.close();

    var atomic_buf: [4096]u8 = undefined;
    var atomic_file = dest_dir.atomicFile(name, .{
        .mode = if (builtin.os.tag == .windows) 0 else 0o755,
        .make_path = false,
        .write_buffer = atomic_buf[0..],
    }) catch |err| {
        return failWithError(stderr, err);
    };
    defer atomic_file.deinit();

    copyFileAll(src_file, &atomic_file.file_writer.interface) catch |err| {
        return failWithError(stderr, err);
    };
    atomic_file.finish() catch |err| {
        return failWithError(stderr, err);
    };

    stdout.print("Installed: {s}\n", .{dest_path}) catch return 1;
    stdout.flush() catch return 1;
    if (!pathDirIsOnPath(allocator, bin_dir_input, bin_dir_abs)) {
        stderr.print("Note: {s} is not on PATH.\n", .{bin_dir_abs}) catch {};
        stderr.flush() catch {};
    }
    return 0;
}

fn runUpdate(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    return runUpdateWithIo(allocator, args_z, stdout, stderr);
}

fn updateTargetTripleAlloc(allocator: std.mem.Allocator) ![]u8 {
    var query: std.Target.Query = .{
        .cpu_arch = builtin.cpu.arch,
        .os_tag = builtin.os.tag,
    };

    // Map the host to the closest `zig build dist` target.
    switch (builtin.os.tag) {
        .linux => query.abi = .musl,
        .windows => query.abi = .gnu,
        else => {},
    }

    return try query.zigTriple(allocator);
}

fn selectGitHubReleaseAssetDownloadUrl(release: std.json.Value, expected_asset_name: []const u8) ?[]const u8 {
    const obj = switch (release) {
        .object => |o| o,
        else => return null,
    };

    const assets_val = obj.get("assets") orelse return null;
    const assets = switch (assets_val) {
        .array => |a| a.items,
        else => return null,
    };

    for (assets) |asset_val| {
        const asset = switch (asset_val) {
            .object => |o| o,
            else => continue,
        };

        const name_val = asset.get("name") orelse continue;
        const name = switch (name_val) {
            .string => |s| s,
            else => continue,
        };

        if (!std.mem.eql(u8, name, expected_asset_name)) continue;

        const url_val = asset.get("browser_download_url") orelse continue;
        const url = switch (url_val) {
            .string => |s| s,
            else => continue,
        };
        return url;
    }

    return null;
}

fn windowsStagedExeNameAlloc(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    if (std.ascii.endsWithIgnoreCase(name, ".exe")) {
        return try std.fmt.allocPrint(allocator, "{s}.new.exe", .{name[0 .. name.len - ".exe".len]});
    }
    return try std.fmt.allocPrint(allocator, "{s}.new.exe", .{name});
}

fn runUpdateWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    var repo_arg: ?[]const u8 = null;
    var tag_arg: ?[]const u8 = null;
    var bin_dir_arg: ?[]const u8 = null;
    var name_arg: ?[]const u8 = null;

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--repo")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            repo_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--tag")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            tag_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--bin-dir")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            bin_dir_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--name")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            name_arg = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        return usageError();
    }

    var repo_owned: ?[]u8 = null;
    defer if (repo_owned) |buf| allocator.free(buf);
    const repo = repo_arg orelse blk: {
        repo_owned = std.process.getEnvVarOwned(allocator, "ZSH_LISP_UPDATE_REPO") catch |err| switch (err) {
            error.EnvironmentVariableNotFound => null,
            else => return failWithError(stderr, err),
        };
        if (repo_owned) |buf| break :blk buf;
        return failWithMessage(stderr, "Error: missing --repo (or set $ZSH_LISP_UPDATE_REPO)\n");
    };

    var token_owned = std.process.getEnvVarOwned(allocator, "GITHUB_TOKEN") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => return failWithError(stderr, err),
    };
    if (token_owned == null) {
        token_owned = std.process.getEnvVarOwned(allocator, "GH_TOKEN") catch |err| switch (err) {
            error.EnvironmentVariableNotFound => null,
            else => return failWithError(stderr, err),
        };
    }
    defer if (token_owned) |buf| allocator.free(buf);
    const token: ?[]const u8 = token_owned;

    var auth_header_value_owned: ?[]u8 = null;
    defer if (auth_header_value_owned) |buf| allocator.free(buf);
    var privileged_headers_buf: [1]std.http.Header = undefined;
    const privileged_headers: []const std.http.Header = if (token) |t| blk: {
        auth_header_value_owned = std.fmt.allocPrint(allocator, "Bearer {s}", .{t}) catch |err| {
            return failWithError(stderr, err);
        };
        privileged_headers_buf[0] = .{ .name = "Authorization", .value = auth_header_value_owned.? };
        break :blk privileged_headers_buf[0..1];
    } else &.{};

    const api_extra_headers = [_]std.http.Header{
        .{ .name = "Accept", .value = "application/vnd.github+json" },
        .{ .name = "X-GitHub-Api-Version", .value = "2022-11-28" },
    };

    const target_triple = updateTargetTripleAlloc(allocator) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(target_triple);

    const exe_suffix: []const u8 = if (builtin.os.tag == .windows) ".exe" else "";
    const expected_asset_name = std.fmt.allocPrint(allocator, "zsh-lisp-{s}{s}", .{ target_triple, exe_suffix }) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(expected_asset_name);

    const api_url = if (tag_arg) |tag| std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/releases/tags/{s}",
        .{ repo, tag },
    ) catch |err| {
        return failWithError(stderr, err);
    } else std.fmt.allocPrint(allocator, "https://api.github.com/repos/{s}/releases/latest", .{repo}) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(api_url);

    var client: std.http.Client = .{ .allocator = allocator };
    defer client.deinit();

    var api_body = std.io.Writer.Allocating.init(allocator);
    defer api_body.deinit();

    const api_res = client.fetch(.{
        .location = .{ .url = api_url },
        .headers = .{
            .user_agent = .{ .override = "zsh-lisp" },
            .accept_encoding = .omit,
        },
        .extra_headers = api_extra_headers[0..],
        .privileged_headers = privileged_headers,
        .response_writer = &api_body.writer,
    }) catch |err| {
        return failWithError(stderr, err);
    };

    if (api_res.status != .ok) {
        stderr.print("Error: GitHub API request failed: HTTP {d}\n", .{@intFromEnum(api_res.status)}) catch {};
        stderr.flush() catch {};
        return 1;
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, api_body.written(), .{}) catch |err| {
        stderr.print("Error: Failed to parse GitHub release JSON: {s}\n", .{@errorName(err)}) catch {};
        stderr.flush() catch {};
        return 1;
    };
    defer parsed.deinit();

    const download_url = selectGitHubReleaseAssetDownloadUrl(parsed.value, expected_asset_name) orelse {
        stderr.print("Error: No asset named {s} found in release.\n", .{expected_asset_name}) catch {};

        if (parsed.value == .object) {
            const assets_val = parsed.value.object.get("assets");
            if (assets_val) |av| {
                if (av == .array) {
                    stderr.writeAll("Available assets:\n") catch {};
                    for (av.array.items) |asset_val| {
                        if (asset_val != .object) continue;
                        const name_val = asset_val.object.get("name") orelse continue;
                        if (name_val != .string) continue;
                        stderr.print("  - {s}\n", .{name_val.string}) catch {};
                    }
                }
            }
        }

        stderr.flush() catch {};
        return 1;
    };

    const exe_path = std.fs.selfExePathAlloc(allocator) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(exe_path);

    const bin_dir_input: []const u8 = bin_dir_arg orelse
        std.fs.path.dirname(exe_path) orelse return failWithMessage(stderr, "Error: invalid executable path\n");

    std.fs.cwd().makePath(bin_dir_input) catch |err| {
        return failWithError(stderr, err);
    };

    const bin_dir_abs = std.fs.cwd().realpathAlloc(allocator, bin_dir_input) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(bin_dir_abs);

    const requested_name = name_arg orelse std.fs.path.basename(exe_path);
    if (requested_name.len == 0) return usageError();
    if (std.mem.eql(u8, requested_name, ".") or std.mem.eql(u8, requested_name, "..")) return usageError();
    if (std.mem.indexOfScalar(u8, requested_name, '/') != null) return usageError();
    if (std.mem.indexOfScalar(u8, requested_name, '\\') != null) return usageError();

    var dest_path = std.fs.path.join(allocator, &.{ bin_dir_abs, requested_name }) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(dest_path);

    var install_name_owned: ?[]u8 = null;
    defer if (install_name_owned) |buf| allocator.free(buf);

    var windows_staged = false;
    if (builtin.os.tag == .windows) {
        const exe_abs = std.fs.cwd().realpathAlloc(allocator, exe_path) catch |err| {
            return failWithError(stderr, err);
        };
        defer allocator.free(exe_abs);

        const dest_abs = std.fs.cwd().realpathAlloc(allocator, dest_path) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return failWithError(stderr, err),
        };
        defer if (dest_abs) |buf| allocator.free(buf);

        if (dest_abs) |abs| {
            if (std.mem.eql(u8, abs, exe_abs)) {
                install_name_owned = windowsStagedExeNameAlloc(allocator, requested_name) catch |err| {
                    return failWithError(stderr, err);
                };

                const staged_path = std.fs.path.join(allocator, &.{ bin_dir_abs, install_name_owned.? }) catch |err| {
                    return failWithError(stderr, err);
                };
                allocator.free(dest_path);
                dest_path = staged_path;
                windows_staged = true;
            }
        }
    }

    const install_name = install_name_owned orelse requested_name;

    var dest_dir = std.fs.openDirAbsolute(bin_dir_abs, .{}) catch |err| {
        return failWithError(stderr, err);
    };
    defer dest_dir.close();

    var atomic_buf: [4096]u8 = undefined;
    var atomic_file = dest_dir.atomicFile(install_name, .{
        .mode = if (builtin.os.tag == .windows) 0 else 0o755,
        .make_path = false,
        .write_buffer = atomic_buf[0..],
    }) catch |err| {
        return failWithError(stderr, err);
    };
    defer atomic_file.deinit();

    const download_res = client.fetch(.{
        .location = .{ .url = download_url },
        .headers = .{
            .user_agent = .{ .override = "zsh-lisp" },
            .accept_encoding = .omit,
        },
        .privileged_headers = privileged_headers,
        .response_writer = &atomic_file.file_writer.interface,
    }) catch |err| {
        return failWithError(stderr, err);
    };

    if (download_res.status != .ok) {
        stderr.print("Error: Download failed: HTTP {d}\n", .{@intFromEnum(download_res.status)}) catch {};
        stderr.flush() catch {};
        return 1;
    }

    atomic_file.finish() catch |err| {
        return failWithError(stderr, err);
    };

    if (windows_staged) {
        stdout.print("Downloaded: {s}\n", .{dest_path}) catch return 1;
        stdout.print("To apply the update, replace {s} with {s} after all running zsh-lisp processes exit.\n", .{ exe_path, dest_path }) catch return 1;
    } else {
        stdout.print("Updated: {s}\n", .{dest_path}) catch return 1;
    }
    stdout.flush() catch return 1;
    return 0;
}

fn copyFileAll(src_file: std.fs.File, dst: *std.io.Writer) !void {
    var buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = try src_file.read(buf[0..]);
        if (n == 0) break;
        try dst.writeAll(buf[0..n]);
    }
}

const CacheAction = enum { show, clear };

fn dirExists(dir: std.fs.Dir, path: []const u8) bool {
    var sub = dir.openDir(path, .{}) catch return false;
    sub.close();
    return true;
}

fn fileExists(dir: std.fs.Dir, path: []const u8) bool {
    var file = dir.openFile(path, .{}) catch return false;
    file.close();
    return true;
}

fn runDepsWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    var dir_path: []const u8 = ".";

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--dir")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            dir_path = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        return usageError();
    }

    const project_abs = std.fs.cwd().realpathAlloc(allocator, dir_path) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(project_abs);

    var project_dir = std.fs.openDirAbsolute(project_abs, .{}) catch |err| {
        return failWithError(stderr, err);
    };
    defer project_dir.close();

    const deps_source = project_dir.readFileAlloc(allocator, "deps.zl", 16 * 1024 * 1024) catch |err| {
        if (err == error.FileNotFound) {
            stderr.print("Error: deps.zl not found in {s}\n", .{project_abs}) catch {};
            stderr.flush() catch {};
            return 1;
        }
        return failWithError(stderr, err);
    };
    defer allocator.free(deps_source);

    const forms = zsh_lisp.lisp.readAll(allocator, deps_source) catch |err| {
        stderr.print("Error: deps.zl parse failed: {s}\n", .{@errorName(err)}) catch {};
        stderr.flush() catch {};
        return 1;
    };
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    if (forms.len != 1) {
        return failWithMessage(stderr, "Error: deps.zl must contain exactly one form\n");
    }

    const root = forms[0];
    const root_entries = switch (root) {
        .map => |entries| entries,
        else => return failWithMessage(stderr, "Error: deps.zl must be a map\n"),
    };

    const deps_value = mapGetKeywordValue(root_entries, "deps") orelse {
        return failWithMessage(stderr, "Error: deps.zl must include a :deps map\n");
    };
    const deps_entries = switch (deps_value) {
        .map => |entries| entries,
        else => return failWithMessage(stderr, "Error: :deps must be a map\n"),
    };

    project_dir.makePath(".zsh-lisp/deps") catch |err| {
        return failWithError(stderr, err);
    };

    var lock_deps_entries = std.array_list.Managed(zsh_lisp.lisp.MapEntry).init(allocator);
    errdefer {
        for (lock_deps_entries.items) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        lock_deps_entries.deinit();
    }

    for (deps_entries) |entry| {
        const name = switch (entry.key) {
            .string => |s| s,
            else => return usageError(),
        };
        validateDepName(name) catch |err| {
            stderr.print("Error: invalid dep name {s}: {s}\n", .{ name, @errorName(err) }) catch {};
            stderr.flush() catch {};
            return 1;
        };

        const spec_entries = switch (entry.value) {
            .map => |entries| entries,
            else => {
                stderr.print("Error: dep {s} spec must be a map\n", .{name}) catch {};
                stderr.flush() catch {};
                return 1;
            },
        };

        const maybe_git = mapGetKeywordString(spec_entries, "git");
        const maybe_path = mapGetKeywordString(spec_entries, "path");
        if ((maybe_git == null) == (maybe_path == null)) {
            stderr.print("Error: dep {s} must specify exactly one of :git or :path\n", .{name}) catch {};
            stderr.flush() catch {};
            return 1;
        }

        var lock_spec_value: zsh_lisp.lisp.Value = .nil;
        if (maybe_path) |path| {
            syncPathDep(allocator, project_abs, project_dir, name, path) catch |err| {
                stderr.print("Error: dep {s} sync failed: {s}\n", .{ name, @errorName(err) }) catch {};
                stderr.flush() catch {};
                return 1;
            };
            lock_spec_value = makePathLockSpecValue(allocator, path) catch |err| {
                stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
                stderr.flush() catch {};
                return 1;
            };
        } else if (maybe_git) |git_url| {
            const pinned_rev = syncGitDepAlloc(allocator, stderr, project_abs, project_dir, name, git_url, mapGetKeywordString(spec_entries, "rev")) catch |err| {
                stderr.print("Error: dep {s} sync failed: {s}\n", .{ name, @errorName(err) }) catch {};
                stderr.flush() catch {};
                return 1;
            };
            defer allocator.free(pinned_rev);

            lock_spec_value = makeGitLockSpecValue(allocator, git_url, pinned_rev) catch |err| {
                stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
                stderr.flush() catch {};
                return 1;
            };
        }

        const lock_key = zsh_lisp.lisp.Value{ .string = allocator.dupe(u8, name) catch |err| {
            lock_spec_value.deinit(allocator);
            return failWithError(stderr, err);
        } };

        lock_deps_entries.append(.{ .key = lock_key, .value = lock_spec_value }) catch |err| {
            var owned_key = lock_key;
            owned_key.deinit(allocator);
            var owned_value = lock_spec_value;
            owned_value.deinit(allocator);
            return failWithError(stderr, err);
        };
    }

    const lock_deps_entries_owned = lock_deps_entries.toOwnedSlice() catch |err| {
        return failWithError(stderr, err);
    };
    lock_deps_entries.deinit();

    var deps_map_value: zsh_lisp.lisp.Value = .{ .map = lock_deps_entries_owned };
    errdefer deps_map_value.deinit(allocator);

    var outer_entries = allocator.alloc(zsh_lisp.lisp.MapEntry, 1) catch |err| {
        return failWithError(stderr, err);
    };

    outer_entries[0] = .{
        .key = .{ .keyword = allocator.dupe(u8, "deps") catch |err| {
            allocator.free(outer_entries);
            return failWithError(stderr, err);
        } },
        .value = deps_map_value,
    };
    deps_map_value = .nil;

    var lock_value: zsh_lisp.lisp.Value = .{ .map = outer_entries };
    defer lock_value.deinit(allocator);

    const lock_contents = zsh_lisp.lisp.valueToStringAlloc(allocator, lock_value) catch |err| {
        return failWithError(stderr, err);
    };
    defer allocator.free(lock_contents);

    var lock_file = project_dir.createFile("deps.lock.zl", .{ .truncate = true }) catch |err| {
        return failWithError(stderr, err);
    };
    defer lock_file.close();

    lock_file.writeAll(lock_contents) catch |err| {
        return failWithError(stderr, err);
    };
    lock_file.writeAll("\n") catch |err| {
        return failWithError(stderr, err);
    };

    stdout.writeAll("Wrote deps.lock.zl\n") catch return 1;
    stdout.flush() catch return 1;
    return 0;
}

fn validateDepName(name: []const u8) !void {
    if (name.len == 0) return error.InvalidDepName;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.InvalidDepName;
    if (std.mem.indexOfScalar(u8, name, '/') != null) return error.InvalidDepName;
    if (std.mem.indexOfScalar(u8, name, '\\') != null) return error.InvalidDepName;
}

fn mapGetKeywordValue(entries: []const zsh_lisp.lisp.MapEntry, keyword: []const u8) ?zsh_lisp.lisp.Value {
    for (entries) |entry| {
        const k = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (std.mem.eql(u8, k, keyword)) return entry.value;
    }
    return null;
}

fn mapGetKeywordString(entries: []const zsh_lisp.lisp.MapEntry, keyword: []const u8) ?[]const u8 {
    const value = mapGetKeywordValue(entries, keyword) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn removePathIfExists(dir: std.fs.Dir, path: []const u8) !void {
    dir.deleteTree(path) catch |err| switch (err) {
        error.NotDir => dir.deleteFile(path) catch |file_err| switch (file_err) {
            error.FileNotFound => return,
            else => return file_err,
        },
        else => return err,
    };
}

fn runCmdExpectOk(allocator: std.mem.Allocator, stderr: *std.io.Writer, cwd: []const u8, argv: []const []const u8) !void {
    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
        .cwd = cwd,
        .max_output_bytes = 16 * 1024 * 1024,
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    switch (result.term) {
        .Exited => |code| {
            if (code == 0) return;
            stderr.print("Error: command failed ({d}): {s}\n", .{ code, argv[0] }) catch {};
            if (result.stderr.len != 0) {
                stderr.writeAll(result.stderr) catch {};
                if (result.stderr[result.stderr.len - 1] != '\n') stderr.writeByte('\n') catch {};
            }
            return error.CommandFailed;
        },
        else => {
            stderr.print("Error: command failed: {s}\n", .{argv[0]}) catch {};
            return error.CommandFailed;
        },
    }
}

fn runCmdStdoutTrimAlloc(allocator: std.mem.Allocator, stderr: *std.io.Writer, cwd: []const u8, argv: []const []const u8) ![]u8 {
    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
        .cwd = cwd,
        .max_output_bytes = 1024 * 1024,
    });
    defer allocator.free(result.stderr);
    defer allocator.free(result.stdout);

    switch (result.term) {
        .Exited => |code| {
            if (code != 0) {
                stderr.print("Error: command failed ({d}): {s}\n", .{ code, argv[0] }) catch {};
                if (result.stderr.len != 0) {
                    stderr.writeAll(result.stderr) catch {};
                    if (result.stderr[result.stderr.len - 1] != '\n') stderr.writeByte('\n') catch {};
                }
                return error.CommandFailed;
            }
        },
        else => {
            stderr.print("Error: command failed: {s}\n", .{argv[0]}) catch {};
            return error.CommandFailed;
        },
    }

    const trimmed = std.mem.trim(u8, result.stdout, " \t\r\n");
    return try allocator.dupe(u8, trimmed);
}

fn syncPathDep(allocator: std.mem.Allocator, project_abs: []const u8, project_dir: std.fs.Dir, name: []const u8, path: []const u8) !void {
    var joined_target: ?[]u8 = null;
    defer if (joined_target) |buf| allocator.free(buf);

    const target_path = if (std.fs.path.isAbsolute(path)) path else blk: {
        joined_target = try std.fs.path.join(allocator, &[_][]const u8{ project_abs, path });
        break :blk joined_target.?;
    };

    const target_abs = try std.fs.cwd().realpathAlloc(allocator, target_path);
    defer allocator.free(target_abs);

    const link_path = try std.fs.path.join(allocator, &[_][]const u8{ ".zsh-lisp", "deps", name });
    defer allocator.free(link_path);

    try removePathIfExists(project_dir, link_path);
    try project_dir.symLink(target_abs, link_path, .{ .is_directory = true });
}

fn syncGitDepAlloc(
    allocator: std.mem.Allocator,
    stderr: *std.io.Writer,
    project_abs: []const u8,
    project_dir: std.fs.Dir,
    name: []const u8,
    git_url: []const u8,
    requested_rev: ?[]const u8,
) ![]u8 {
    const dest_path = try std.fs.path.join(allocator, &[_][]const u8{ ".zsh-lisp", "deps", name });
    defer allocator.free(dest_path);

    try removePathIfExists(project_dir, dest_path);

    try runCmdExpectOk(allocator, stderr, project_abs, &[_][]const u8{ "git", "clone", "--quiet", git_url, dest_path });

    if (requested_rev) |rev| {
        try runCmdExpectOk(allocator, stderr, project_abs, &[_][]const u8{ "git", "-C", dest_path, "checkout", "--quiet", rev });
    }

    return try runCmdStdoutTrimAlloc(allocator, stderr, project_abs, &[_][]const u8{ "git", "-C", dest_path, "rev-parse", "HEAD" });
}

fn makePathLockSpecValue(allocator: std.mem.Allocator, path: []const u8) !zsh_lisp.lisp.Value {
    var key: zsh_lisp.lisp.Value = .{ .keyword = try allocator.dupe(u8, "path") };
    errdefer key.deinit(allocator);

    var value: zsh_lisp.lisp.Value = .{ .string = try allocator.dupe(u8, path) };
    errdefer value.deinit(allocator);

    var entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, 1);
    errdefer allocator.free(entries);

    entries[0] = .{ .key = key, .value = value };
    return .{ .map = entries };
}

fn makeGitLockSpecValue(allocator: std.mem.Allocator, git_url: []const u8, pinned_rev: []const u8) !zsh_lisp.lisp.Value {
    var key_git: zsh_lisp.lisp.Value = .{ .keyword = try allocator.dupe(u8, "git") };
    errdefer key_git.deinit(allocator);

    var value_git: zsh_lisp.lisp.Value = .{ .string = try allocator.dupe(u8, git_url) };
    errdefer value_git.deinit(allocator);

    var key_rev: zsh_lisp.lisp.Value = .{ .keyword = try allocator.dupe(u8, "rev") };
    errdefer key_rev.deinit(allocator);

    var value_rev: zsh_lisp.lisp.Value = .{ .string = try allocator.dupe(u8, pinned_rev) };
    errdefer value_rev.deinit(allocator);

    var entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, 2);
    errdefer allocator.free(entries);

    entries[0] = .{ .key = key_git, .value = value_git };
    entries[1] = .{ .key = key_rev, .value = value_rev };
    return .{ .map = entries };
}

fn runLsp(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    if (args_z.len != 2) return usageError();

    var server: LspServer = .{
        .allocator = allocator,
        .stdout = stdout,
        .stderr = stderr,
    };
    defer server.deinit();

    const code = server.run() catch |err| {
        stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
        stderr.flush() catch {};
        return 1;
    };

    stdout.flush() catch return 1;
    return code;
}

fn runDap(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stdin = std.fs.File.stdin().deprecatedReader();
    return runDapWithIo(allocator, args_z, &stdin, stdout, stderr);
}

fn runDapWithIo(
    allocator: std.mem.Allocator,
    args_z: []const [:0]u8,
    stdin: anytype,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
) u8 {
    if (args_z.len != 2) return usageError();

    var server: DapServer = .{
        .allocator = allocator,
        .stdout = stdout,
        .stderr = stderr,
    };
    defer server.deinit();

    const code = server.run(stdin) catch |err| {
        stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
        stderr.flush() catch {};
        return 1;
    };

    stdout.flush() catch return 1;
    return code;
}

const DapServer = struct {
    allocator: std.mem.Allocator,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    next_seq: u32 = 1,
    saw_initialize: bool = false,
    configuration_done: bool = false,
    program_started: bool = false,
    program_terminated: bool = false,
    pending_terminated: bool = false,
    launch_config: ?LaunchConfig = null,
    last_trace: ?zsh_lisp.lisp.CapturedTrace = null,

    const thread_id: u32 = 1;

    const LaunchConfig = struct {
        program: []u8,
        args: [][]u8,
        trace: bool,

        fn deinit(self: *LaunchConfig, allocator: std.mem.Allocator) void {
            allocator.free(self.program);
            for (self.args) |arg| allocator.free(arg);
            allocator.free(self.args);
            self.* = undefined;
        }
    };

    fn deinit(self: *DapServer) void {
        if (self.launch_config) |*cfg| {
            cfg.deinit(self.allocator);
            self.launch_config = null;
        }
        if (self.last_trace) |*trace| {
            trace.deinit(self.allocator);
            self.last_trace = null;
        }
    }

    fn run(self: *DapServer, stdin: anytype) !u8 {
        while (true) {
            const msg = (try readLspMessageAlloc(self.allocator, stdin)) orelse break;
            defer self.allocator.free(msg);

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, msg, .{}) catch |err| {
                self.stderr.print("Error: DAP parse error: {s}\n", .{@errorName(err)}) catch {};
                self.stderr.flush() catch {};
                continue;
            };
            defer parsed.deinit();

            if (try self.handleMessage(parsed.value)) |exit_code| return exit_code;
        }

        return 0;
    }

    fn handleMessage(self: *DapServer, message: std.json.Value) !?u8 {
        const obj = switch (message) {
            .object => |o| o,
            else => return null,
        };

        const type_val = obj.get("type") orelse return null;
        const msg_type = switch (type_val) {
            .string => |s| s,
            else => return null,
        };

        if (!std.mem.eql(u8, msg_type, "request")) return null;

        const seq = jsonU32Field(message, "seq") orelse return null;
        const command = jsonStringField(message, "command") orelse return null;
        const args = obj.get("arguments");

        if (std.mem.eql(u8, command, "initialize")) {
            self.saw_initialize = true;
            self.configuration_done = false;
            self.program_started = false;
            self.program_terminated = false;
            self.pending_terminated = false;
            if (self.launch_config) |*cfg| {
                cfg.deinit(self.allocator);
                self.launch_config = null;
            }
            if (self.last_trace) |*trace| {
                trace.deinit(self.allocator);
                self.last_trace = null;
            }

            const Body = struct {
                supportsConfigurationDoneRequest: bool = true,
                supportsEvaluateForHovers: bool = false,
            };
            try self.sendResponse(seq, command, Body{});
            try self.sendEvent("initialized", struct {}{});
            return null;
        }

        if (!self.saw_initialize) {
            try self.sendErrorResponse(seq, command, "expected initialize");
            return null;
        }

        if (std.mem.eql(u8, command, "launch")) {
            const cfg = self.parseLaunchConfig(args) catch |err| {
                try self.sendErrorResponse(seq, command, @errorName(err));
                return null;
            };
            if (self.launch_config) |*old| old.deinit(self.allocator);
            self.launch_config = cfg;

            try self.sendResponse(seq, command, struct {}{});
            try self.maybeStartProgram();
            return null;
        }

        if (std.mem.eql(u8, command, "configurationDone")) {
            self.configuration_done = true;
            try self.sendResponse(seq, command, struct {}{});
            try self.maybeStartProgram();
            return null;
        }

        if (std.mem.eql(u8, command, "threads")) {
            const Thread = struct {
                id: u32,
                name: []const u8,
            };
            const Body = struct {
                threads: []const Thread,
            };
            const threads: []const Thread = &.{.{ .id = thread_id, .name = "main" }};
            try self.sendResponse(seq, command, Body{ .threads = threads });
            return null;
        }

        if (std.mem.eql(u8, command, "stackTrace")) {
            const FrameSource = struct {
                name: ?[]const u8 = null,
                path: ?[]const u8 = null,
            };
            const StackFrame = struct {
                id: u32,
                name: []const u8,
                source: ?FrameSource = null,
                line: u32 = 1,
                column: u32 = 1,
            };
            const Body = struct {
                stackFrames: []const StackFrame,
                totalFrames: u32,
            };

            if (self.last_trace) |trace| {
                const frames = try self.allocator.alloc(StackFrame, trace.frames.len);
                defer self.allocator.free(frames);

                for (trace.frames, 0..) |frame, idx| {
                    const id: u32 = @intCast(idx + 1);
                    const src: ?FrameSource = if (frame.path) |path| .{
                        .name = std.fs.path.basename(path),
                        .path = path,
                    } else null;
                    frames[idx] = .{
                        .id = id,
                        .name = frame.label,
                        .source = src,
                        .line = @intCast(frame.line orelse 1),
                        .column = @intCast(frame.column orelse 1),
                    };
                }

                try self.sendResponse(seq, command, Body{ .stackFrames = frames, .totalFrames = @intCast(trace.frames.len) });
                return null;
            }

            const empty: []const StackFrame = &.{};
            try self.sendResponse(seq, command, Body{ .stackFrames = empty, .totalFrames = 0 });
            return null;
        }

        if (std.mem.eql(u8, command, "setBreakpoints")) {
            const Breakpoint = struct {
                verified: bool = false,
            };
            const Body = struct {
                breakpoints: []const Breakpoint,
            };

            const requested = if (args) |a| jsonArrayField(a, "breakpoints") else null;
            if (requested) |items| {
                const breakpoints = try self.allocator.alloc(Breakpoint, items.len);
                defer self.allocator.free(breakpoints);
                for (breakpoints) |*bp| bp.* = .{};
                try self.sendResponse(seq, command, Body{ .breakpoints = breakpoints });
                return null;
            }

            const empty: []const Breakpoint = &.{};
            try self.sendResponse(seq, command, Body{ .breakpoints = empty });
            return null;
        }

        if (std.mem.eql(u8, command, "continue")) {
            const Body = struct {
                allThreadsContinued: bool = true,
            };
            try self.sendResponse(seq, command, Body{});

            const ContinuedEvent = struct {
                threadId: u32,
                allThreadsContinued: bool = true,
            };
            try self.sendEvent("continued", ContinuedEvent{ .threadId = thread_id });

            if (self.pending_terminated and !self.program_terminated) {
                self.program_terminated = true;
                try self.sendEvent("terminated", struct {}{});
            }
            return null;
        }

        if (std.mem.eql(u8, command, "disconnect")) {
            try self.sendResponse(seq, command, struct {}{});
            return 0;
        }

        try self.sendErrorResponse(seq, command, "command not supported");
        return null;
    }

    fn parseLaunchConfig(self: *DapServer, maybe_args: ?std.json.Value) !LaunchConfig {
        const args = maybe_args orelse return error.MissingLaunchArguments;

        const program = jsonStringField(args, "program") orelse return error.MissingLaunchProgram;
        const trace_enabled = jsonBoolField(args, "trace") orelse false;

        const args_array = jsonArrayField(args, "args") orelse &.{};
        var argv = std.array_list.Managed([]u8).init(self.allocator);
        errdefer {
            for (argv.items) |a| self.allocator.free(a);
            argv.deinit();
        }

        for (args_array) |item| {
            const s = switch (item) {
                .string => |str| str,
                else => return error.InvalidLaunchArgs,
            };
            const owned = try self.allocator.dupe(u8, s);
            errdefer self.allocator.free(owned);
            try argv.append(owned);
        }

        const program_owned = try self.allocator.dupe(u8, program);
        errdefer self.allocator.free(program_owned);

        return .{
            .program = program_owned,
            .args = try argv.toOwnedSlice(),
            .trace = trace_enabled,
        };
    }

    fn maybeStartProgram(self: *DapServer) !void {
        if (self.program_started) return;
        if (!self.configuration_done) return;
        if (self.launch_config == null) return;
        try self.startProgram();
    }

    fn startProgram(self: *DapServer) !void {
        const cfg = self.launch_config orelse return;
        self.program_started = true;

        if (self.last_trace) |*trace| {
            trace.deinit(self.allocator);
            self.last_trace = null;
        }

        var stdout_alloc = std.io.Writer.Allocating.init(self.allocator);
        defer stdout_alloc.deinit();
        var stderr_alloc = std.io.Writer.Allocating.init(self.allocator);
        defer stderr_alloc.deinit();

        const stdout = &stdout_alloc.writer;
        const stderr = &stderr_alloc.writer;

        const prev_protocol = zsh_lisp.lisp.setExecPipeProtocolMode(true);
        defer _ = zsh_lisp.lisp.setExecPipeProtocolMode(prev_protocol);

        const script_args = try self.allocator.alloc([]const u8, cfg.args.len);
        defer self.allocator.free(script_args);
        for (cfg.args, 0..) |arg, i| script_args[i] = arg;

        runScriptForDap(self.allocator, cfg.program, script_args, stdout, stderr, .{ .trace = cfg.trace }) catch |err| {
            try self.sendOutputBytes("stdout", stdout_alloc.written());
            try self.sendOutputBytes("stderr", stderr_alloc.written());

            self.last_trace = try zsh_lisp.lisp.captureLastTraceAlloc(self.allocator);

            var err_out = std.io.Writer.Allocating.init(self.allocator);
            defer err_out.deinit();
            zsh_lisp.lisp.writeError(&err_out.writer, err) catch {};
            try self.sendOutputBytes("stderr", err_out.written());

            const Body = struct {
                reason: []const u8,
                threadId: u32,
                description: []const u8,
            };
            try self.sendEvent("stopped", Body{
                .reason = "exception",
                .threadId = thread_id,
                .description = @errorName(err),
            });

            self.pending_terminated = true;
            return;
        };

        try self.sendOutputBytes("stdout", stdout_alloc.written());
        try self.sendOutputBytes("stderr", stderr_alloc.written());
        self.program_terminated = true;
        try self.sendEvent("terminated", struct {}{});
    }

    fn sendOutputBytes(self: *DapServer, category: []const u8, bytes: []const u8) !void {
        if (bytes.len == 0) return;

        if (std.unicode.utf8ValidateSlice(bytes)) {
            const Body = struct {
                category: []const u8,
                output: []const u8,
            };
            try self.sendEvent("output", Body{
                .category = category,
                .output = bytes,
            });
            return;
        }

        const b64 = try base64Alloc(self.allocator, bytes);
        defer self.allocator.free(b64);
        const out = try std.fmt.allocPrint(self.allocator, "[base64] {s}\n", .{b64});
        defer self.allocator.free(out);

        const Body = struct {
            category: []const u8,
            output: []const u8,
        };
        try self.sendEvent("output", Body{
            .category = category,
            .output = out,
        });
    }

    fn nextSeq(self: *DapServer) u32 {
        const out = self.next_seq;
        self.next_seq +%= 1;
        return out;
    }

    fn sendResponse(self: *DapServer, request_seq: u32, command: []const u8, body: anytype) !void {
        const Payload = struct {
            seq: u32,
            type: []const u8 = "response",
            request_seq: u32,
            success: bool = true,
            command: []const u8,
            body: @TypeOf(body),
        };
        try self.sendPayload(Payload{
            .seq = self.nextSeq(),
            .request_seq = request_seq,
            .command = command,
            .body = body,
        });
    }

    fn sendErrorResponse(self: *DapServer, request_seq: u32, command: []const u8, message: []const u8) !void {
        const Payload = struct {
            seq: u32,
            type: []const u8 = "response",
            request_seq: u32,
            success: bool = false,
            command: []const u8,
            message: []const u8,
        };
        try self.sendPayload(Payload{
            .seq = self.nextSeq(),
            .request_seq = request_seq,
            .command = command,
            .message = message,
        });
    }

    fn sendEvent(self: *DapServer, event: []const u8, body: anytype) !void {
        const Payload = struct {
            seq: u32,
            type: []const u8 = "event",
            event: []const u8,
            body: @TypeOf(body),
        };
        try self.sendPayload(Payload{
            .seq = self.nextSeq(),
            .event = event,
            .body = body,
        });
    }

    fn sendPayload(self: *DapServer, payload: anytype) !void {
        var out: std.io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();

        const writer = &out.writer;
        try std.json.Stringify.value(payload, .{}, writer);

        const body = out.written();
        try self.stdout.print("Content-Length: {d}\r\n\r\n", .{body.len});
        try self.stdout.writeAll(body);
        try self.stdout.flush();
    }
};

fn runScriptForDap(
    allocator: std.mem.Allocator,
    path: []const u8,
    script_args: []const []const u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    options: RunProgramOptions,
) anyerror!void {
    var cache_key_path: ?[]u8 = null;
    defer if (cache_key_path) |buf| allocator.free(buf);

    var cache_key: []const u8 = path;
    cache_key_path = std.fs.cwd().realpathAlloc(allocator, path) catch null;
    if (cache_key_path) |abs| cache_key = abs;

    const stat = std.fs.cwd().statFile(cache_key) catch null;
    if (stat) |s| {
        const mtime: i64 = @intCast(s.mtime);
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const arena_allocator = arena.allocator();

        if (options.eval_backend == .compiled) {
            const cached_opt = try zsh_lisp.lisp.readCacheForFileNoCopyCompiledAlloc(arena_allocator, std.fs.cwd(), cache_key, s.size, mtime, null);
            if (cached_opt) |cached_const| {
                var cached = cached_const;
                return runCachedProgram(
                    arena_allocator,
                    cached.forms,
                    cached.compiled_forms,
                    &cached.source_map,
                    cached.base_offset,
                    path,
                    script_args,
                    stdout,
                    stderr,
                    options,
                );
            }
        } else {
            const cached_opt = try zsh_lisp.lisp.readCacheForFileNoCopyAlloc(arena_allocator, std.fs.cwd(), cache_key, s.size, mtime, null);
            if (cached_opt) |cached_const| {
                var cached = cached_const;
                return runCachedProgram(
                    arena_allocator,
                    cached.forms,
                    null,
                    &cached.source_map,
                    cached.base_offset,
                    path,
                    script_args,
                    stdout,
                    stderr,
                    options,
                );
            }
        }
    }

    const source = try std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024);
    defer allocator.free(source);

    return runProgram(allocator, source, path, script_args, stdout, stderr, options);
}

const LspPosition = struct {
    line: u32,
    character: u32,
};

const LspRange = struct {
    start: LspPosition,
    end: LspPosition,
};

const LspTextEdit = struct {
    range: LspRange,
    newText: []const u8,
};

const LspWorkspaceEdit = struct {
    uri: []const u8,
    edits: []const LspTextEdit,

    pub fn jsonStringify(self: @This(), jws: anytype) !void {
        try jws.beginObject();
        try jws.objectField("changes");
        try jws.beginObject();
        try jws.objectField(self.uri);
        try jws.write(self.edits);
        try jws.endObject();
        try jws.endObject();
    }
};

const LspCodeAction = struct {
    title: []const u8,
    kind: []const u8 = "quickfix",
    edit: LspWorkspaceEdit,
    isPreferred: bool = true,
};

const LspDiagnostic = struct {
    range: LspRange,
    severity: u8,
    source: []const u8 = "zsh-lisp",
    code: ?[]const u8 = null,
    message: []const u8,
};

const LspPublishDiagnosticsParams = struct {
    uri: []const u8,
    diagnostics: []const LspDiagnostic,
};

const LspDiagnosticsResult = struct {
    diagnostics: []LspDiagnostic,
    owned_messages: [][]u8,

    pub fn deinit(self: @This(), allocator: std.mem.Allocator) void {
        for (self.owned_messages) |msg| allocator.free(msg);
        allocator.free(self.owned_messages);
        allocator.free(self.diagnostics);
    }
};

const LspLocation = struct {
    uri: []const u8,
    range: LspRange,
};

const LspMarkupContent = struct {
    kind: []const u8,
    value: []const u8,
};

const LspHover = struct {
    contents: LspMarkupContent,
    range: ?LspRange = null,
};

const LspCompletionOptions = struct {
    resolveProvider: bool = false,
};

const LspRenameOptions = struct {
    prepareProvider: bool = true,
};

const lsp_semantic_token_types = [_][]const u8{
    "comment",
    "string",
    "number",
    "keyword",
    "operator",
    "function",
    "variable",
};

const lsp_semantic_token_modifiers = [_][]const u8{};

const LspSemanticTokensLegend = struct {
    tokenTypes: []const []const u8 = &lsp_semantic_token_types,
    tokenModifiers: []const []const u8 = &lsp_semantic_token_modifiers,
};

const LspSemanticTokensOptions = struct {
    legend: LspSemanticTokensLegend = .{},
    full: bool = true,
    range: bool = false,
};

const LspCompletionItem = struct {
    label: []const u8,
    kind: u8,
};

const LspSemanticTokens = struct {
    data: []const u32,
};

const LspInitializeCapabilities = struct {
    textDocumentSync: u8 = 1,
    documentFormattingProvider: bool = true,
    hoverProvider: bool = true,
    definitionProvider: bool = true,
    completionProvider: LspCompletionOptions = .{},
    renameProvider: LspRenameOptions = .{},
    codeActionProvider: bool = true,
    semanticTokensProvider: LspSemanticTokensOptions = .{},
};

const LspInitializeResult = struct {
    capabilities: LspInitializeCapabilities = .{},
    serverInfo: struct {
        name: []const u8 = "zsh-lisp",
        version: []const u8 = "prototype",
    } = .{},
};

fn uriHexDigitValue(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

fn uriPercentDecodedLength(uri: []const u8) ?usize {
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < uri.len) {
        if (uri[i] != '%') {
            out_len += 1;
            i += 1;
            continue;
        }

        if (i + 2 >= uri.len) return null;
        _ = uriHexDigitValue(uri[i + 1]) orelse return null;
        _ = uriHexDigitValue(uri[i + 2]) orelse return null;
        out_len += 1;
        i += 3;
    }

    return out_len;
}

fn uriPercentDecodeAlloc(allocator: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    const out_len = uriPercentDecodedLength(uri) orelse return null;
    const out = try allocator.alloc(u8, out_len);
    var keep_out = false;
    defer if (!keep_out) allocator.free(out);

    var i: usize = 0;
    var j: usize = 0;
    while (i < uri.len) {
        if (uri[i] != '%') {
            out[j] = uri[i];
            j += 1;
            i += 1;
            continue;
        }

        const hi = uriHexDigitValue(uri[i + 1]) orelse return null;
        const lo = uriHexDigitValue(uri[i + 2]) orelse return null;
        out[j] = (hi << 4) | lo;
        j += 1;
        i += 3;
    }

    keep_out = true;
    return out;
}

fn looksLikeWindowsDrivePathWithLeadingSlash(path: []const u8) bool {
    if (path.len < 4) return false;
    if (path[0] != '/') return false;
    if (!std.ascii.isAlphabetic(path[1])) return false;
    return path[2] == ':' and path[3] == '/';
}

fn lspUriToPathAlloc(allocator: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    if (!std.mem.startsWith(u8, uri, "file://")) return null;

    var path_part = uri["file://".len..];
    if (std.mem.startsWith(u8, path_part, "localhost/")) {
        path_part = path_part["localhost".len..];
    } else if (path_part.len > 0 and path_part[0] != '/') {
        return null;
    }

    var decoded = (try uriPercentDecodeAlloc(allocator, path_part)) orelse return null;
    errdefer allocator.free(decoded);

    if (builtin.os.tag == .windows and looksLikeWindowsDrivePathWithLeadingSlash(decoded)) {
        const normalized = try allocator.alloc(u8, decoded.len - 1);
        @memcpy(normalized, decoded[1..]);
        allocator.free(decoded);
        decoded = normalized;
    }

    return decoded;
}

const LspServer = struct {
    allocator: std.mem.Allocator,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    docs: std.StringHashMapUnmanaged([]u8) = .empty,
    saw_shutdown: bool = false,

    fn deinit(self: *LspServer) void {
        var it = self.docs.iterator();
        while (it.next()) |entry| {
            self.allocator.free(@constCast(entry.key_ptr.*));
            self.allocator.free(entry.value_ptr.*);
        }
        self.docs.deinit(self.allocator);
        self.docs = .empty;
    }

    fn run(self: *LspServer) !u8 {
        var stdin = std.fs.File.stdin().deprecatedReader();

        while (true) {
            const msg = (try readLspMessageAlloc(self.allocator, &stdin)) orelse break;
            defer self.allocator.free(msg);

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, msg, .{}) catch |err| {
                self.stderr.print("Error: LSP parse error: {s}\n", .{@errorName(err)}) catch {};
                self.stderr.flush() catch {};
                continue;
            };
            defer parsed.deinit();

            if (try self.handleMessage(parsed.value)) |exit_code| return exit_code;
        }

        return 0;
    }

    fn handleMessage(self: *LspServer, message: std.json.Value) !?u8 {
        const obj = switch (message) {
            .object => |o| o,
            else => return null,
        };

        const method_val = obj.get("method") orelse return null;
        const method = switch (method_val) {
            .string => |s| s,
            else => return null,
        };

        const params = obj.get("params");
        const maybe_id = obj.get("id");

        if (maybe_id) |id| {
            if (std.mem.eql(u8, method, "initialize")) {
                self.saw_shutdown = false;
                try self.sendResponse(id, LspInitializeResult{});
                return null;
            }

            if (std.mem.eql(u8, method, "shutdown")) {
                self.saw_shutdown = true;
                try self.sendResponse(id, @as(?u8, null));
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/formatting")) {
                try self.handleFormatting(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/completion")) {
                try self.handleCompletion(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/hover")) {
                try self.handleHover(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/definition")) {
                try self.handleDefinition(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/prepareRename")) {
                try self.handlePrepareRename(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/rename")) {
                try self.handleRename(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/codeAction")) {
                try self.handleCodeAction(id, params);
                return null;
            }

            if (std.mem.eql(u8, method, "textDocument/semanticTokens/full")) {
                try self.handleSemanticTokens(id, params);
                return null;
            }

            try self.sendError(id, -32601, "method not found");
            return null;
        }

        // Notifications
        if (std.mem.eql(u8, method, "exit")) {
            return if (self.saw_shutdown) 0 else 1;
        }

        if (std.mem.eql(u8, method, "textDocument/didOpen")) {
            if (params) |p| try self.handleDidOpen(p);
            return null;
        }

        if (std.mem.eql(u8, method, "textDocument/didChange")) {
            if (params) |p| try self.handleDidChange(p);
            return null;
        }

        if (std.mem.eql(u8, method, "textDocument/didClose")) {
            if (params) |p| self.handleDidClose(p);
            return null;
        }

        return null;
    }

    fn handleDidOpen(self: *LspServer, params: std.json.Value) !void {
        const doc = jsonObjectField(params, "textDocument") orelse return;
        const uri = jsonStringField(doc, "uri") orelse return;
        const text = jsonStringField(doc, "text") orelse return;
        try self.upsertDoc(uri, text);
        try self.publishDiagnostics(uri);
    }

    fn handleDidChange(self: *LspServer, params: std.json.Value) !void {
        const doc = jsonObjectField(params, "textDocument") orelse return;
        const uri = jsonStringField(doc, "uri") orelse return;
        const changes = jsonArrayField(params, "contentChanges") orelse return;
        if (changes.len == 0) return;

        const last = changes[changes.len - 1];
        const text = jsonStringField(last, "text") orelse return;
        try self.upsertDoc(uri, text);
        try self.publishDiagnostics(uri);
    }

    fn handleDidClose(self: *LspServer, params: std.json.Value) void {
        const doc = jsonObjectField(params, "textDocument") orelse return;
        const uri = jsonStringField(doc, "uri") orelse return;

        if (self.docs.fetchRemove(uri)) |kv| {
            self.allocator.free(@constCast(kv.key));
            self.allocator.free(kv.value);
        }

        self.publishEmptyDiagnostics(uri) catch {};
    }

    fn handleFormatting(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const empty_edits: []const LspTextEdit = &[_]LspTextEdit{};

        const p = params orelse {
            try self.sendResponse(id, empty_edits);
            return;
        };

        const doc = jsonObjectField(p, "textDocument") orelse {
            try self.sendResponse(id, empty_edits);
            return;
        };

        const uri = jsonStringField(doc, "uri") orelse {
            try self.sendResponse(id, empty_edits);
            return;
        };

        const source = self.docs.get(uri) orelse {
            try self.sendResponse(id, empty_edits);
            return;
        };

        var formatted = std.array_list.Managed(u8).init(self.allocator);
        defer formatted.deinit();

        formatSource(self.allocator, source, formatted.writer()) catch |err| {
            if (err == error.CommentsNotSupported) {
                try self.sendResponse(id, empty_edits);
                return;
            }
            try self.sendError(id, -32603, @errorName(err));
            return;
        };

        const edit: LspTextEdit = .{
            .range = .{
                .start = .{ .line = 0, .character = 0 },
                .end = lspDocEndPositionUtf16(source),
            },
            .newText = formatted.items,
        };
        const edits: []const LspTextEdit = &[_]LspTextEdit{edit};
        try self.sendResponse(id, edits);
    }

    fn handleCompletion(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const empty_items: []const LspCompletionItem = &[_]LspCompletionItem{};

        const p = params orelse return self.sendResponse(id, empty_items);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, empty_items);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, empty_items);

        const pos_obj = jsonObjectField(p, "position") orelse return self.sendResponse(id, empty_items);
        const line = jsonU32Field(pos_obj, "line") orelse return self.sendResponse(id, empty_items);
        const character = jsonU32Field(pos_obj, "character") orelse return self.sendResponse(id, empty_items);

        const source = self.docs.get(uri) orelse return self.sendResponse(id, empty_items);

        const cursor_pos: LspPosition = .{ .line = line, .character = character };
        const cursor_byte_index = lspByteIndexFromPositionUtf16(source, cursor_pos) orelse return self.sendResponse(id, empty_items);

        const parts = shebang.splitShebang(source);
        const base_offset = @intFromPtr(parts.rest.ptr) - @intFromPtr(source.ptr);
        if (cursor_byte_index < base_offset) return self.sendResponse(id, empty_items);

        const prefix = lspCompletionPrefix(source, cursor_byte_index);

        var candidates: std.StringHashMapUnmanaged(void) = .empty;

        var owned_names = std.array_list.Managed([]u8).init(self.allocator);
        defer {
            for (owned_names.items) |buf| self.allocator.free(buf);
            owned_names.deinit();
        }

        try addStaticCompletionCandidates(self.allocator, &candidates);

        var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(self.allocator);
        defer {
            for (forms.items) |*form| form.deinit(self.allocator);
            forms.deinit();
        }

        defer candidates.deinit(self.allocator);

        var reader = zsh_lisp.lisp.Reader.init(parts.rest);
        while (true) {
            const maybe_next = reader.readNext(self.allocator) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    zsh_lisp.lisp.clearReaderErrorContext();
                    break;
                },
            };
            const next = maybe_next orelse break;
            try forms.append(next);
        }

        var current_ns: ?[]const u8 = null;
        for (forms.items) |form| {
            try collectCompletionCandidatesFromValue(self.allocator, &candidates, &owned_names, &current_ns, form);
        }

        var labels = std.array_list.Managed([]const u8).init(self.allocator);
        defer labels.deinit();

        var it = candidates.iterator();
        while (it.next()) |entry| {
            const label = entry.key_ptr.*;
            if (prefix.len == 0 or std.mem.startsWith(u8, label, prefix)) {
                try labels.append(label);
            }
        }

        std.mem.sort([]const u8, labels.items, {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lessThan);

        var items = std.array_list.Managed(LspCompletionItem).init(self.allocator);
        defer items.deinit();

        for (labels.items) |label| {
            const kind: u8 = if (label.len > 0 and label[0] == ':') 14 else 1;
            try items.append(.{ .label = label, .kind = kind });
        }

        try self.sendResponse(id, items.items);
    }

    fn handleHover(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const null_hover = @as(?LspHover, null);

        const p = params orelse return self.sendResponse(id, null_hover);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, null_hover);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, null_hover);

        const pos_obj = jsonObjectField(p, "position") orelse return self.sendResponse(id, null_hover);
        const line = jsonU32Field(pos_obj, "line") orelse return self.sendResponse(id, null_hover);
        const character = jsonU32Field(pos_obj, "character") orelse return self.sendResponse(id, null_hover);

        const source = self.docs.get(uri) orelse return self.sendResponse(id, null_hover);

        const cursor_pos: LspPosition = .{ .line = line, .character = character };
        const cursor_byte_index = lspByteIndexFromPositionUtf16(source, cursor_pos) orelse return self.sendResponse(id, null_hover);

        const result = (try lspHoverAtCursorAlloc(self.allocator, source, cursor_byte_index)) orelse return self.sendResponse(id, null_hover);
        defer if (result.owned_markdown) |buf| self.allocator.free(buf);

        try self.sendResponse(id, result.hover);
    }

    fn publishDiagnostics(self: *LspServer, uri: []const u8) !void {
        const source = self.docs.get(uri) orelse {
            try self.publishEmptyDiagnostics(uri);
            return;
        };

        const publish_method = "textDocument/publishDiagnostics";
        const uri_path = lspUriToPathAlloc(self.allocator, uri) catch null;
        defer if (uri_path) |buf| self.allocator.free(buf);

        const result = try lspDiagnosticsAlloc(self.allocator, source, if (uri_path) |p| p else null);
        defer result.deinit(self.allocator);

        try self.sendNotification(publish_method, LspPublishDiagnosticsParams{
            .uri = uri,
            .diagnostics = result.diagnostics,
        });
    }

    fn handleDefinition(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const empty_locations: []const LspLocation = &[_]LspLocation{};

        const p = params orelse return self.sendResponse(id, empty_locations);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, empty_locations);

        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, empty_locations);

        const pos_obj = jsonObjectField(p, "position") orelse return self.sendResponse(id, empty_locations);

        const line = jsonU32Field(pos_obj, "line") orelse return self.sendResponse(id, empty_locations);
        const character = jsonU32Field(pos_obj, "character") orelse return self.sendResponse(id, empty_locations);
        const source = self.docs.get(uri) orelse return self.sendResponse(id, empty_locations);

        const cursor_pos: LspPosition = .{ .line = line, .character = character };
        const cursor_byte_index = lspByteIndexFromPositionUtf16(source, cursor_pos) orelse return self.sendResponse(id, empty_locations);

        const parts = shebang.splitShebang(source);
        const base_offset = @intFromPtr(parts.rest.ptr) - @intFromPtr(source.ptr);
        if (cursor_byte_index < base_offset) {
            return self.sendResponse(id, empty_locations);
        }

        var source_map: zsh_lisp.lisp.SourceMap = .empty;
        defer source_map.deinit(self.allocator);

        var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(self.allocator);
        defer {
            for (forms.items) |*form| form.deinit(self.allocator);
            forms.deinit();
        }

        var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
        while (true) {
            const maybe_next = reader.readNext(self.allocator) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    zsh_lisp.lisp.clearReaderErrorContext();
                    break;
                },
            };
            const next = maybe_next orelse break;
            try forms.append(next);
        }

        const cursor = cursor_byte_index - base_offset;
        const span = findDefinitionSpanAtCursor(self.allocator, forms.items, &source_map, cursor) catch {
            return self.sendResponse(id, empty_locations);
        } orelse return self.sendResponse(id, empty_locations);

        const start_pos = lspPositionFromByteIndexUtf16(source, base_offset + span.start);
        const end_pos = lspPositionFromByteIndexUtf16(source, base_offset + span.end);

        const locations = [_]LspLocation{.{
            .uri = uri,
            .range = .{ .start = start_pos, .end = end_pos },
        }};
        return self.sendResponse(id, locations[0..]);
    }

    fn handlePrepareRename(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const null_range = @as(?LspRange, null);

        const p = params orelse return self.sendResponse(id, null_range);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, null_range);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, null_range);

        const pos_obj = jsonObjectField(p, "position") orelse return self.sendResponse(id, null_range);
        const line = jsonU32Field(pos_obj, "line") orelse return self.sendResponse(id, null_range);
        const character = jsonU32Field(pos_obj, "character") orelse return self.sendResponse(id, null_range);

        const source = self.docs.get(uri) orelse return self.sendResponse(id, null_range);

        const cursor_pos: LspPosition = .{ .line = line, .character = character };
        const cursor_byte_index = lspByteIndexFromPositionUtf16(source, cursor_pos) orelse return self.sendResponse(id, null_range);

        const range = (try lspPrepareRenameRangeAlloc(self.allocator, source, cursor_byte_index)) orelse {
            return self.sendResponse(id, null_range);
        };

        return self.sendResponse(id, range);
    }

    fn handleRename(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const null_edits = @as(?LspWorkspaceEdit, null);

        const p = params orelse return self.sendResponse(id, null_edits);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, null_edits);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, null_edits);

        const pos_obj = jsonObjectField(p, "position") orelse return self.sendResponse(id, null_edits);
        const line = jsonU32Field(pos_obj, "line") orelse return self.sendResponse(id, null_edits);
        const character = jsonU32Field(pos_obj, "character") orelse return self.sendResponse(id, null_edits);

        const new_name = jsonStringField(p, "newName") orelse return self.sendResponse(id, null_edits);
        if (!lspRenameNewNameValid(new_name)) {
            try self.sendError(id, -32602, "invalid newName");
            return;
        }

        const source = self.docs.get(uri) orelse return self.sendResponse(id, null_edits);

        const cursor_pos: LspPosition = .{ .line = line, .character = character };
        const cursor_byte_index = lspByteIndexFromPositionUtf16(source, cursor_pos) orelse return self.sendResponse(id, null_edits);

        const result = (try lspRenameEditsAtCursorAlloc(self.allocator, source, cursor_byte_index, new_name)) orelse {
            return self.sendResponse(id, null_edits);
        };
        defer result.deinit(self.allocator);

        return self.sendResponse(id, LspWorkspaceEdit{ .uri = uri, .edits = result.edits });
    }

    fn handleCodeAction(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const empty_actions: []const LspCodeAction = &[_]LspCodeAction{};

        const p = params orelse return self.sendResponse(id, empty_actions);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, empty_actions);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, empty_actions);

        const range_obj = jsonObjectField(p, "range") orelse return self.sendResponse(id, empty_actions);
        const start_obj = jsonObjectField(range_obj, "start") orelse return self.sendResponse(id, empty_actions);
        const end_obj = jsonObjectField(range_obj, "end") orelse return self.sendResponse(id, empty_actions);

        const start_line = jsonU32Field(start_obj, "line") orelse return self.sendResponse(id, empty_actions);
        const start_character = jsonU32Field(start_obj, "character") orelse return self.sendResponse(id, empty_actions);
        const end_line = jsonU32Field(end_obj, "line") orelse return self.sendResponse(id, empty_actions);
        const end_character = jsonU32Field(end_obj, "character") orelse return self.sendResponse(id, empty_actions);

        const source = self.docs.get(uri) orelse return self.sendResponse(id, empty_actions);

        const uri_path = lspUriToPathAlloc(self.allocator, uri) catch null;
        defer if (uri_path) |buf| self.allocator.free(buf);

        const request_range: LspRange = .{
            .start = .{ .line = start_line, .character = start_character },
            .end = .{ .line = end_line, .character = end_character },
        };

        const result = try lspCodeActionsAlloc(self.allocator, uri, source, if (uri_path) |p2| p2 else null, request_range);
        defer result.deinit(self.allocator);

        return self.sendResponse(id, result.actions);
    }

    fn handleSemanticTokens(self: *LspServer, id: std.json.Value, params: ?std.json.Value) !void {
        const empty_data: []const u32 = &[_]u32{};
        const empty_tokens: LspSemanticTokens = .{ .data = empty_data };

        const p = params orelse return self.sendResponse(id, empty_tokens);

        const doc = jsonObjectField(p, "textDocument") orelse return self.sendResponse(id, empty_tokens);
        const uri = jsonStringField(doc, "uri") orelse return self.sendResponse(id, empty_tokens);

        const source = self.docs.get(uri) orelse return self.sendResponse(id, empty_tokens);

        const data = try lspSemanticTokensDataAlloc(self.allocator, source);
        defer self.allocator.free(data);

        return self.sendResponse(id, LspSemanticTokens{ .data = data });
    }

    fn publishEmptyDiagnostics(self: *LspServer, uri: []const u8) !void {
        const publish_method = "textDocument/publishDiagnostics";
        const empty: []const LspDiagnostic = &[_]LspDiagnostic{};
        try self.sendNotification(publish_method, LspPublishDiagnosticsParams{
            .uri = uri,
            .diagnostics = empty,
        });
    }

    fn upsertDoc(self: *LspServer, uri: []const u8, text: []const u8) !void {
        if (self.docs.getEntry(uri)) |entry| {
            const text_owned = try self.allocator.dupe(u8, text);
            errdefer self.allocator.free(text_owned);

            self.allocator.free(entry.value_ptr.*);
            entry.value_ptr.* = text_owned;
            return;
        }

        const uri_owned = try self.allocator.dupe(u8, uri);
        errdefer self.allocator.free(uri_owned);

        const text_owned = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(text_owned);

        try self.docs.put(self.allocator, uri_owned, text_owned);
    }

    fn sendResponse(self: *LspServer, id: std.json.Value, result: anytype) !void {
        const Payload = struct {
            jsonrpc: []const u8 = "2.0",
            id: std.json.Value,
            result: @TypeOf(result),
        };

        try self.sendPayload(Payload{
            .id = id,
            .result = result,
        });
    }

    fn sendNotification(self: *LspServer, method: []const u8, params: anytype) !void {
        const Payload = struct {
            jsonrpc: []const u8 = "2.0",
            method: []const u8,
            params: @TypeOf(params),
        };

        try self.sendPayload(Payload{
            .method = method,
            .params = params,
        });
    }

    fn sendError(self: *LspServer, id: std.json.Value, code: i32, message: []const u8) !void {
        const Payload = struct {
            jsonrpc: []const u8 = "2.0",
            id: std.json.Value,
            @"error": struct {
                code: i32,
                message: []const u8,
            },
        };

        try self.sendPayload(Payload{
            .id = id,
            .@"error" = .{ .code = code, .message = message },
        });
    }

    fn sendPayload(self: *LspServer, payload: anytype) !void {
        var out: std.io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();

        const writer = &out.writer;
        try std.json.Stringify.value(payload, .{}, writer);

        const body = out.written();
        try self.stdout.print("Content-Length: {d}\r\n\r\n", .{body.len});
        try self.stdout.writeAll(body);
        try self.stdout.flush();
    }
};

fn readLspMessageAlloc(allocator: std.mem.Allocator, reader: anytype) !?[]u8 {
    const max_header_bytes = 8 * 1024;
    const max_body_bytes = 16 * 1024 * 1024;

    var content_length: ?usize = null;
    var header_buf: [max_header_bytes]u8 = undefined;

    while (true) {
        const maybe_line = try reader.readUntilDelimiterOrEof(&header_buf, '\n');
        const line_raw = maybe_line orelse return null;
        var line = line_raw;
        if (line.len > 0 and line[line.len - 1] == '\r') {
            line = line[0 .. line.len - 1];
        }

        if (line.len == 0) {
            if (content_length == null) continue;
            break;
        }

        const prefix = "Content-Length:";
        if (std.mem.startsWith(u8, line, prefix)) {
            const rest = std.mem.trimLeft(u8, line[prefix.len..], " \t");
            const n = std.fmt.parseInt(usize, rest, 10) catch return error.InvalidContentLength;
            if (n > max_body_bytes) return error.MessageTooLarge;
            content_length = n;
        }
    }

    const n = content_length orelse return error.MissingContentLength;
    const body = try allocator.alloc(u8, n);
    errdefer allocator.free(body);
    try reader.readNoEof(body);
    return body;
}

fn jsonObjectField(value: std.json.Value, key: []const u8) ?std.json.Value {
    return switch (value) {
        .object => |obj| obj.get(key),
        else => null,
    };
}

fn jsonArrayField(value: std.json.Value, key: []const u8) ?[]const std.json.Value {
    const field = jsonObjectField(value, key) orelse return null;
    return switch (field) {
        .array => |arr| arr.items,
        else => null,
    };
}

fn jsonStringField(value: std.json.Value, key: []const u8) ?[]const u8 {
    const field = jsonObjectField(value, key) orelse return null;
    return switch (field) {
        .string => |s| s,
        else => null,
    };
}

fn jsonU32Field(value: std.json.Value, key: []const u8) ?u32 {
    const field = jsonObjectField(value, key) orelse return null;
    const int_value = switch (field) {
        .integer => |i| i,
        else => return null,
    };
    if (int_value < 0) return null;
    if (int_value > std.math.maxInt(u32)) return null;
    return @intCast(int_value);
}

fn jsonBoolField(value: std.json.Value, key: []const u8) ?bool {
    const field = jsonObjectField(value, key) orelse return null;
    return switch (field) {
        .bool => |b| b,
        else => null,
    };
}

fn lspDocEndPositionUtf16(text: []const u8) LspPosition {
    var line: u32 = 0;
    var character: u32 = 0;

    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '\n') {
            line += 1;
            character = 0;
            i += 1;
            continue;
        }

        const len_u3 = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            character += 1;
            i += 1;
            continue;
        };
        const len: usize = @intCast(len_u3);
        if (i + len > text.len) {
            character += 1;
            break;
        }

        const slice = text[i .. i + len];
        const cp: u21 = switch (len) {
            1 => slice[0],
            2 => std.unicode.utf8Decode2(slice[0..2].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            3 => std.unicode.utf8Decode3(slice[0..3].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            4 => std.unicode.utf8Decode4(slice[0..4].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            else => unreachable,
        };

        character += @intCast(std.unicode.utf16CodepointSequenceLength(cp) catch 1);
        i += len;
    }

    return .{ .line = line, .character = character };
}

fn lspPositionFromByteIndexUtf16(text: []const u8, byte_index: usize) LspPosition {
    var line: u32 = 0;
    var character: u32 = 0;

    const limit = @min(byte_index, text.len);
    var i: usize = 0;

    while (i < limit) {
        if (text[i] == '\n') {
            line += 1;
            character = 0;
            i += 1;
            continue;
        }

        const len_u3 = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            character += 1;
            i += 1;
            continue;
        };
        const len: usize = @intCast(len_u3);
        if (i + len > limit) {
            character += 1;
            break;
        }

        const slice = text[i .. i + len];
        const cp: u21 = switch (len) {
            1 => slice[0],
            2 => std.unicode.utf8Decode2(slice[0..2].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            3 => std.unicode.utf8Decode3(slice[0..3].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            4 => std.unicode.utf8Decode4(slice[0..4].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            else => unreachable,
        };

        character += @intCast(std.unicode.utf16CodepointSequenceLength(cp) catch 1);
        i += len;
    }

    return .{ .line = line, .character = character };
}

fn lspByteIndexFromPositionUtf16(text: []const u8, pos: LspPosition) ?usize {
    var line: u32 = 0;
    var i: usize = 0;

    while (line < pos.line) : (line += 1) {
        const nl = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse return null;
        i = nl + 1;
    }

    var character: u32 = 0;
    while (i < text.len) {
        if (character >= pos.character) return i;
        if (text[i] == '\n') return i;

        const len_u3 = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            character += 1;
            i += 1;
            continue;
        };
        const len: usize = @intCast(len_u3);
        if (i + len > text.len) return text.len;

        const slice = text[i .. i + len];
        const cp: u21 = switch (len) {
            1 => slice[0],
            2 => std.unicode.utf8Decode2(slice[0..2].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            3 => std.unicode.utf8Decode3(slice[0..3].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            4 => std.unicode.utf8Decode4(slice[0..4].*) catch {
                character += 1;
                i += 1;
                continue;
            },
            else => unreachable,
        };

        const u16_len: u32 = @intCast(std.unicode.utf16CodepointSequenceLength(cp) catch 1);
        if (character + u16_len > pos.character) return i;

        character += u16_len;
        i += len;
    }

    return i;
}

fn lspIsCompletionTokenByte(ch: u8) bool {
    if (ch >= 0x80) return false;
    if (std.ascii.isAlphanumeric(ch)) return true;
    return switch (ch) {
        '+', '-', '*', '/', '=', '<', '>', '!', '?', '_', '.', ':' => true,
        else => false,
    };
}

fn lspCompletionPrefix(source: []const u8, cursor_byte_index: usize) []const u8 {
    const end = @min(cursor_byte_index, source.len);
    var start = end;
    while (start > 0) {
        const prev = source[start - 1];
        if (!lspIsCompletionTokenByte(prev)) break;
        start -= 1;
    }
    return source[start..end];
}

const CursorToken = union(enum) {
    symbol: struct { name: []const u8, span: zsh_lisp.lisp.Span },
    keyword: struct { name: []const u8, span: zsh_lisp.lisp.Span },
};

const LspHoverResult = struct {
    hover: LspHover,
    owned_markdown: ?[]u8 = null,
};

fn staticHoverMarkdownForSymbol(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "+")) return "`+` — add numbers.";
    if (std.mem.eql(u8, name, "-")) return "`-` — subtract numbers.";
    if (std.mem.eql(u8, name, "*")) return "`*` — multiply numbers.";
    if (std.mem.eql(u8, name, "/")) return "`/` — divide numbers.";
    if (std.mem.eql(u8, name, "=")) return "`=` — structural equality.";
    if (std.mem.eql(u8, name, "atom")) return "`atom` — create a mutable reference.\n\nExamples: `(def! a (atom 0))` `(deref a)`";
    if (std.mem.eql(u8, name, "deref")) return "`deref` — read the current value of an atom.\n\nExample: `(deref a)`";
    if (std.mem.eql(u8, name, "reset!")) return "`reset!` — set an atom to a new value; returns the new value.\n\nExample: `(reset! a 1)`";
    if (std.mem.eql(u8, name, "swap!")) return "`swap!` — update an atom by applying a function; returns the new value.\n\nExample: `(swap! a (fn* [x] (+ x 1)))`";
    if (std.mem.eql(u8, name, "inc")) return "`inc` — add 1.\n\nExample: `(inc 41)`";
    if (std.mem.eql(u8, name, "dec")) return "`dec` — subtract 1.\n\nExample: `(dec 2)`";
    if (std.mem.eql(u8, name, "not")) return "`not` — logical negation (based on truthiness).\n\nExample: `(not nil)`";
    if (std.mem.eql(u8, name, "exec-parallel"))
        return "`exec-parallel` — run multiple commands concurrently (detached `exec` + `wait`). Uses `{:detach true :stdio :ignore}`.\n\nExample: `(exec-parallel [[\"true\"] [\"true\"]])`";
    if (std.mem.eql(u8, name, "count")) return "`count` — number of items in a collection.\n\nExample: `(count [1 2 3])`";
    if (std.mem.eql(u8, name, "first")) return "`first` — first element of a list/vector, or nil.\n\nExample: `(first [1 2 3])`";
    if (std.mem.eql(u8, name, "rest")) return "`rest` — list of all but the first element.\n\nExample: `(rest [1 2 3])`";
    if (std.mem.eql(u8, name, "nth")) return "`nth` — element at index; throws when out of bounds unless a default is provided.\n\nExample: `(nth [1 2 3] 1)`";
    if (std.mem.eql(u8, name, "get")) return "`get` — lookup in a map or by index in a list/vector.\n\nExample: `(get {:a 1} :a)`";
    if (std.mem.eql(u8, name, "assoc")) return "`assoc` — return a new map with keys set.\n\nExample: `(assoc {:a 1} :b 2)`";
    if (std.mem.eql(u8, name, "dissoc")) return "`dissoc` — return a new map with keys removed.\n\nExample: `(dissoc {:a 1 :b 2} :a)`";
    if (std.mem.eql(u8, name, "conj")) return "`conj` — add items to a collection (list/vector/set).\n\nExamples: `(conj [1 2] 3)` `(conj (list 2 3) 1)`";
    if (std.mem.eql(u8, name, "map")) return "`map` — apply a function to each element of a list/vector, returning a list.\n\nExample: `(map (fn* [x] (+ x 1)) [1 2 3])`";
    if (std.mem.eql(u8, name, "filter")) return "`filter` — return the items where the predicate is truthy.\n\nExample: `(filter (fn* [x] (= x 2)) [1 2 3])`";
    if (std.mem.eql(u8, name, "reduce")) return "`reduce` — fold a function over a list/vector.\n\nExamples: `(reduce + [1 2 3])` `(reduce + 10 [1 2 3])`";
    if (std.mem.eql(u8, name, "apply")) return "`apply` — call a function with args, splicing the final list/vector argument.\n\nExamples: `(apply + [1 2 3])` `(apply list 1 [2 3])`";
    if (std.mem.eql(u8, name, "str")) return "`str` — concatenate arguments into a string (strings as-is, nil as empty).";
    if (std.mem.eql(u8, name, "pr-str")) return "`pr-str` — stringify values using the printer (strings quoted).";
    if (std.mem.eql(u8, name, "string/split")) return "`string/split` — split a string by a delimiter, returning a vector of strings.\n\nExample: `(string/split \"a,b\" \",\")`";
    if (std.mem.eql(u8, name, "string/join")) return "`string/join` — join a list/vector into a string.\n\nExamples: `(string/join [1 2 3])` `(string/join \",\" [1 2 3])`";
    if (std.mem.eql(u8, name, "print")) return "`print` — write values to stdout (strings are written as-is).";
    if (std.mem.eql(u8, name, "println")) return "`println` — like `print`, but with a trailing newline.";
    if (std.mem.eql(u8, name, "eprint")) return "`eprint` — write values to stderr (strings are written as-is).";
    if (std.mem.eql(u8, name, "eprintln")) return "`eprintln` — like `eprint`, but with a trailing newline.";
    if (std.mem.eql(u8, name, "json/parse")) return "`json/parse` — parse a JSON string into Lisp values.\n\nObjects become maps with string keys; arrays become vectors.\n\nExample: `(get (json/parse \"{\\\"a\\\":1}\") \"a\")`";
    if (std.mem.eql(u8, name, "json/stringify")) return "`json/stringify` — serialize a Lisp value to a JSON string.\n\nExample: `(json/stringify {:a 1 :b true})`";
    if (std.mem.eql(u8, name, "slurp")) return "`slurp` — read a file into a string.\n\nExample: `(slurp \"./file.txt\")`";
    if (std.mem.eql(u8, name, "spit")) return "`spit` — write a string to a file.\n\nExample: `(spit {:append true} \"./file.txt\" \"hello\")`";
    if (std.mem.eql(u8, name, "path/join")) return "`path/join` — join path segments.\n\nExample: `(path/join \"foo\" \"bar\" \"baz.txt\")`";
    if (std.mem.eql(u8, name, "path/dirname")) return "`path/dirname` — directory portion of a path (\".\" when no parent).\n\nExample: `(path/dirname (path/join \"foo\" \"bar\" \"baz.txt\"))`";
    if (std.mem.eql(u8, name, "path/basename")) return "`path/basename` — last path component.\n\nExample: `(path/basename (path/join \"foo\" \"bar\" \"baz.txt\"))`";
    if (std.mem.eql(u8, name, "path/exists?")) return "`path/exists?` — whether a path exists (file or directory).\n\nRespects `with-exec :cwd`.\n\nExample: `(path/exists? \"./file.txt\")`";
    if (std.mem.eql(u8, name, "path/expand-user")) return "`path/expand-user` — expand a leading `~` to the user's home directory.\n\nRespects `with-exec :env`.\n\nExamples: `(path/expand-user \"~\")` `(path/expand-user \"~/src\")`";
    if (std.mem.eql(u8, name, "time/now-ms")) return "`time/now-ms` — current Unix time in milliseconds.\n\nExample: `(time/now-ms)`";
    if (std.mem.eql(u8, name, "time/sleep-ms")) return "`time/sleep-ms` — sleep for N milliseconds.\n\nExample: `(time/sleep-ms 100)`";
    if (std.mem.eql(u8, name, "env/get")) return "`env/get` — read an environment variable (respects `with-exec :env`).\n\nExamples: `(env/get \"HOME\")` `(env/get \"HOME\" \"/tmp\")`";
    if (std.mem.eql(u8, name, "shell/quote")) return "`shell/quote` — quote a value as a single shell token.\n\nStrings are used as-is; other values are stringified like `str`.\n\nExamples: `(shell/quote \"hello world\")` `(shell/quote 123)`";
    if (std.mem.eql(u8, name, "shell/template")) return "`shell/template` — build a shell commandline from a template string.\n\nUse `{}` placeholders; each placeholder is replaced by a `shell/quote`d argument (stringified like `str`). Escape literal braces with `{{` and `}}`.\n\nExample: `(shell/template \"echo {}\" \"hello world\")`";
    if (std.mem.eql(u8, name, "zsh/glob")) return "`zsh/glob` — expand a zsh glob pattern to a vector of matches (respects `with-exec :cwd`).\n\nExample: `(with-exec {:cwd \".\"} (zsh/glob \"*.zl\"))`";

    if (std.mem.eql(u8, name, "list")) return "`list` — construct a list from arguments.";
    if (std.mem.eql(u8, name, "is")) return "`is` — assertion for tests.";
    if (std.mem.eql(u8, name, "*args*")) return "`*args*` — script arguments for `run` (vector of strings).";

    if (std.mem.eql(u8, name, "exec")) return "`exec` — run an external command.\n\nExample: `(exec {:shell true} \"echo hello\")`";
    if (std.mem.eql(u8, name, "pipe")) return "`pipe` — run a streaming pipeline.\n\nDefaults to `:stdio :inherit` (no capture). Use `{:stdio :capture}` to capture.\n\nSupports `:stdin`/`:stdin-b64`/`:stdin-file` for first-stage stdin, and `:stdout`/`:stderr` redirects like `{:stdout {:file \"out.txt\"}}`.\n\nExample: `(pipe {:stdio :capture} [\"echo\" \"hello\"] [\"sed\" \"s/hello/world/\"])`";
    if (std.mem.eql(u8, name, "kill")) return "`kill` — send a signal to a pid.\n\nExample: `(kill 1234 :term)`";
    if (std.mem.eql(u8, name, "wait")) return "`wait` — wait for detached pid(s) (from `exec {:detach true}`) and return their exit/signal.\n\nExamples: `(wait 1234)` `(wait 1234 5678)` `(wait [1234 5678])`";

    if (std.mem.eql(u8, name, "quote")) return "`quote` — return its argument without evaluation.";
    if (std.mem.eql(u8, name, "if")) return "`if` — conditional evaluation.";
    if (std.mem.eql(u8, name, "and")) return "`and` — evaluate args left-to-right and stop on the first falsey value; returns the last value.\n\nExamples: `(and)` `(and 1 2 3)`";
    if (std.mem.eql(u8, name, "or")) return "`or` — evaluate args left-to-right and stop on the first truthy value; returns the last value.\n\nExamples: `(or)` `(or nil false 3)`";
    if (std.mem.eql(u8, name, "do")) return "`do` — evaluate forms in order and return the last value.";
    if (std.mem.eql(u8, name, "ns")) return "`ns` — set the current namespace.\n\nExample: `(ns user (require foo.bar :as fb))`";
    if (std.mem.eql(u8, name, "load")) return "`load` — evaluate a file.";
    if (std.mem.eql(u8, name, "require")) return "`require` — load a file once (by canonical path).";
    if (std.mem.eql(u8, name, "with-exec-stub")) return "`with-exec-stub` — temporarily stub `exec` results during tests.";
    if (std.mem.eql(u8, name, "with-pipe-stub")) return "`with-pipe-stub` — temporarily stub `pipe` results during tests.";
    if (std.mem.eql(u8, name, "with-exec")) return "`with-exec` — scope default exec options for nested `exec`/`pipe` (e.g. `:cwd`, `:env`, `:trace`).";
    if (std.mem.eql(u8, name, "def!")) return "`def!` — define a var in the current namespace.";
    if (std.mem.eql(u8, name, "set!")) return "`set!` — update an existing binding.\n\nExample: `(let* [x 1] (set! x 2) x)`";
    if (std.mem.eql(u8, name, "let*")) return "`let*` — bind locals.";
    if (std.mem.eql(u8, name, "fn*")) return "`fn*` — create a function.";
    if (std.mem.eql(u8, name, "defmacro!")) return "`defmacro!` — define a macro.";
    if (std.mem.eql(u8, name, "deftest")) return "`deftest` — define a test.";
    if (std.mem.eql(u8, name, "use-fixtures")) return "`use-fixtures` — register test fixtures for `run-tests`.";
    if (std.mem.eql(u8, name, "snapshot")) return "`snapshot` — snapshot assertion for tests.";
    if (std.mem.eql(u8, name, "macroexpand")) return "`macroexpand` — expand a macro without evaluating it.";
    if (std.mem.eql(u8, name, "run-tests")) return "`run-tests` — run tests in the current environment.";

    return null;
}

fn staticHoverMarkdownForKeyword(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "cwd")) return "`:cwd` — working directory for `exec`/`pipe` (or default via `with-exec`).";
    if (std.mem.eql(u8, name, "env")) return "`:env` — environment overrides for `exec`/`pipe` (or default via `with-exec`); values are strings or `nil` to unset.";
    if (std.mem.eql(u8, name, "shell")) return "`:shell` — run via a shell backend (default `:zsh`).";
    if (std.mem.eql(u8, name, "capture-shell-state"))
        return "`:capture-shell-state` — when `:shell true`, capture `$PWD` and exported env changes (excluding `PWD`, `SHLVL`, and `_`) and return them as `:cwd`/`:env` in the `exec` result map.";
    if (std.mem.eql(u8, name, "shell-backend")) return "`:shell-backend` — when `:shell true`, choose `:zsh` (default) or `:bash`.";
    if (std.mem.eql(u8, name, "shell-bin")) return "`:shell-bin` — when `:shell true`, override the shell executable (default depends on `:shell-backend`).";
    if (std.mem.eql(u8, name, "shell-rc")) return "`:shell-rc` — when `:shell true`, allow reading startup files (zsh: omit `-f`; bash: omit `--noprofile --norc`).";
    if (std.mem.eql(u8, name, "check")) return "`:check` — throw on non-zero exit (default true).";
    if (std.mem.eql(u8, name, "trace")) return "`:trace` — write JSON trace events for `exec`/`pipe` (including best-effort callsite info) to stderr.";
    if (std.mem.eql(u8, name, "stdin")) return "`:stdin` — provide stdin bytes to `exec`/`pipe`.";
    if (std.mem.eql(u8, name, "stdin-b64")) return "`:stdin-b64` — provide base64 stdin bytes to `exec`/`pipe`.";
    if (std.mem.eql(u8, name, "stdin-file")) return "`:stdin-file` — stream stdin from a file for `exec`/`pipe`.";
    if (std.mem.eql(u8, name, "max-output-bytes")) return "`:max-output-bytes` — capture limit for `exec`/`pipe` output when `:stdio` is `:capture`.";
    if (std.mem.eql(u8, name, "stdio")) return "`:stdio` — `:capture`, `:inherit`, or `:ignore` (`exec` defaults to `:capture`; `pipe` defaults to `:inherit`).";
    if (std.mem.eql(u8, name, "stdout")) return "`:stdout` — configure stdout (capture or file redirect).";
    if (std.mem.eql(u8, name, "stderr")) return "`:stderr` — configure stderr (capture or file redirect).";
    if (std.mem.eql(u8, name, "file")) return "`:file` — file path for stdout/stderr redirection.";
    if (std.mem.eql(u8, name, "append")) return "`:append` — append when redirecting stdout/stderr to a file.";
    if (std.mem.eql(u8, name, "before-each")) return "`:before-each` — run before each test (fixture).";
    if (std.mem.eql(u8, name, "after-each")) return "`:after-each` — run after each test (fixture).";
    if (std.mem.eql(u8, name, "filter")) return "`:filter` — substring filter for `run-tests`.";
    if (std.mem.eql(u8, name, "snapshot-file")) return "`:snapshot-file` — snapshot file path for `run-tests`.";
    if (std.mem.eql(u8, name, "update-snapshots")) return "`:update-snapshots` — update snapshot files during `run-tests`.";

    return null;
}

fn findTokenAtCursor(
    forms: []const zsh_lisp.lisp.Value,
    source_map: *const zsh_lisp.lisp.SourceMap,
    cursor: usize,
) ?CursorToken {
    for (forms) |form| {
        if (findTokenAtCursorInValue(form, source_map, cursor)) |token| return token;
    }
    return null;
}

fn findTokenAtCursorInValue(
    value: zsh_lisp.lisp.Value,
    source_map: *const zsh_lisp.lisp.SourceMap,
    cursor: usize,
) ?CursorToken {
    switch (value) {
        .symbol => |name| {
            const span = spanForSlice(source_map, name) orelse return null;
            if (!cursorInSpan(cursor, span)) return null;
            return .{ .symbol = .{ .name = name, .span = span } };
        },
        .keyword => |name| {
            const span = spanForSlice(source_map, name) orelse return null;
            if (!cursorInSpan(cursor, span)) return null;
            return .{ .keyword = .{ .name = name, .span = span } };
        },
        .list => |items| {
            for (items) |item| {
                if (findTokenAtCursorInValue(item, source_map, cursor)) |token| return token;
            }
            return null;
        },
        .vector => |items| {
            for (items) |item| {
                if (findTokenAtCursorInValue(item, source_map, cursor)) |token| return token;
            }
            return null;
        },
        .map => |entries| {
            for (entries) |entry| {
                if (findTokenAtCursorInValue(entry.key, source_map, cursor)) |token| return token;
                if (findTokenAtCursorInValue(entry.value, source_map, cursor)) |token| return token;
            }
            return null;
        },
        .set => |items| {
            for (items) |item| {
                if (findTokenAtCursorInValue(item, source_map, cursor)) |token| return token;
            }
            return null;
        },
        .nil, .boolean, .integer, .float, .string, .builtin, .lambda, .macro, .atom => return null,
    }
}

fn lspHoverAtCursorAlloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    cursor_byte_index: usize,
) std.mem.Allocator.Error!?LspHoverResult {
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;
    if (cursor_byte_index < base_offset) return null;

    var source_map: zsh_lisp.lisp.SourceMap = .empty;
    defer source_map.deinit(allocator);

    var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(allocator);
    defer {
        for (forms.items) |*form| form.deinit(allocator);
        forms.deinit();
    }

    var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
    while (true) {
        const maybe_next = reader.readNext(allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                zsh_lisp.lisp.clearReaderErrorContext();
                break;
            },
        };
        const next = maybe_next orelse break;
        try forms.append(next);
    }

    const cursor = cursor_byte_index - base_offset;
    const token = findTokenAtCursor(forms.items, &source_map, cursor) orelse return null;

    const token_span = switch (token) {
        .symbol => |s| s.span,
        .keyword => |k| k.span,
    };

    const range: LspRange = .{
        .start = lspPositionFromByteIndexUtf16(source, base_offset + token_span.start),
        .end = lspPositionFromByteIndexUtf16(source, base_offset + token_span.end),
    };

    const token_name = switch (token) {
        .symbol => |s| s.name,
        .keyword => |k| k.name,
    };

    const doc = switch (token) {
        .symbol => staticHoverMarkdownForSymbol(token_name),
        .keyword => staticHoverMarkdownForKeyword(token_name),
    };

    if (doc) |text| {
        return .{
            .hover = .{
                .contents = .{ .kind = "markdown", .value = text },
                .range = range,
            },
            .owned_markdown = null,
        };
    }

    const owned_markdown = switch (token) {
        .keyword => try std.fmt.allocPrint(allocator, "`:{s}` — keyword.", .{token_name}),
        .symbol => blk: {
            const def_span = try findDefinitionSpanAtCursor(allocator, forms.items, &source_map, cursor);
            if (def_span) |span| {
                const def_pos = lspPositionFromByteIndexUtf16(source, base_offset + span.start);
                break :blk try std.fmt.allocPrint(
                    allocator,
                    "`{s}`\n\nDefined at line {d}, column {d}.",
                    .{ token_name, def_pos.line + 1, def_pos.character + 1 },
                );
            }
            break :blk try std.fmt.allocPrint(allocator, "`{s}` — symbol.", .{token_name});
        },
    };
    errdefer allocator.free(owned_markdown);

    return .{
        .hover = .{
            .contents = .{ .kind = "markdown", .value = owned_markdown },
            .range = range,
        },
        .owned_markdown = owned_markdown,
    };
}

fn lspDiagnosticsAlloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    source_path: ?[]const u8,
) std.mem.Allocator.Error!LspDiagnosticsResult {
    const zero_pos: LspPosition = .{ .line = 0, .character = 0 };
    const zero_range: LspRange = .{ .start = zero_pos, .end = zero_pos };

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    var diagnostics = std.array_list.Managed(LspDiagnostic).init(allocator);
    errdefer diagnostics.deinit();

    var owned_messages = std.array_list.Managed([]u8).init(allocator);
    errdefer {
        for (owned_messages.items) |msg| allocator.free(msg);
        owned_messages.deinit();
    }

    var source_map: zsh_lisp.lisp.SourceMap = .empty;
    defer source_map.deinit(allocator);

    var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(allocator);
    defer {
        for (forms.items) |*form| form.deinit(allocator);
        forms.deinit();
    }

    var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
    while (true) {
        const maybe_next = reader.readNext(allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                const loc = reader.location();
                const pos = lspPositionFromByteIndexUtf16(source, base_offset + loc.index);
                const msg = try std.fmt.allocPrint(allocator, "Parse error: {s}", .{@errorName(err)});
                try owned_messages.append(msg);
                try diagnostics.append(.{
                    .range = .{ .start = pos, .end = pos },
                    .severity = 1,
                    .message = msg,
                });
                zsh_lisp.lisp.clearReaderErrorContext();
                break;
            },
        };
        const next = maybe_next orelse break;
        try forms.append(next);
    }

    const maybe_diags: ?[]zsh_lisp.lisp.Diagnostic = zsh_lisp.lisp.checkFormsWithSourcePath(allocator, forms.items, source_path) catch |err| blk: {
        const msg = try std.fmt.allocPrint(allocator, "Check error: {s}", .{@errorName(err)});
        try owned_messages.append(msg);
        try diagnostics.append(.{
            .range = zero_range,
            .severity = 1,
            .message = msg,
        });
        break :blk null;
    };
    defer if (maybe_diags) |diags| allocator.free(diags);

    if (maybe_diags) |diags| {
        for (diags) |diag| {
            const span = source_map.get(.{ .ptr = @intFromPtr(diag.symbol.ptr), .len = diag.symbol.len }) orelse continue;

            const start_pos = lspPositionFromByteIndexUtf16(source, base_offset + span.start);
            const end_pos = lspPositionFromByteIndexUtf16(source, base_offset + span.end);

            const severity: u8 = switch (diag.kind) {
                .unbound_symbol => 1,
                .unused_local => 2,
                .unreachable_form => 2,
                .suspicious_exec => 1,
                .suspicious_exec_arg => 1,
                .suspicious_pipe => 1,
                .suspicious_pipe_arg => 1,
                .unsafe_shell_exec => 1,
                .unchecked_exit => 2,
            };

            const msg = switch (diag.kind) {
                .unbound_symbol => try std.fmt.allocPrint(allocator, "Unbound symbol: {s}", .{diag.symbol}),
                .unused_local => try std.fmt.allocPrint(allocator, "Unused local: {s}", .{diag.symbol}),
                .unreachable_form => try std.fmt.allocPrint(allocator, "Unreachable form: {s}", .{diag.symbol}),
                .suspicious_exec => try std.fmt.allocPrint(
                    allocator,
                    "Suspicious exec commandline (missing :shell true?): {s}",
                    .{diag.symbol},
                ),
                .suspicious_exec_arg => try std.fmt.allocPrint(
                    allocator,
                    "Suspicious exec argv argument (globs/tilde won't expand without :shell true): {s}",
                    .{diag.symbol},
                ),
                .suspicious_pipe => try std.fmt.allocPrint(
                    allocator,
                    "Suspicious pipe stage commandline (pipe stages are argv; split args or use exec with :shell true): {s}",
                    .{diag.symbol},
                ),
                .suspicious_pipe_arg => try std.fmt.allocPrint(
                    allocator,
                    "Suspicious pipe argv argument (globs/tilde won't expand in pipe stages): {s}",
                    .{diag.symbol},
                ),
                .unsafe_shell_exec => try std.fmt.allocPrint(
                    allocator,
                    "Unsafe :shell exec command (non-literal string): {s}",
                    .{diag.symbol},
                ),
                .unchecked_exit => try std.fmt.allocPrint(allocator, "Exit checks disabled (:check false)", .{}),
            };
            try owned_messages.append(msg);

            try diagnostics.append(.{
                .range = .{ .start = start_pos, .end = end_pos },
                .severity = severity,
                .code = @tagName(diag.kind),
                .message = msg,
            });
        }
    }

    const diags_owned = try diagnostics.toOwnedSlice();
    errdefer allocator.free(diags_owned);

    const owned_messages_owned = try owned_messages.toOwnedSlice();
    errdefer {
        for (owned_messages_owned) |m| allocator.free(m);
        allocator.free(owned_messages_owned);
    }

    return .{
        .diagnostics = diags_owned,
        .owned_messages = owned_messages_owned,
    };
}

const LspSemanticTokenType = enum(u32) {
    comment,
    string,
    number,
    keyword,
    operator,
    function,
    variable,
};

const lsp_semantic_special_forms = [_][]const u8{
    "quote",
    "if",
    "and",
    "or",
    "do",
    "ns",
    "load",
    "require",
    "with-exec-stub",
    "with-pipe-stub",
    "with-exec",
    "def!",
    "set!",
    "let*",
    "fn*",
    "defmacro!",
    "deftest",
    "use-fixtures",
    "snapshot",
    "macroexpand",
    "run-tests",
};

const lsp_semantic_operator_builtins = [_][]const u8{
    "+",
    "-",
    "*",
    "/",
    "=",
};

const lsp_semantic_function_builtins = [_][]const u8{
    "atom",
    "deref",
    "reset!",
    "swap!",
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
    "zsh/glob",
    "exec",
    "pipe",
    "kill",
    "is",
    "list",
};

fn lspSemanticListContains(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn lspSemanticIsAtomDelimiter(ch: u8) bool {
    return std.ascii.isWhitespace(ch) or switch (ch) {
        '(', ')', '[', ']', '{', '}', '"', '\'', ';', '#' => true,
        else => false,
    };
}

fn lspSemanticAdvanceUtf16(text: []const u8, index: *usize, line: *u32, character: *u32) void {
    if (index.* >= text.len) return;

    if (text[index.*] == '\n') {
        line.* += 1;
        character.* = 0;
        index.* += 1;
        return;
    }

    const len_u3 = std.unicode.utf8ByteSequenceLength(text[index.*]) catch {
        character.* += 1;
        index.* += 1;
        return;
    };
    const len: usize = @intCast(len_u3);
    if (index.* + len > text.len) {
        character.* += 1;
        index.* = text.len;
        return;
    }

    const slice = text[index.* .. index.* + len];
    const cp: u21 = switch (len) {
        1 => slice[0],
        2 => std.unicode.utf8Decode2(slice[0..2].*) catch {
            character.* += 1;
            index.* += 1;
            return;
        },
        3 => std.unicode.utf8Decode3(slice[0..3].*) catch {
            character.* += 1;
            index.* += 1;
            return;
        },
        4 => std.unicode.utf8Decode4(slice[0..4].*) catch {
            character.* += 1;
            index.* += 1;
            return;
        },
        else => unreachable,
    };

    character.* += @intCast(std.unicode.utf16CodepointSequenceLength(cp) catch 1);
    index.* += len;
}

fn lspSemanticTokenLooksNumeric(token: []const u8) bool {
    if (token.len == 0) return false;

    const start: usize = if (token[0] == '-' or token[0] == '+') 1 else 0;
    if (start == token.len) return false;

    var is_int = true;
    for (token[start..]) |ch| {
        if (!std.ascii.isDigit(ch)) {
            is_int = false;
            break;
        }
    }
    if (is_int) return true;

    const has_float_hint = std.mem.indexOfScalar(u8, token, '.') != null or std.mem.indexOfAny(u8, token, "eE") != null;
    if (!has_float_hint) return false;
    _ = std.fmt.parseFloat(f64, token) catch return false;
    return true;
}

fn lspSemanticAtomTokenType(token: []const u8) LspSemanticTokenType {
    if (token.len == 0) return .variable;

    if (token[0] == ':') return .keyword;
    if (std.mem.eql(u8, token, "nil") or std.mem.eql(u8, token, "true") or std.mem.eql(u8, token, "false")) return .keyword;

    if (lspSemanticTokenLooksNumeric(token)) return .number;

    if (lspSemanticListContains(lsp_semantic_special_forms[0..], token)) return .keyword;
    if (lspSemanticListContains(lsp_semantic_operator_builtins[0..], token)) return .operator;
    if (lspSemanticListContains(lsp_semantic_function_builtins[0..], token)) return .function;

    return .variable;
}

fn lspSemanticTokensAppend(
    out: *std.array_list.Managed(u32),
    prev_line: *u32,
    prev_character: *u32,
    have_prev: *bool,
    token_type: LspSemanticTokenType,
    start_line: u32,
    start_character: u32,
    length: u32,
) std.mem.Allocator.Error!void {
    if (length == 0) return;

    const delta_line: u32 = if (have_prev.*) start_line - prev_line.* else start_line;
    const delta_start: u32 = if (have_prev.* and delta_line == 0) start_character - prev_character.* else start_character;

    try out.appendSlice(&.{
        delta_line,
        delta_start,
        length,
        @intFromEnum(token_type),
        0,
    });

    prev_line.* = start_line;
    prev_character.* = start_character;
    have_prev.* = true;
}

fn lspSemanticTokensDataAlloc(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error![]u32 {
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    var out = std.array_list.Managed(u32).init(allocator);
    errdefer out.deinit();

    var i: usize = base_offset;
    const pos = lspPositionFromByteIndexUtf16(source, base_offset);
    var line: u32 = pos.line;
    var character: u32 = pos.character;

    var prev_line: u32 = 0;
    var prev_character: u32 = 0;
    var have_prev = false;

    while (i < source.len) {
        const ch = source[i];
        switch (ch) {
            ' ', '\t', '\r', '\n' => lspSemanticAdvanceUtf16(source, &i, &line, &character),
            ';' => {
                const start_line = line;
                const start_character = character;

                while (i < source.len and source[i] != '\n') {
                    lspSemanticAdvanceUtf16(source, &i, &line, &character);
                }

                try lspSemanticTokensAppend(
                    &out,
                    &prev_line,
                    &prev_character,
                    &have_prev,
                    .comment,
                    start_line,
                    start_character,
                    character - start_character,
                );
            },
            '#' => {
                if (i + 1 < source.len and source[i + 1] == '{') {
                    lspSemanticAdvanceUtf16(source, &i, &line, &character);
                    lspSemanticAdvanceUtf16(source, &i, &line, &character);
                    continue;
                }
                lspSemanticAdvanceUtf16(source, &i, &line, &character);
            },
            '(', ')', '[', ']', '{', '}', '\'' => lspSemanticAdvanceUtf16(source, &i, &line, &character),
            '"' => {
                var seg_start_line = line;
                var seg_start_character = character;

                lspSemanticAdvanceUtf16(source, &i, &line, &character);

                while (i < source.len) {
                    const b = source[i];
                    if (b == '"') {
                        lspSemanticAdvanceUtf16(source, &i, &line, &character);
                        try lspSemanticTokensAppend(
                            &out,
                            &prev_line,
                            &prev_character,
                            &have_prev,
                            .string,
                            seg_start_line,
                            seg_start_character,
                            character - seg_start_character,
                        );
                        break;
                    }

                    if (b == '\n') {
                        try lspSemanticTokensAppend(
                            &out,
                            &prev_line,
                            &prev_character,
                            &have_prev,
                            .string,
                            seg_start_line,
                            seg_start_character,
                            character - seg_start_character,
                        );

                        lspSemanticAdvanceUtf16(source, &i, &line, &character);
                        seg_start_line = line;
                        seg_start_character = character;
                        continue;
                    }

                    if (b == '\\') {
                        lspSemanticAdvanceUtf16(source, &i, &line, &character);
                        if (i < source.len and source[i] != '\n') {
                            lspSemanticAdvanceUtf16(source, &i, &line, &character);
                        }
                        continue;
                    }

                    lspSemanticAdvanceUtf16(source, &i, &line, &character);
                }

                if (i >= source.len and (seg_start_line != line or seg_start_character != character)) {
                    try lspSemanticTokensAppend(
                        &out,
                        &prev_line,
                        &prev_character,
                        &have_prev,
                        .string,
                        seg_start_line,
                        seg_start_character,
                        character - seg_start_character,
                    );
                }
            },
            else => {
                const start_index = i;
                const start_line = line;
                const start_character = character;

                while (i < source.len) {
                    const b = source[i];
                    if (lspSemanticIsAtomDelimiter(b)) break;
                    lspSemanticAdvanceUtf16(source, &i, &line, &character);
                }

                const token = source[start_index..i];
                const token_type = lspSemanticAtomTokenType(token);
                try lspSemanticTokensAppend(
                    &out,
                    &prev_line,
                    &prev_character,
                    &have_prev,
                    token_type,
                    start_line,
                    start_character,
                    character - start_character,
                );
            },
        }
    }

    const data = try out.toOwnedSlice();
    out.deinit();
    return data;
}

const LspCodeActionsResult = struct {
    actions: []const LspCodeAction,
    owned_edits: []const []LspTextEdit,

    pub fn deinit(self: @This(), allocator: std.mem.Allocator) void {
        for (self.owned_edits) |edits| allocator.free(edits);
        if (self.owned_edits.len != 0) allocator.free(@constCast(self.owned_edits));
        if (self.actions.len != 0) allocator.free(@constCast(self.actions));
    }
};

fn skipLispTrivia(source: []const u8, start: usize) usize {
    var i = @min(start, source.len);
    while (i < source.len) {
        switch (source[i]) {
            ' ', '\t', '\r', '\n' => i += 1,
            ';' => {
                i += 1;
                while (i < source.len and source[i] != '\n') i += 1;
            },
            else => break,
        }
    }
    return i;
}

fn findMatchingCloseBrace(source: []const u8, open_index: usize) ?usize {
    if (open_index >= source.len or source[open_index] != '{') return null;

    var i = open_index + 1;
    var depth: usize = 1;
    var in_string = false;

    while (i < source.len) {
        const ch = source[i];

        if (in_string) {
            switch (ch) {
                '\\' => {
                    i += 1;
                    if (i < source.len) i += 1;
                    continue;
                },
                '"' => {
                    in_string = false;
                    i += 1;
                    continue;
                },
                else => {
                    i += 1;
                    continue;
                },
            }
        }

        switch (ch) {
            '"' => {
                in_string = true;
                i += 1;
                continue;
            },
            ';' => {
                i += 1;
                while (i < source.len and source[i] != '\n') i += 1;
                continue;
            },
            '{' => {
                depth += 1;
                i += 1;
                continue;
            },
            '}' => {
                depth -= 1;
                if (depth == 0) return i;
                i += 1;
                continue;
            },
            else => {
                i += 1;
                continue;
            },
        }
    }

    return null;
}

fn selectionIntersects(start: usize, end: usize, span_start: usize, span_end: usize) bool {
    if (start == end) {
        return start >= span_start and start < span_end;
    }
    return start < span_end and end > span_start;
}

fn findExecCallForCommandToken(value: zsh_lisp.lisp.Value, cmd_token: []const u8) ?[]const zsh_lisp.lisp.Value {
    switch (value) {
        .list => |items| {
            if (items.len >= 2) {
                const head = switch (items[0]) {
                    .symbol => |sym| sym,
                    else => null,
                };
                if (head) |sym| {
                    if (std.mem.eql(u8, sym, "exec")) {
                        const cmd_index: usize = switch (items[1]) {
                            .map => 2,
                            else => 1,
                        };
                        if (cmd_index < items.len) {
                            const cmd_str = switch (items[cmd_index]) {
                                .string => |s| s,
                                else => null,
                            };
                            if (cmd_str) |s| {
                                if (s.ptr == cmd_token.ptr and s.len == cmd_token.len) return items;
                            }
                        }
                    }
                }
            }

            for (items) |item| {
                if (findExecCallForCommandToken(item, cmd_token)) |found| return found;
            }
            return null;
        },
        .vector => |items| {
            for (items) |item| {
                if (findExecCallForCommandToken(item, cmd_token)) |found| return found;
            }
            return null;
        },
        .map => |entries| {
            for (entries) |entry| {
                if (findExecCallForCommandToken(entry.key, cmd_token)) |found| return found;
                if (findExecCallForCommandToken(entry.value, cmd_token)) |found| return found;
            }
            return null;
        },
        .set => |items| {
            for (items) |item| {
                if (findExecCallForCommandToken(item, cmd_token)) |found| return found;
            }
            return null;
        },
        .nil, .boolean, .integer, .float, .string, .symbol, .keyword, .builtin, .lambda, .macro, .atom => return null,
    }
}

fn lspCodeActionsAlloc(
    allocator: std.mem.Allocator,
    uri: []const u8,
    source: []const u8,
    source_path: ?[]const u8,
    request_range: LspRange,
) std.mem.Allocator.Error!LspCodeActionsResult {
    const empty_actions: []const LspCodeAction = &[_]LspCodeAction{};
    const empty_owned_edits: []const []LspTextEdit = &[_][]LspTextEdit{};

    const request_start = lspByteIndexFromPositionUtf16(source, request_range.start) orelse {
        return .{ .actions = empty_actions, .owned_edits = empty_owned_edits };
    };
    const request_end = lspByteIndexFromPositionUtf16(source, request_range.end) orelse {
        return .{ .actions = empty_actions, .owned_edits = empty_owned_edits };
    };

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    var source_map: zsh_lisp.lisp.SourceMap = .empty;
    defer source_map.deinit(allocator);

    var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(allocator);
    defer {
        for (forms.items) |*form| form.deinit(allocator);
        forms.deinit();
    }

    var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
    while (true) {
        const maybe_next = reader.readNext(allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                zsh_lisp.lisp.clearReaderErrorContext();
                break;
            },
        };
        const next = maybe_next orelse break;
        try forms.append(next);
    }

    const maybe_diags: ?[]zsh_lisp.lisp.Diagnostic = zsh_lisp.lisp.checkFormsWithSourcePath(allocator, forms.items, source_path) catch null;
    defer if (maybe_diags) |diags| allocator.free(diags);

    const diags = maybe_diags orelse {
        return .{ .actions = empty_actions, .owned_edits = empty_owned_edits };
    };

    var actions = std.array_list.Managed(LspCodeAction).init(allocator);
    errdefer actions.deinit();

    var owned_edits = std.array_list.Managed([]LspTextEdit).init(allocator);
    errdefer {
        for (owned_edits.items) |edits| allocator.free(edits);
        owned_edits.deinit();
    }

    for (diags) |diag| {
        switch (diag.kind) {
            .suspicious_exec => {
                const cmd_span = spanForSlice(&source_map, diag.symbol) orelse continue;
                const span_start = base_offset + cmd_span.start;
                const span_end = base_offset + cmd_span.end;
                if (!selectionIntersects(request_start, request_end, span_start, span_end)) continue;

                var found_items: ?[]const zsh_lisp.lisp.Value = null;
                for (forms.items) |form| {
                    found_items = findExecCallForCommandToken(form, diag.symbol);
                    if (found_items != null) break;
                }
                const items = found_items orelse continue;
                if (items.len < 2) continue;

                const exec_sym = switch (items[0]) {
                    .symbol => |s| s,
                    else => continue,
                };
                const exec_span = spanForSlice(&source_map, exec_sym) orelse continue;

                const has_options_map = switch (items[1]) {
                    .map => true,
                    else => false,
                };

                var insert_at: usize = base_offset + exec_span.end;
                if (has_options_map) {
                    const map_open = skipLispTrivia(parts.rest, exec_span.end);
                    if (map_open >= parts.rest.len or parts.rest[map_open] != '{') continue;
                    const map_close = findMatchingCloseBrace(parts.rest, map_open) orelse continue;
                    insert_at = base_offset + map_close;
                }

                const insert_pos = lspPositionFromByteIndexUtf16(source, insert_at);
                const title = if (has_options_map) "Add `:shell true` to `exec` options" else "Add `{:shell true}` to `exec`";
                const new_text = if (has_options_map) " :shell true" else " {:shell true}";

                const edits = blk: {
                    const tmp = try allocator.alloc(LspTextEdit, 1);
                    errdefer allocator.free(tmp);
                    tmp[0] = .{
                        .range = .{ .start = insert_pos, .end = insert_pos },
                        .newText = new_text,
                    };
                    try owned_edits.append(tmp);
                    break :blk tmp;
                };

                try actions.append(.{
                    .title = title,
                    .edit = .{ .uri = uri, .edits = edits },
                });
            },
            .suspicious_pipe => {
                const cmd_span = spanForSlice(&source_map, diag.symbol) orelse continue;
                const span_start = base_offset + cmd_span.start;
                const span_end = base_offset + cmd_span.end;
                if (!selectionIntersects(request_start, request_end, span_start, span_end)) continue;
                if (span_start >= source.len or span_end > source.len or span_end <= span_start) continue;

                const token = source[span_start..span_end];
                if (token.len < 2 or token[0] != '"' or token[token.len - 1] != '"') continue;

                const inner = token[1 .. token.len - 1];
                if (inner.len < 3) continue;
                if (inner[0] == ' ' or inner[inner.len - 1] == ' ') continue;
                if (std.mem.indexOf(u8, inner, "  ") != null) continue;

                if (std.mem.indexOfAny(u8, inner, "\\\t\r\n") != null) continue;
                if (std.mem.indexOfAny(u8, inner, "\"'|;&><") != null) continue;

                const space_count = std.mem.count(u8, inner, " ");
                if (space_count == 0) continue;

                const edits = blk: {
                    const tmp = try allocator.alloc(LspTextEdit, space_count);
                    errdefer allocator.free(tmp);

                    var edit_i: usize = 0;
                    var i: usize = inner.len;
                    while (i > 0) {
                        i -= 1;
                        if (inner[i] != ' ') continue;

                        const start_byte = span_start + 1 + i;
                        const start_pos = lspPositionFromByteIndexUtf16(source, start_byte);
                        const end_pos = lspPositionFromByteIndexUtf16(source, start_byte + 1);

                        tmp[edit_i] = .{
                            .range = .{ .start = start_pos, .end = end_pos },
                            .newText = "\" \"",
                        };
                        edit_i += 1;
                    }
                    if (edit_i != space_count) {
                        allocator.free(tmp);
                        continue;
                    }

                    try owned_edits.append(tmp);
                    break :blk tmp;
                };
                try actions.append(.{
                    .title = "Split `pipe` stage into argv",
                    .edit = .{ .uri = uri, .edits = edits },
                });
            },
            else => continue,
        }
    }

    if (actions.items.len == 0) {
        actions.deinit();
        owned_edits.deinit();
        return .{ .actions = empty_actions, .owned_edits = empty_owned_edits };
    }

    const owned_edits_slice = try owned_edits.toOwnedSlice();
    errdefer {
        for (owned_edits_slice) |edits| allocator.free(edits);
        allocator.free(owned_edits_slice);
    }

    const actions_slice = try actions.toOwnedSlice();
    errdefer allocator.free(actions_slice);

    return .{
        .actions = actions_slice,
        .owned_edits = owned_edits_slice,
    };
}

const RenameSymbolToken = struct {
    name: []const u8,
    span: zsh_lisp.lisp.Span,
};

const LspRenameEdits = struct {
    edits: []LspTextEdit,
    owned_new_text: [][]u8,

    pub fn deinit(self: LspRenameEdits, allocator: std.mem.Allocator) void {
        for (self.owned_new_text) |buf| allocator.free(buf);
        allocator.free(self.owned_new_text);
        allocator.free(self.edits);
    }
};

fn lspRenameNewNameValid(name: []const u8) bool {
    if (name.len == 0) return false;
    if (std.mem.indexOfScalar(u8, name, '/') != null) return false;
    return true;
}

fn symbolLocalName(name: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, name, '/')) |slash| {
        const start = slash + 1;
        if (start < name.len) return name[start..];
    }
    return name;
}

fn renamedSymbolTextAlloc(allocator: std.mem.Allocator, original: []const u8, new_local: []const u8) std.mem.Allocator.Error![]u8 {
    if (std.mem.lastIndexOfScalar(u8, original, '/')) |slash| {
        if (slash > 0 and (slash + 1) < original.len) {
            return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ original[0..slash], new_local });
        }
    }
    return try allocator.dupe(u8, new_local);
}

fn spanEql(a: zsh_lisp.lisp.Span, b: zsh_lisp.lisp.Span) bool {
    return a.start == b.start and a.end == b.end;
}

fn collectSymbolTokens(
    out: *std.array_list.Managed(RenameSymbolToken),
    source_map: *const zsh_lisp.lisp.SourceMap,
    value: zsh_lisp.lisp.Value,
) std.mem.Allocator.Error!void {
    switch (value) {
        .symbol => |name| {
            const span = spanForSlice(source_map, name) orelse return;
            try out.append(.{ .name = name, .span = span });
        },
        .list => |items| for (items) |item| try collectSymbolTokens(out, source_map, item),
        .vector => |items| for (items) |item| try collectSymbolTokens(out, source_map, item),
        .map => |entries| {
            for (entries) |entry| {
                try collectSymbolTokens(out, source_map, entry.key);
                try collectSymbolTokens(out, source_map, entry.value);
            }
        },
        .set => |items| for (items) |item| try collectSymbolTokens(out, source_map, item),
        .nil, .boolean, .integer, .float, .string, .keyword, .builtin, .lambda, .macro, .atom => {},
    }
}

fn lspPrepareRenameRangeAlloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    cursor_byte_index: usize,
) std.mem.Allocator.Error!?LspRange {
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;
    if (cursor_byte_index < base_offset) return null;

    var source_map: zsh_lisp.lisp.SourceMap = .empty;
    defer source_map.deinit(allocator);

    var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(allocator);
    defer {
        for (forms.items) |*form| form.deinit(allocator);
        forms.deinit();
    }

    var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
    while (true) {
        const maybe_next = reader.readNext(allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                zsh_lisp.lisp.clearReaderErrorContext();
                break;
            },
        };
        const next = maybe_next orelse break;
        try forms.append(next);
    }

    const cursor = cursor_byte_index - base_offset;
    const token = findTokenAtCursor(forms.items, &source_map, cursor) orelse return null;
    const sym = switch (token) {
        .symbol => |s| s,
        .keyword => return null,
    };

    _ = try findDefinitionSpanAtCursor(allocator, forms.items, &source_map, cursor) orelse return null;

    return .{
        .start = lspPositionFromByteIndexUtf16(source, base_offset + sym.span.start),
        .end = lspPositionFromByteIndexUtf16(source, base_offset + sym.span.end),
    };
}

fn lspRenameEditsAtCursorAlloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    cursor_byte_index: usize,
    new_name: []const u8,
) std.mem.Allocator.Error!?LspRenameEdits {
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;
    if (cursor_byte_index < base_offset) return null;

    var source_map: zsh_lisp.lisp.SourceMap = .empty;
    defer source_map.deinit(allocator);

    var forms = std.array_list.Managed(zsh_lisp.lisp.Value).init(allocator);
    defer {
        for (forms.items) |*form| form.deinit(allocator);
        forms.deinit();
    }

    var reader = zsh_lisp.lisp.Reader.initWithSourceMap(parts.rest, &source_map);
    while (true) {
        const maybe_next = reader.readNext(allocator) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                zsh_lisp.lisp.clearReaderErrorContext();
                break;
            },
        };
        const next = maybe_next orelse break;
        try forms.append(next);
    }

    const cursor = cursor_byte_index - base_offset;
    const token = findTokenAtCursor(forms.items, &source_map, cursor) orelse return null;
    const sym = switch (token) {
        .symbol => |s| s,
        .keyword => return null,
    };

    const target_def_span = try findDefinitionSpanAtCursor(allocator, forms.items, &source_map, cursor) orelse return null;
    const old_local = symbolLocalName(sym.name);
    if (old_local.len == 0) return null;

    var tokens = std.array_list.Managed(RenameSymbolToken).init(allocator);
    defer tokens.deinit();
    for (forms.items) |form| try collectSymbolTokens(&tokens, &source_map, form);

    std.mem.sort(RenameSymbolToken, tokens.items, {}, struct {
        fn lessThan(_: void, a: RenameSymbolToken, b: RenameSymbolToken) bool {
            return a.span.start < b.span.start;
        }
    }.lessThan);

    var edits = std.array_list.Managed(LspTextEdit).init(allocator);
    defer edits.deinit();

    var owned_new_text = std.array_list.Managed([]u8).init(allocator);
    defer {
        for (owned_new_text.items) |buf| allocator.free(buf);
        owned_new_text.deinit();
    }

    for (tokens.items) |tok| {
        if (!std.mem.eql(u8, symbolLocalName(tok.name), old_local)) continue;

        const def_span = (try findDefinitionSpanAtCursor(allocator, forms.items, &source_map, tok.span.start)) orelse continue;
        if (!spanEql(def_span, target_def_span)) continue;

        const replacement = try renamedSymbolTextAlloc(allocator, tok.name, new_name);
        try owned_new_text.append(replacement);

        const range: LspRange = .{
            .start = lspPositionFromByteIndexUtf16(source, base_offset + tok.span.start),
            .end = lspPositionFromByteIndexUtf16(source, base_offset + tok.span.end),
        };

        try edits.append(.{ .range = range, .newText = replacement });
    }

    if (edits.items.len == 0) return null;

    const edits_owned = try edits.toOwnedSlice();
    errdefer allocator.free(edits_owned);

    const owned_new_text_owned = try owned_new_text.toOwnedSlice();
    errdefer {
        for (owned_new_text_owned) |buf| allocator.free(buf);
        allocator.free(owned_new_text_owned);
    }

    return .{
        .edits = edits_owned,
        .owned_new_text = owned_new_text_owned,
    };
}

fn completionCandidatesAdd(
    allocator: std.mem.Allocator,
    candidates: *std.StringHashMapUnmanaged(void),
    name: []const u8,
) std.mem.Allocator.Error!void {
    if (candidates.contains(name)) return;
    try candidates.put(allocator, name, {});
}

fn completionCandidatesAddOwned(
    allocator: std.mem.Allocator,
    candidates: *std.StringHashMapUnmanaged(void),
    owned_names: *std.array_list.Managed([]u8),
    name_owned: []u8,
) std.mem.Allocator.Error!void {
    if (candidates.contains(name_owned)) {
        allocator.free(name_owned);
        return;
    }
    try owned_names.append(name_owned);
    errdefer {
        _ = owned_names.pop();
        allocator.free(name_owned);
    }

    try completionCandidatesAdd(allocator, candidates, name_owned);
}

fn addStaticCompletionCandidates(
    allocator: std.mem.Allocator,
    candidates: *std.StringHashMapUnmanaged(void),
) std.mem.Allocator.Error!void {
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
    for (core) |name| try completionCandidatesAdd(allocator, candidates, name);

    const special = [_][]const u8{
        "quote",
        "if",
        "and",
        "or",
        "do",
        "ns",
        "load",
        "require",
        "with-exec-stub",
        "with-pipe-stub",
        "with-exec",
        "def!",
        "set!",
        "let*",
        "fn*",
        "defmacro!",
        "deftest",
        "use-fixtures",
        "snapshot",
        "macroexpand",
        "run-tests",
    };
    for (special) |name| try completionCandidatesAdd(allocator, candidates, name);

    const keywords = [_][]const u8{
        ":cwd",
        ":env",
        ":shell",
        ":capture-shell-state",
        ":shell-backend",
        ":shell-bin",
        ":shell-rc",
        ":check",
        ":trace",
        ":stdin",
        ":stdin-b64",
        ":stdin-file",
        ":max-output-bytes",
        ":stdio",
        ":stdout",
        ":stderr",
        ":file",
        ":append",
        ":before-each",
        ":after-each",
        ":filter",
        ":snapshot-file",
        ":update-snapshots",
    };
    for (keywords) |name| try completionCandidatesAdd(allocator, candidates, name);
}

fn collectCompletionCandidatesFromValue(
    allocator: std.mem.Allocator,
    candidates: *std.StringHashMapUnmanaged(void),
    owned_names: *std.array_list.Managed([]u8),
    current_ns: *?[]const u8,
    value: zsh_lisp.lisp.Value,
) std.mem.Allocator.Error!void {
    switch (value) {
        .nil, .boolean, .integer, .float, .string, .keyword, .builtin, .lambda, .macro, .atom, .symbol => {},
        .list => |items| try collectCompletionCandidatesFromList(allocator, candidates, owned_names, current_ns, items),
        .vector => |items| for (items) |item| try collectCompletionCandidatesFromValue(allocator, candidates, owned_names, current_ns, item),
        .map => |entries| for (entries) |entry| {
            try collectCompletionCandidatesFromValue(allocator, candidates, owned_names, current_ns, entry.key);
            try collectCompletionCandidatesFromValue(allocator, candidates, owned_names, current_ns, entry.value);
        },
        .set => |items| for (items) |item| try collectCompletionCandidatesFromValue(allocator, candidates, owned_names, current_ns, item),
    }
}

fn collectCompletionCandidatesFromList(
    allocator: std.mem.Allocator,
    candidates: *std.StringHashMapUnmanaged(void),
    owned_names: *std.array_list.Managed([]u8),
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
) std.mem.Allocator.Error!void {
    if (items.len == 0) return;

    const head_sym = switch (items[0]) {
        .symbol => |sym| sym,
        else => null,
    };

    if (head_sym) |sym| {
        if (std.mem.eql(u8, sym, "quote")) return;

        if (std.mem.eql(u8, sym, "ns")) {
            if (items.len >= 2) {
                current_ns.* = switch (items[1]) {
                    .symbol => |name| name,
                    else => null,
                };
            }
        }

        if (std.mem.eql(u8, sym, "def!") or std.mem.eql(u8, sym, "defmacro!") or std.mem.eql(u8, sym, "deftest")) {
            if (items.len >= 2) {
                const raw_name = switch (items[1]) {
                    .symbol => |name| name,
                    else => null,
                };
                if (raw_name) |name| {
                    try completionCandidatesAdd(allocator, candidates, name);

                    if (current_ns.*) |ns| {
                        if (std.mem.indexOfScalar(u8, name, '/') == null) {
                            const qualified = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ ns, name });
                            try completionCandidatesAddOwned(allocator, candidates, owned_names, qualified);
                        }
                    }
                }
            }
        }

        if (std.mem.eql(u8, sym, "let*") and items.len >= 2) {
            const bindings = switch (items[1]) {
                .vector => |vec| vec,
                else => null,
            };
            if (bindings) |vec| {
                var idx: usize = 0;
                while (idx < vec.len) : (idx += 2) {
                    const name = switch (vec[idx]) {
                        .symbol => |s| s,
                        else => null,
                    };
                    if (name) |sym_name| {
                        try completionCandidatesAdd(allocator, candidates, sym_name);
                    }
                }
            }
        }

        if (std.mem.eql(u8, sym, "fn*") and items.len >= 2) {
            const params = switch (items[1]) {
                .vector => |vec| vec,
                else => null,
            };
            if (params) |vec| {
                for (vec) |param| {
                    const name = switch (param) {
                        .symbol => |s| s,
                        else => null,
                    };
                    if (name) |sym_name| {
                        try completionCandidatesAdd(allocator, candidates, sym_name);
                    }
                }
            }
        }
    }

    for (items) |item| try collectCompletionCandidatesFromValue(allocator, candidates, owned_names, current_ns, item);
}

const DefinitionBinding = struct {
    def_span: ?zsh_lisp.lisp.Span = null,
};

const DefinitionScope = struct {
    allocator: std.mem.Allocator,
    parent: ?*DefinitionScope,
    bindings: std.StringHashMapUnmanaged(DefinitionBinding) = .empty,

    fn init(allocator: std.mem.Allocator, parent: ?*DefinitionScope) DefinitionScope {
        return .{ .allocator = allocator, .parent = parent };
    }

    fn deinit(self: *DefinitionScope) void {
        self.bindings.deinit(self.allocator);
        self.bindings = .empty;
    }

    fn root(self: *DefinitionScope) *DefinitionScope {
        var current: *DefinitionScope = self;
        while (current.parent) |p| current = p;
        return current;
    }

    fn define(self: *DefinitionScope, name: []const u8, binding: DefinitionBinding) !void {
        try self.bindings.put(self.allocator, name, binding);
    }

    fn lookup(self: *DefinitionScope, name: []const u8) ?DefinitionBinding {
        var current: ?*DefinitionScope = self;
        while (current) |scope| {
            if (scope.bindings.get(name)) |binding| return binding;
            current = scope.parent;
        }
        return null;
    }

    fn defineCore(self: *DefinitionScope) !void {
        const core = [_][]const u8{ "+", "-", "*", "/", "=", "str", "pr-str", "exec", "pipe", "is", "list" };
        for (core) |name| {
            try self.define(name, .{ .def_span = null });
        }
    }
};

const Promise = struct {
    name: []const u8,
    def_span: zsh_lisp.lisp.Span,
};

fn promiseIndex(promises: []const Promise, name: []const u8, realized: usize) ?usize {
    const limit = @min(realized, promises.len);
    var idx: usize = limit;
    while (idx > 0) {
        idx -= 1;
        if (std.mem.eql(u8, promises[idx].name, name)) return idx;
    }
    return null;
}

fn spanForSlice(source_map: *const zsh_lisp.lisp.SourceMap, slice: []const u8) ?zsh_lisp.lisp.Span {
    return source_map.get(.{ .ptr = @intFromPtr(slice.ptr), .len = slice.len });
}

fn cursorInSpan(cursor: usize, span: zsh_lisp.lisp.Span) bool {
    return cursor >= span.start and cursor < span.end;
}

fn qualifiedNameOwned(
    allocator: std.mem.Allocator,
    owned_names: *std.array_list.Managed([]u8),
    current_ns: ?[]const u8,
    name: []const u8,
) std.mem.Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return name;
    const ns = current_ns orelse return name;

    const owned = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ ns, name });
    errdefer allocator.free(owned);
    try owned_names.append(owned);
    return owned;
}

fn qualifiedLookupAlloc(allocator: std.mem.Allocator, current_ns: ?[]const u8, name: []const u8) std.mem.Allocator.Error!?[]u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
    const ns = current_ns orelse return null;
    return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ ns, name });
}

fn resolveDefinitionSpan(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    promises: []const Promise,
    realized: usize,
    current_ns: ?[]const u8,
    name: []const u8,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (promiseIndex(promises, name, realized)) |idx| return promises[idx].def_span;
    if (scope.lookup(name)) |binding| return binding.def_span;

    const qualified = try qualifiedLookupAlloc(allocator, current_ns, name) orelse return null;
    defer allocator.free(qualified);

    if (promiseIndex(promises, qualified, realized)) |idx| return promises[idx].def_span;
    if (scope.lookup(qualified)) |binding| return binding.def_span;
    return null;
}

fn findDefinitionSpanAtCursor(
    allocator: std.mem.Allocator,
    forms: []const zsh_lisp.lisp.Value,
    source_map: *const zsh_lisp.lisp.SourceMap,
    cursor: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    var owned_names = std.array_list.Managed([]u8).init(allocator);
    defer {
        for (owned_names.items) |buf| allocator.free(buf);
        owned_names.deinit();
    }

    var promises = std.array_list.Managed(Promise).init(allocator);
    defer promises.deinit();

    var current_ns: ?[]const u8 = null;

    var root_scope = DefinitionScope.init(allocator, null);
    defer root_scope.deinit();
    try root_scope.defineCore();

    for (forms) |form| {
        if (try findDefinitionInValue(
            allocator,
            &root_scope,
            &owned_names,
            &promises,
            source_map,
            &current_ns,
            form,
            cursor,
            0,
        )) |span| return span;
    }

    return null;
}

fn findDefinitionInValue(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    value: zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    switch (value) {
        .nil, .boolean, .integer, .float, .string, .keyword, .builtin, .lambda, .macro, .atom => return null,
        .symbol => |name| {
            const span = spanForSlice(source_map, name) orelse return null;
            if (!cursorInSpan(cursor, span)) return null;
            return try resolveDefinitionSpan(allocator, scope, promises.items, realized, current_ns.*, name);
        },
        .list => |items| return findDefinitionInList(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized),
        .vector => |items| {
            for (items) |item| {
                if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, item, cursor, realized)) |span| return span;
            }
            return null;
        },
        .map => |entries| {
            for (entries) |entry| {
                if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, entry.key, cursor, realized)) |span| return span;
                if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, entry.value, cursor, realized)) |span| return span;
            }
            return null;
        },
        .set => |items| {
            for (items) |item| {
                if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, item, cursor, realized)) |span| return span;
            }
            return null;
        },
    }
}

fn findDefinitionInList(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len == 0) return null;

    const head_sym = switch (items[0]) {
        .symbol => |sym| sym,
        else => null,
    };

    if (head_sym) |sym| {
        if (std.mem.eql(u8, sym, "quote")) return null;
        if (std.mem.eql(u8, sym, "if")) return findDefinitionInIf(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "do")) return findDefinitionInDo(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "ns")) return findDefinitionInNs(current_ns, items);
        if (std.mem.eql(u8, sym, "load")) return findDefinitionInDo(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "require")) return findDefinitionInDo(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "def!")) return findDefinitionInDefLike(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "let*")) return findDefinitionInLet(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "fn*")) return findDefinitionInFn(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized, .delayed);
        if (std.mem.eql(u8, sym, "defmacro!")) return findDefinitionInDefLike(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "deftest")) return findDefinitionInDeftest(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "macroexpand")) return findDefinitionInMacroexpand(allocator, scope, owned_names, promises, source_map, current_ns, items, cursor, realized);
        if (std.mem.eql(u8, sym, "run-tests")) return null;
    }

    const op = items[0];
    if (fnLiteralList(op)) |fn_items| {
        if (try findDefinitionInFn(allocator, scope, owned_names, promises, source_map, current_ns, fn_items, cursor, realized, .immediate_call)) |span| return span;
    } else {
        if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, op, cursor, realized)) |span| return span;
    }

    for (items[1..]) |arg| {
        if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, arg, cursor, realized)) |span| return span;
    }

    return null;
}

fn findDefinitionInDo(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    for (items[1..]) |form| {
        if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, form, cursor, realized)) |span| return span;
    }
    return null;
}

fn findDefinitionInNs(current_ns: *?[]const u8, items: []const zsh_lisp.lisp.Value) ?zsh_lisp.lisp.Span {
    if (items.len < 2) return null;
    current_ns.* = switch (items[1]) {
        .symbol => |sym| sym,
        else => null,
    };
    return null;
}

fn findDefinitionInMacroexpand(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len < 2) return null;
    return findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[1], cursor, realized);
}

fn findDefinitionInDefLike(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len < 3) return null;

    const raw_name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return null,
    };

    const def_span = spanForSlice(source_map, raw_name) orelse return null;
    if (cursorInSpan(cursor, def_span)) return def_span;

    const name = try qualifiedNameOwned(allocator, owned_names, current_ns.*, raw_name);

    const previous_promises_len = promises.items.len;
    try promises.append(.{ .name = name, .def_span = def_span });
    defer promises.items = promises.items[0..previous_promises_len];

    const value_span = try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[2], cursor, realized);
    try scope.define(name, .{ .def_span = def_span });
    return value_span;
}

fn findDefinitionInDeftest(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    _ = realized;
    if (items.len < 3) return null;

    const raw_name = switch (items[1]) {
        .symbol => |sym| sym,
        else => return null,
    };

    const def_span = spanForSlice(source_map, raw_name) orelse return null;
    if (cursorInSpan(cursor, def_span)) return def_span;

    const name = try qualifiedNameOwned(allocator, owned_names, current_ns.*, raw_name);

    const previous_promises_len = promises.items.len;
    try promises.append(.{ .name = name, .def_span = def_span });
    defer promises.items = promises.items[0..previous_promises_len];

    var test_scope = DefinitionScope.init(allocator, scope);
    defer test_scope.deinit();

    const body_realized = promises.items.len;
    const body_span = try findDefinitionInFnBody(allocator, &test_scope, owned_names, promises, source_map, current_ns, items[2..], cursor, body_realized);

    try scope.root().define(name, .{ .def_span = def_span });
    return body_span;
}

fn findDefinitionInLet(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len < 3) return null;

    const bindings = switch (items[1]) {
        .vector => |vec| vec,
        else => return null,
    };

    var child = DefinitionScope.init(allocator, scope);
    defer child.deinit();

    var i: usize = 0;
    while (i + 1 < bindings.len) : (i += 2) {
        const raw_name = switch (bindings[i]) {
            .symbol => |sym| sym,
            else => continue,
        };

        const def_span = spanForSlice(source_map, raw_name) orelse continue;
        if (cursorInSpan(cursor, def_span)) return def_span;

        const previous_promises_len = promises.items.len;
        try promises.append(.{ .name = raw_name, .def_span = def_span });
        defer promises.items = promises.items[0..previous_promises_len];

        if (try findDefinitionInValue(allocator, &child, owned_names, promises, source_map, current_ns, bindings[i + 1], cursor, realized)) |span| return span;

        try child.define(raw_name, .{ .def_span = def_span });
    }

    for (items[2..]) |form| {
        if (try findDefinitionInValue(allocator, &child, owned_names, promises, source_map, current_ns, form, cursor, realized)) |span| return span;
    }

    return null;
}

const FnBodyMode = enum { delayed, immediate_call };

fn findDefinitionInFn(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
    mode: FnBodyMode,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len < 3) return null;

    const params_vec = switch (items[1]) {
        .vector => |vec| vec,
        else => return null,
    };

    var fn_scope = DefinitionScope.init(allocator, scope);
    defer fn_scope.deinit();

    for (params_vec) |param| {
        const name = switch (param) {
            .symbol => |sym| sym,
            else => continue,
        };

        const def_span = spanForSlice(source_map, name) orelse continue;
        if (cursorInSpan(cursor, def_span)) return def_span;
        try fn_scope.define(name, .{ .def_span = def_span });
    }

    const body_realized = switch (mode) {
        .delayed => promises.items.len,
        .immediate_call => realized,
    };

    return findDefinitionInFnBody(allocator, &fn_scope, owned_names, promises, source_map, current_ns, items[2..], cursor, body_realized);
}

fn findDefinitionInFnBody(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    body: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    for (body) |form| {
        if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, form, cursor, realized)) |span| return span;
    }
    return null;
}

fn findDefinitionInIf(
    allocator: std.mem.Allocator,
    scope: *DefinitionScope,
    owned_names: *std.array_list.Managed([]u8),
    promises: *std.array_list.Managed(Promise),
    source_map: *const zsh_lisp.lisp.SourceMap,
    current_ns: *?[]const u8,
    items: []const zsh_lisp.lisp.Value,
    cursor: usize,
    realized: usize,
) std.mem.Allocator.Error!?zsh_lisp.lisp.Span {
    if (items.len < 2) return null;

    const cond = items[1];
    if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, cond, cursor, realized)) |span| return span;

    const truthy = ifCondTruthiness(cond) orelse {
        if (items.len >= 3) {
            if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[2], cursor, realized)) |span| return span;
        }
        if (items.len >= 4) {
            if (try findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[3], cursor, realized)) |span| return span;
        }
        return null;
    };

    if (truthy) {
        if (items.len >= 3) return findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[2], cursor, realized);
        return null;
    }

    if (items.len >= 4) return findDefinitionInValue(allocator, scope, owned_names, promises, source_map, current_ns, items[3], cursor, realized);
    return null;
}

fn fnLiteralList(value: zsh_lisp.lisp.Value) ?[]const zsh_lisp.lisp.Value {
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

fn isFalseyValue(value: zsh_lisp.lisp.Value) bool {
    return switch (value) {
        .nil => true,
        .boolean => |b| !b,
        else => false,
    };
}

fn ifCondTruthiness(value: zsh_lisp.lisp.Value) ?bool {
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

const init_readme =
    \\# zsh-lisp project
    \\
    \\## Quickstart
    \\
    \\Run the sample script:
    \\  zsh-lisp run main.zl
    \\
    \\Format and lint:
    \\  zsh-lisp fmt main.zl > main.zl.tmp && mv main.zl.tmp main.zl
    \\  zsh-lisp check main.zl
    \\
    \\Run tests:
    \\  zsh-lisp test tests/basic.zl
    \\
;

const init_main =
    \\#!/usr/bin/env -S zsh-lisp run
    \\
    \\(do
    \\  (def! hello (exec "echo" "hello"))
    \\  (def! piped (pipe {:stdio :capture} ["echo" "hello"] ["sed" "s/hello/world/"]))
    \\  {:hello hello :piped piped})
    \\
;

const init_tests_basic =
    \\(deftest arithmetic
    \\  (is (= 3 (+ 1 2))))
    \\
;

const init_gitignore =
    \\# zsh-lisp
    \\*.zl.tmp
    \\*.tmp
    \\.DS_Store
    \\.zsh-lisp/
    \\.zig-cache/
    \\zig-out/
    \\
;

const init_ci_yml =
    \\name: CI
    \\
    \\on: [push, pull_request]
    \\
    \\jobs:
    \\  test:
    \\    runs-on: ubuntu-latest
    \\
    \\    steps:
    \\      - name: Checkout
    \\        uses: actions/checkout@v4
    \\
    \\      - name: Install zsh
    \\        run: sudo apt-get update && sudo apt-get install -y zsh
    \\
    \\      - name: Check for zsh-lisp
    \\        id: zsh_lisp
    \\        run: |
    \\          if command -v zsh-lisp >/dev/null 2>&1; then
    \\            echo "available=true" >> "$GITHUB_OUTPUT"
    \\          else
    \\            echo "::notice::zsh-lisp is not installed; skipping fmt/check/test."
    \\            echo "::notice::Install zsh-lisp on the runner to enable this workflow."
    \\            echo "available=false" >> "$GITHUB_OUTPUT"
    \\          fi
    \\
    \\      - name: Format check
    \\        if: steps.zsh_lisp.outputs.available == 'true'
    \\        run: |
    \\          zsh-lisp fmt main.zl > main.zl.fmt
    \\          diff -u main.zl main.zl.fmt
    \\          zsh-lisp fmt tests/basic.zl > tests/basic.zl.fmt
    \\          diff -u tests/basic.zl tests/basic.zl.fmt
    \\
    \\      - name: Lint
    \\        if: steps.zsh_lisp.outputs.available == 'true'
    \\        run: |
    \\          zsh-lisp check main.zl
    \\          zsh-lisp check tests/basic.zl
    \\
    \\      - name: Test
    \\        if: steps.zsh_lisp.outputs.available == 'true'
    \\        run: zsh-lisp test tests/basic.zl
    \\
;

const koans_readme = @embedFile("assets/koans/README.md");
const koans_01_basics = @embedFile("assets/koans/01_basics.zl");
const koans_02_collections = @embedFile("assets/koans/02_collections.zl");
const koans_03_shell = @embedFile("assets/koans/03_shell.zl");

fn runInit(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    _ = allocator;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    const path = switch (args_z.len) {
        2 => ".",
        3 => argSlice(args_z[2]),
        else => return usageError(),
    };

    var dir = openOrCreateDir(path) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer dir.close();

    initProject(dir) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };

    stdout.print("Initialized zsh-lisp project in {s}\n", .{path}) catch return 1;
    stdout.flush() catch return 1;
    return 0;
}

fn runKoans(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    _ = allocator;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    const path = switch (args_z.len) {
        2 => ".",
        3 => argSlice(args_z[2]),
        else => return usageError(),
    };

    var dir = openOrCreateDir(path) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    defer dir.close();

    initKoans(dir) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };

    stdout.print("Initialized zsh-lisp koans in {s}/koans\n", .{path}) catch return 1;
    stdout.flush() catch return 1;
    return 0;
}

fn runPlayground(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    var options: playground.Options = .{};

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, arg, "--host")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            options.host = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--port")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            options.port = std.fmt.parseInt(u16, argSlice(args_z[i]), 10) catch return usageError();
            i += 1;
            continue;
        }
        return usageError();
    }
    if (i != args_z.len) return usageError();

    playground.serve(allocator, options) catch |err| {
        writeReplError(stderr, err);
        return 1;
    };
    return 0;
}

fn openOrCreateDir(path: []const u8) !std.fs.Dir {
    const cwd = std.fs.cwd();
    return cwd.openDir(path, .{}) catch |err| switch (err) {
        error.FileNotFound => blk: {
            try cwd.makePath(path);
            break :blk try cwd.openDir(path, .{});
        },
        else => return err,
    };
}

fn initKoans(dir: std.fs.Dir) !void {
    try initKoansPreflight(dir);

    try dir.makePath("koans");
    var koans_dir = try dir.openDir("koans", .{ .no_follow = true });
    defer koans_dir.close();

    try writeFileExclusive(koans_dir, "README.md", koans_readme);
    try writeFileExclusive(koans_dir, "01_basics.zl", koans_01_basics);
    try writeFileExclusive(koans_dir, "02_collections.zl", koans_02_collections);
    try writeFileExclusive(koans_dir, "03_shell.zl", koans_03_shell);
}

fn initKoansPreflight(dir: std.fs.Dir) !void {
    try requirePathAbsent(dir, "koans");
}

fn initProject(dir: std.fs.Dir) !void {
    try initProjectPreflight(dir);

    try writeFileExclusive(dir, "README.md", init_readme);
    try writeFileExclusive(dir, ".gitignore", init_gitignore);
    try writeFileExclusive(dir, "main.zl", init_main);

    try dir.makePath(".github/workflows");
    var github_dir = try dir.openDir(".github", .{ .no_follow = true });
    defer github_dir.close();
    var workflows_dir = try github_dir.openDir("workflows", .{ .no_follow = true });
    defer workflows_dir.close();
    try writeFileExclusive(workflows_dir, "ci.yml", init_ci_yml);

    try dir.makePath("tests");
    var tests_dir = try dir.openDir("tests", .{ .no_follow = true });
    defer tests_dir.close();
    try writeFileExclusive(tests_dir, "basic.zl", init_tests_basic);
}

fn initProjectPreflight(dir: std.fs.Dir) !void {
    try requirePathAbsent(dir, "README.md");
    try requirePathAbsent(dir, "main.zl");
    try requirePathAbsent(dir, ".gitignore");

    const maybe_tests_dir = dir.openDir("tests", .{ .no_follow = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        error.NotDir => return error.InitTargetExists,
        error.SymLinkLoop => return error.InitTargetExists,
        else => return err,
    };
    if (maybe_tests_dir) |tests_dir| {
        var tests_dir_copy = tests_dir;
        defer tests_dir_copy.close();
        try requirePathAbsent(tests_dir_copy, "basic.zl");
    }

    const maybe_github_dir = dir.openDir(".github", .{ .no_follow = true }) catch |err| switch (err) {
        error.FileNotFound => null,
        error.NotDir => return error.InitTargetExists,
        error.SymLinkLoop => return error.InitTargetExists,
        else => return err,
    };
    if (maybe_github_dir) |github_dir| {
        var github_dir_copy = github_dir;
        defer github_dir_copy.close();

        const maybe_workflows_dir = github_dir_copy.openDir("workflows", .{ .no_follow = true }) catch |err| switch (err) {
            error.FileNotFound => null,
            error.NotDir => return error.InitTargetExists,
            error.SymLinkLoop => return error.InitTargetExists,
            else => return err,
        };
        if (maybe_workflows_dir) |workflows_dir| {
            var workflows_dir_copy = workflows_dir;
            defer workflows_dir_copy.close();
            try requirePathAbsent(workflows_dir_copy, "ci.yml");
        }
    }
}

fn requirePathAbsent(dir: std.fs.Dir, path: []const u8) !void {
    _ = dir.statFile(path) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    return error.InitTargetExists;
}

fn writeFileExclusive(dir: std.fs.Dir, path: []const u8, contents: []const u8) !void {
    var file = dir.createFile(path, .{ .exclusive = true }) catch |err| switch (err) {
        error.PathAlreadyExists => return error.InitTargetExists,
        else => return err,
    };
    defer file.close();
    try file.writeAll(contents);
}

fn testSnapshotFilePathAlloc(allocator: std.mem.Allocator, test_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(test_path) orelse ".";
    const base = std.fs.path.basename(test_path);
    const stem = if (std.mem.lastIndexOfScalar(u8, base, '.')) |idx| base[0..idx] else base;

    const filename = try std.fmt.allocPrint(allocator, "{s}.snap.zl", .{stem});
    defer allocator.free(filename);

    return try std.fs.path.join(allocator, &.{ dir, "__snapshots__", filename });
}

fn makeRunTestsForm(
    allocator: std.mem.Allocator,
    filter: ?[]const u8,
    snapshot_path: []const u8,
    update_snapshots: bool,
) !zsh_lisp.lisp.Value {
    var symbol_value: zsh_lisp.lisp.Value = .{ .symbol = try allocator.dupe(u8, "run-tests") };
    errdefer symbol_value.deinit(allocator);

    const has_filter = filter != null;
    const entry_count: usize = if (has_filter) 3 else 2;

    var key_snapshot: zsh_lisp.lisp.Value = .{ .keyword = try allocator.dupe(u8, "snapshot-file") };
    errdefer key_snapshot.deinit(allocator);
    var value_snapshot: zsh_lisp.lisp.Value = .{ .string = try allocator.dupe(u8, snapshot_path) };
    errdefer value_snapshot.deinit(allocator);

    var key_update: zsh_lisp.lisp.Value = .{ .keyword = try allocator.dupe(u8, "update-snapshots") };
    errdefer key_update.deinit(allocator);
    const value_update: zsh_lisp.lisp.Value = .{ .boolean = update_snapshots };

    var key_filter: zsh_lisp.lisp.Value = .nil;
    var value_filter: zsh_lisp.lisp.Value = .nil;
    if (filter) |filter_slice| {
        key_filter = .{ .keyword = try allocator.dupe(u8, "filter") };
        errdefer key_filter.deinit(allocator);
        value_filter = .{ .string = try allocator.dupe(u8, filter_slice) };
        errdefer value_filter.deinit(allocator);
    }

    const entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, entry_count);
    for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };
    var map_value: zsh_lisp.lisp.Value = .{ .map = entries };
    errdefer map_value.deinit(allocator);

    var entry_idx: usize = 0;
    entries[entry_idx] = .{ .key = key_snapshot, .value = value_snapshot };
    key_snapshot = .nil;
    value_snapshot = .nil;
    entry_idx += 1;

    entries[entry_idx] = .{ .key = key_update, .value = value_update };
    key_update = .nil;
    entry_idx += 1;

    if (has_filter) {
        entries[entry_idx] = .{ .key = key_filter, .value = value_filter };
        key_filter = .nil;
        value_filter = .nil;
        entry_idx += 1;
    }

    const items = try allocator.alloc(zsh_lisp.lisp.Value, 2);
    var i: usize = 0;
    errdefer {
        for (items[0..i]) |*item| item.deinit(allocator);
        allocator.free(items);
    }

    items[i] = symbol_value;
    i += 1;
    symbol_value = .nil;

    items[i] = map_value;
    i += 1;
    map_value = .nil;

    return .{ .list = items };
}

fn runProgram(
    allocator: std.mem.Allocator,
    source: []const u8,
    source_path: ?[]const u8,
    script_args: []const []const u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    options: RunProgramOptions,
) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    const prev_parse_cache_mode = zsh_lisp.lisp.setParseCacheBorrowTokens(true);
    defer _ = zsh_lisp.lisp.setParseCacheBorrowTokens(prev_parse_cache_mode);

    const env = try zsh_lisp.lisp.initCoreEnv(arena_allocator);
    defer env.teardown();

    const prev_stdout = zsh_lisp.lisp.setStdoutWriter(stdout);
    defer _ = zsh_lisp.lisp.setStdoutWriter(prev_stdout);
    const prev_stderr = zsh_lisp.lisp.setStderrWriter(stderr);
    defer _ = zsh_lisp.lisp.setStderrWriter(prev_stderr);

    if (source_path) |path| {
        try zsh_lisp.lisp.setLoadDirFromPath(arena_allocator, env, path);
    }

    if (script_args.len > 0) {
        var args_value: zsh_lisp.lisp.Value = .{
            .vector = try arena_allocator.alloc(zsh_lisp.lisp.Value, script_args.len),
        };
        errdefer args_value.deinit(arena_allocator);

        for (args_value.vector) |*item| item.* = .nil;
        for (script_args, 0..) |arg, idx| {
            args_value.vector[idx] = .{ .string = try arena_allocator.dupe(u8, arg) };
        }

        try env.setOwned("*args*", args_value);
        args_value = .nil;
    }

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    const prev_parse_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = source_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = null,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_parse_ctx);

    var cache_key: ?[]const u8 = source_path;
    if (source_path) |path| {
        if (std.fs.cwd().realpathAlloc(arena_allocator, path) catch null) |abs| cache_key = abs;
    }

    const stat = if (cache_key) |key| std.fs.cwd().statFile(key) catch null else null;
    const mtime: i64 = if (stat) |s| @intCast(s.mtime) else 0;
    const cache_meta: ?zsh_lisp.lisp.CacheMeta = if (stat != null) .{
        .source_len = @intCast(source.len),
        .source_mtime = mtime,
        .base_offset = @intCast(base_offset),
    } else null;

    if (options.eval_backend == .compiled) {
        var parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopyCompiled(arena_allocator, std.fs.cwd(), cache_key, parts.rest, cache_meta, null);

        const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
            .source_path = source_path,
            .source = source,
            .base_offset = base_offset,
            .source_map = &parsed.source_map,
        });
        defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

        var last = try evalTopLevelForms(arena_allocator, env, parsed.forms, parsed.compiled_forms, options);
        defer last.deinit(arena_allocator);

        if (std.meta.activeTag(last) == .nil) return;

        try zsh_lisp.lisp.writeValue(stdout, last);
        try stdout.writeByte('\n');
        try stdout.flush();
        return;
    }

    var parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopy(arena_allocator, std.fs.cwd(), cache_key, parts.rest, cache_meta, null);

    const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = source_path,
        .source = source,
        .base_offset = base_offset,
        .source_map = &parsed.source_map,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

    var last = try evalTopLevelForms(arena_allocator, env, parsed.forms, null, options);
    defer last.deinit(arena_allocator);

    if (std.meta.activeTag(last) == .nil) return;

    try zsh_lisp.lisp.writeValue(stdout, last);
    try stdout.writeByte('\n');
    try stdout.flush();
}

fn runCachedProgram(
    allocator: std.mem.Allocator,
    forms: []const zsh_lisp.lisp.Value,
    compiled_forms: ?[]const zsh_lisp.lisp.Lambda.CompiledExpr,
    source_map: *zsh_lisp.lisp.SourceMap,
    base_offset: usize,
    source_path: ?[]const u8,
    script_args: []const []const u8,
    stdout: *std.io.Writer,
    stderr: *std.io.Writer,
    options: RunProgramOptions,
) anyerror!void {
    const prev_parse_cache_mode = zsh_lisp.lisp.setParseCacheBorrowTokens(true);
    defer _ = zsh_lisp.lisp.setParseCacheBorrowTokens(prev_parse_cache_mode);

    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    const prev_stdout = zsh_lisp.lisp.setStdoutWriter(stdout);
    defer _ = zsh_lisp.lisp.setStdoutWriter(prev_stdout);
    const prev_stderr = zsh_lisp.lisp.setStderrWriter(stderr);
    defer _ = zsh_lisp.lisp.setStderrWriter(prev_stderr);

    if (source_path) |path| {
        try zsh_lisp.lisp.setLoadDirFromPath(allocator, env, path);
    }

    if (script_args.len > 0) {
        var args_value: zsh_lisp.lisp.Value = .{
            .vector = try allocator.alloc(zsh_lisp.lisp.Value, script_args.len),
        };
        errdefer args_value.deinit(allocator);

        for (args_value.vector) |*item| item.* = .nil;
        for (script_args, 0..) |arg, idx| {
            args_value.vector[idx] = .{ .string = try allocator.dupe(u8, arg) };
        }

        try env.setOwned("*args*", args_value);
        args_value = .nil;
    }

    const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
        .source_path = source_path,
        .source = null,
        .base_offset = base_offset,
        .source_map = source_map,
    });
    defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

    var last = try evalTopLevelForms(allocator, env, forms, compiled_forms, options);
    defer last.deinit(allocator);

    if (std.meta.activeTag(last) == .nil) return;

    try zsh_lisp.lisp.writeValue(stdout, last);
    try stdout.writeByte('\n');
    try stdout.flush();
}

const FormatSourceOptions = struct {
    drop_comments: bool = false,
};

fn formatSource(allocator: std.mem.Allocator, source: []const u8, stdout: anytype) anyerror!void {
    return formatSourceWithOptions(allocator, source, stdout, .{});
}

fn formatSourceWithOptions(allocator: std.mem.Allocator, source: []const u8, stdout: anytype, options: FormatSourceOptions) anyerror!void {
    const parts = shebang.splitShebang(source);

    const parsed = try zsh_lisp.lisp.readAllForFmt(allocator, parts.rest);
    defer {
        for (parsed.items) |*item| {
            switch (item.*) {
                .comment => {},
                .form => |*form| form.deinit(allocator),
            }
        }
        allocator.free(parsed.items);
    }

    if (parsed.saw_comment_in_form and !options.drop_comments) return error.CommentsNotSupported;

    if (parts.line) |line| {
        try stdout.writeAll(line);
        if (line.len == 0 or line[line.len - 1] != '\n') {
            try stdout.writeByte('\n');
        }
    }

    for (parsed.items) |item| {
        switch (item) {
            .comment => |comment| {
                if (options.drop_comments) continue;
                try stdout.writeAll(comment);
                try stdout.writeByte('\n');
            },
            .form => |form| {
                try zsh_lisp.lisp.writeValue(stdout, form);
                try stdout.writeByte('\n');
            },
        }
    }
}

fn flushIfPossible(writer: anytype) anyerror!void {
    const T = @TypeOf(writer);
    switch (@typeInfo(T)) {
        .pointer => |ptr| {
            if (@hasDecl(ptr.child, "flush")) try writer.flush();
        },
        else => {
            if (@hasDecl(T, "flush")) try writer.flush();
        },
    }
}

fn mapKeywordValue(value: zsh_lisp.lisp.Value, key: []const u8) ?zsh_lisp.lisp.Value {
    const map_entries = switch (value) {
        .map => |entries| entries,
        else => return null,
    };

    for (map_entries) |entry| {
        const kw = switch (entry.key) {
            .keyword => |name| name,
            else => continue,
        };
        if (std.mem.eql(u8, kw, key)) return entry.value;
    }
    return null;
}

fn mapKeywordInt(value: zsh_lisp.lisp.Value, key: []const u8) ?i64 {
    const found = mapKeywordValue(value, key) orelse return null;
    return switch (found) {
        .integer => |v| v,
        else => null,
    };
}

fn writeIndentedLines(stderr: *std.io.Writer, prefix: []const u8, message: []const u8) void {
    var start: usize = 0;
    while (start < message.len) {
        const end = std.mem.indexOfScalarPos(u8, message, start, '\n') orelse message.len;
        stderr.writeAll(prefix) catch {};
        stderr.writeAll(message[start..end]) catch {};
        stderr.writeByte('\n') catch {};
        if (end >= message.len) break;
        start = end + 1;
    }
}

fn writeTestFailures(stderr: *std.io.Writer, summary: zsh_lisp.lisp.Value) void {
    const failures = switch (mapKeywordValue(summary, "failures") orelse return) {
        .vector => |items| items,
        else => return,
    };

    for (failures) |failure| {
        const name = if (mapKeywordValue(failure, "name")) |val|
            switch (val) {
                .symbol => |sym| sym,
                .string => |s| s,
                else => "<unknown>",
            }
        else
            "<unknown>";
        const err_name = if (mapKeywordValue(failure, "error")) |val|
            switch (val) {
                .string => |s| s,
                .symbol => |sym| sym,
                else => "<unknown>",
            }
        else
            "<unknown>";

        stderr.print("FAIL {s}: {s}\n", .{ name, err_name }) catch {};

        if (mapKeywordValue(failure, "message")) |val| {
            const message = switch (val) {
                .string => |s| s,
                else => null,
            };
            if (message) |msg| writeIndentedLines(stderr, "  ", msg);
        }
    }
}

const JsonTestFailure = struct {
    name: []const u8,
    @"error": []const u8,
};

const TestResult = struct {
    name: []const u8,
    @"error": ?[]const u8,
};

fn allocJsonTestFailures(allocator: std.mem.Allocator, summary: zsh_lisp.lisp.Value) ![]JsonTestFailure {
    const failures_value = mapKeywordValue(summary, "failures") orelse return allocator.alloc(JsonTestFailure, 0);
    const failures = switch (failures_value) {
        .vector => |items| items,
        else => return error.ExpectedVector,
    };

    const out = try allocator.alloc(JsonTestFailure, failures.len);
    for (failures, 0..) |failure, idx| {
        const name = if (mapKeywordValue(failure, "name")) |val|
            switch (val) {
                .symbol => |sym| sym,
                .string => |s| s,
                else => "<unknown>",
            }
        else
            "<unknown>";

        const err_name = if (mapKeywordValue(failure, "error")) |val|
            switch (val) {
                .string => |s| s,
                .symbol => |sym| sym,
                else => "<unknown>",
            }
        else
            "<unknown>";

        out[idx] = .{ .name = name, .@"error" = err_name };
    }
    return out;
}

fn allocTestResults(allocator: std.mem.Allocator, summary: zsh_lisp.lisp.Value) ![]TestResult {
    const results_value = mapKeywordValue(summary, "results") orelse return allocator.alloc(TestResult, 0);
    const results = switch (results_value) {
        .vector => |items| items,
        else => return error.ExpectedVector,
    };

    const out = try allocator.alloc(TestResult, results.len);
    for (results, 0..) |result, idx| {
        const name = if (mapKeywordValue(result, "name")) |val|
            switch (val) {
                .symbol => |sym| sym,
                .string => |s| s,
                else => "<unknown>",
            }
        else
            "<unknown>";

        const err_name: ?[]const u8 = if (mapKeywordValue(result, "error")) |val|
            switch (val) {
                .string => |s| s,
                .symbol => |sym| sym,
                .nil => null,
                else => null,
            }
        else
            null;

        out[idx] = .{ .name = name, .@"error" = err_name };
    }
    return out;
}

fn writeXmlEscaped(writer: *std.io.Writer, text: []const u8) !void {
    for (text) |ch| {
        if (ch < 0x20 and ch != '\n' and ch != '\r' and ch != '\t') {
            try writer.writeByte('?');
            continue;
        }
        switch (ch) {
            '&' => try writer.writeAll("&amp;"),
            '<' => try writer.writeAll("&lt;"),
            '>' => try writer.writeAll("&gt;"),
            '"' => try writer.writeAll("&quot;"),
            '\'' => try writer.writeAll("&apos;"),
            else => try writer.writeByte(ch),
        }
    }
}

fn writeJUnitXml(
    stdout: *std.io.Writer,
    suite_name: []const u8,
    total: i64,
    failed: i64,
    results: []const TestResult,
) !void {
    try stdout.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try stdout.print("<testsuites tests=\"{d}\" failures=\"{d}\" errors=\"0\">\n", .{ total, failed });
    try stdout.writeAll("  <testsuite name=\"");
    try writeXmlEscaped(stdout, suite_name);
    try stdout.print("\" tests=\"{d}\" failures=\"{d}\" errors=\"0\">\n", .{ total, failed });

    for (results) |result| {
        try stdout.writeAll("    <testcase name=\"");
        try writeXmlEscaped(stdout, result.name);
        if (result.@"error") |err_name| {
            try stdout.writeAll("\">\n      <failure message=\"");
            try writeXmlEscaped(stdout, err_name);
            try stdout.writeAll("\" type=\"");
            try writeXmlEscaped(stdout, err_name);
            try stdout.writeAll("\"/>\n    </testcase>\n");
        } else {
            try stdout.writeAll("\"/>\n");
        }
    }

    try stdout.writeAll("  </testsuite>\n</testsuites>\n");
}

fn replReadNeedsMoreInput(err: anytype, reader_index: usize, input: []const u8) bool {
    return switch (err) {
        error.UnterminatedDelimited,
        error.UnterminatedString,
        error.UnexpectedEof,
        => true,
        error.MapMissingValue => reader_index >= input.len,
        else => false,
    };
}

fn replResetBuffer(buffer: *std.array_list.Managed(u8), consumed: *usize) void {
    buffer.items = buffer.items[0..0];
    consumed.* = 0;
}

fn replCompactBuffer(buffer: *std.array_list.Managed(u8), consumed: *usize) void {
    if (consumed.* == 0) return;
    if (consumed.* >= buffer.items.len) {
        replResetBuffer(buffer, consumed);
        return;
    }

    const remaining = buffer.items.len - consumed.*;
    if (consumed.* < 4096 and consumed.* < buffer.items.len / 2) return;

    std.mem.copyForwards(u8, buffer.items[0..remaining], buffer.items[consumed.*..]);
    buffer.items = buffer.items[0..remaining];
    consumed.* = 0;
}

fn replInitInspectBindings(env: *zsh_lisp.lisp.Env) !void {
    const names = [_][]const u8{ "*1*", "*2*", "*3*", "*e*" };
    for (names) |name| {
        try env.setOwned(name, .nil);
    }
}

fn replRememberValue(allocator: std.mem.Allocator, env: *zsh_lisp.lisp.Env, value: zsh_lisp.lisp.Value) void {
    var v1 = value;
    const old1 = env.replaceOwned("*1*", v1) catch {
        v1.deinit(allocator);
        return;
    };

    var v2 = old1;
    const old2 = env.replaceOwned("*2*", v2) catch {
        v2.deinit(allocator);
        return;
    };

    var v3 = old2;
    const old3 = env.replaceOwned("*3*", v3) catch {
        v3.deinit(allocator);
        return;
    };

    var dropped = old3;
    dropped.deinit(allocator);
}

fn replErrorMessageOwned(allocator: std.mem.Allocator, err: anytype) ![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    const writer = out.writer();
    zsh_lisp.lisp.writeError(writer, err) catch try writer.print("Error: {s}\n", .{@errorName(err)});

    return out.toOwnedSlice();
}

fn replErrorTraceValueOwned(
    allocator: std.mem.Allocator,
    trace: *zsh_lisp.lisp.CapturedTrace,
) !zsh_lisp.lisp.Value {
    const frames_out = try allocator.alloc(zsh_lisp.lisp.Value, trace.frames.len);
    errdefer {
        for (frames_out) |*frame| frame.deinit(allocator);
        allocator.free(frames_out);
    }
    for (frames_out) |*item| item.* = .nil;

    for (trace.frames, 0..) |*frame, i| {
        const entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, 4);
        errdefer {
            for (entries) |*entry| {
                entry.key.deinit(allocator);
                entry.value.deinit(allocator);
            }
            allocator.free(entries);
        }
        for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };

        entries[0].key = .{ .keyword = try allocator.dupe(u8, "label") };
        entries[0].value = .{ .string = frame.label };
        frame.label = frame.label[0..0];

        entries[1].key = .{ .keyword = try allocator.dupe(u8, "path") };
        if (frame.path) |path| {
            entries[1].value = .{ .string = path };
            frame.path = null;
        } else {
            entries[1].value = .nil;
        }

        entries[2].key = .{ .keyword = try allocator.dupe(u8, "line") };
        entries[2].value = if (frame.line) |line| .{ .integer = @intCast(line) } else .nil;

        entries[3].key = .{ .keyword = try allocator.dupe(u8, "column") };
        entries[3].value = if (frame.column) |column| .{ .integer = @intCast(column) } else .nil;

        frames_out[i] = .{ .map = entries };
    }

    return .{ .vector = frames_out };
}

fn replErrorValueOwned(
    allocator: std.mem.Allocator,
    err_name: []const u8,
    message: []u8,
    trace: ?*zsh_lisp.lisp.CapturedTrace,
) !zsh_lisp.lisp.Value {
    var owned_message: ?[]u8 = message;
    errdefer if (owned_message) |buf| allocator.free(buf);

    const include_trace_truncated = if (trace) |t| t.truncated else false;
    const entry_count: usize = if (include_trace_truncated) 4 else 3;

    var entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, entry_count);
    errdefer {
        for (entries) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }
    for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };

    entries[0].key = .{ .keyword = try allocator.dupe(u8, "error") };
    entries[0].value = .{ .string = try allocator.dupe(u8, err_name) };
    entries[1].key = .{ .keyword = try allocator.dupe(u8, "message") };
    entries[1].value = .{ .string = owned_message.? };
    owned_message = null;

    entries[2].key = .{ .keyword = try allocator.dupe(u8, "trace") };
    entries[2].value = .{ .vector = try allocator.alloc(zsh_lisp.lisp.Value, 0) };
    if (trace) |t| {
        if (replErrorTraceValueOwned(allocator, t)) |trace_value| {
            entries[2].value.deinit(allocator);
            entries[2].value = trace_value;
        } else |_| {}
    }

    if (include_trace_truncated) {
        entries[3].key = .{ .keyword = try allocator.dupe(u8, "trace-truncated") };
        entries[3].value = .{ .boolean = true };
    }

    return .{ .map = entries };
}

fn replRememberError(allocator: std.mem.Allocator, env: *zsh_lisp.lisp.Env, stderr: *std.io.Writer, err: anytype) void {
    const err_name = @errorName(err);

    var captured_trace: ?zsh_lisp.lisp.CapturedTrace = zsh_lisp.lisp.captureLastTraceAlloc(allocator) catch null;
    defer if (captured_trace) |*trace| trace.deinit(allocator);

    const message = replErrorMessageOwned(allocator, err) catch {
        stderr.print("Error: {s}\n", .{err_name}) catch {};
        stderr.flush() catch {};
        return;
    };

    stderr.writeAll(message) catch {};
    stderr.flush() catch {};

    const err_value = replErrorValueOwned(allocator, err_name, message, if (captured_trace) |*trace| trace else null) catch return;
    const old = env.replaceOwned("*e*", err_value) catch {
        var tmp = err_value;
        tmp.deinit(allocator);
        return;
    };

    var dropped = old;
    dropped.deinit(allocator);
}

const ReplLine = union(enum) {
    eof,
    interrupt,
    line: []u8,
};

const TerminalRawMode = struct {
    fd: std.posix.fd_t,
    original: std.posix.termios,
    raw_input: std.posix.termios,
    raw_exec: std.posix.termios,

    pub fn enable(fd: std.posix.fd_t) !TerminalRawMode {
        if (builtin.os.tag == .windows or builtin.os.tag == .wasi) return error.NotATerminal;

        const original = try std.posix.tcgetattr(fd);
        var raw_input = original;

        raw_input.iflag.BRKINT = false;
        raw_input.iflag.ICRNL = false;
        raw_input.iflag.INPCK = false;
        raw_input.iflag.ISTRIP = false;
        raw_input.iflag.IXON = false;
        raw_input.oflag.OPOST = false;
        raw_input.cflag.CSIZE = .CS8;
        raw_input.cflag.CREAD = true;
        raw_input.lflag.ECHO = false;
        raw_input.lflag.ICANON = false;
        raw_input.lflag.IEXTEN = false;
        raw_input.lflag.ISIG = false;
        raw_input.cc[@intFromEnum(std.posix.V.MIN)] = 1;
        raw_input.cc[@intFromEnum(std.posix.V.TIME)] = 0;

        var raw_exec = raw_input;
        raw_exec.lflag.ISIG = true;

        try std.posix.tcsetattr(fd, .NOW, raw_input);

        return .{
            .fd = fd,
            .original = original,
            .raw_input = raw_input,
            .raw_exec = raw_exec,
        };
    }

    pub fn enterInputMode(self: *TerminalRawMode) void {
        if (builtin.os.tag == .windows or builtin.os.tag == .wasi) return;
        std.posix.tcsetattr(self.fd, .NOW, self.raw_input) catch {};
    }

    pub fn enterExecMode(self: *TerminalRawMode) void {
        if (builtin.os.tag == .windows or builtin.os.tag == .wasi) return;
        std.posix.tcsetattr(self.fd, .NOW, self.raw_exec) catch {};
    }

    pub fn disable(self: TerminalRawMode) void {
        if (builtin.os.tag == .windows or builtin.os.tag == .wasi) return;
        std.posix.tcsetattr(self.fd, .NOW, self.original) catch {};
    }
};

fn sigintHandler(_: i32) callconv(.c) void {}

const History = struct {
    allocator: std.mem.Allocator,
    entries: std.array_list.Managed([]u8),
    file: ?std.fs.File,
    path: ?[]u8,
    max_entries: usize,

    pub fn initDisabled(allocator: std.mem.Allocator) History {
        return .{
            .allocator = allocator,
            .entries = std.array_list.Managed([]u8).init(allocator),
            .file = null,
            .path = null,
            .max_entries = 0,
        };
    }

    pub fn init(allocator: std.mem.Allocator) History {
        const max_entries = 1000;
        var history: History = .{
            .allocator = allocator,
            .entries = std.array_list.Managed([]u8).init(allocator),
            .file = null,
            .path = null,
            .max_entries = max_entries,
        };

        const path = defaultHistoryPathAlloc(allocator) catch return history;
        if (path == null) return history;
        history.path = path;

        history.loadExisting();
        history.openAppend();

        return history;
    }

    pub fn initWithPath(allocator: std.mem.Allocator, path: []const u8) !History {
        var history: History = .{
            .allocator = allocator,
            .entries = std.array_list.Managed([]u8).init(allocator),
            .file = null,
            .path = try allocator.dupe(u8, path),
            .max_entries = 1000,
        };
        history.loadExisting();
        history.openAppend();
        return history;
    }

    pub fn deinit(self: *History) void {
        if (self.file) |file| file.close();
        for (self.entries.items) |entry| self.allocator.free(entry);
        self.entries.deinit();
        if (self.path) |path| self.allocator.free(path);
    }

    pub fn isEnabled(self: *const History) bool {
        return self.path != null;
    }

    pub fn len(self: *const History) usize {
        return self.entries.items.len;
    }

    pub fn get(self: *const History, idx: usize) ?[]const u8 {
        if (idx >= self.entries.items.len) return null;
        return self.entries.items[idx];
    }

    pub fn add(self: *History, entry: []const u8) !void {
        if (!self.isEnabled()) return;

        const trimmed = std.mem.trim(u8, entry, " \t\r\n");
        if (trimmed.len == 0) return;
        if (self.entries.items.len > 0 and std.mem.eql(u8, self.entries.items[self.entries.items.len - 1], trimmed)) return;

        const owned = try self.allocator.dupe(u8, trimmed);
        errdefer self.allocator.free(owned);

        try self.entries.append(owned);
        self.trimToMaxEntries();

        if (self.file) |file| {
            var buf: [4096]u8 = undefined;
            var file_writer = file.writerStreaming(&buf);
            const writer = &file_writer.interface;
            std.json.Stringify.value(trimmed, .{}, writer) catch return;
            writer.writeByte('\n') catch return;
            writer.flush() catch return;
        }
    }

    pub fn print(self: *const History, stdout: anytype, max_items: usize) !void {
        if (self.entries.items.len == 0) return;
        const start: usize = if (self.entries.items.len > max_items) self.entries.items.len - max_items else 0;
        for (self.entries.items[start..], start..) |entry, idx| {
            try stdout.print("{d} ", .{idx + 1});
            try std.json.Stringify.value(entry, .{}, stdout);
            try stdout.writeByte('\n');
        }
        try flushIfPossible(stdout);
    }

    pub fn resolveBang(self: *const History, cmd: []const u8) ?[]const u8 {
        if (!std.mem.startsWith(u8, cmd, ":!")) return null;
        if (self.entries.items.len == 0) return null;

        const rest = std.mem.trimLeft(u8, cmd[2..], " \t");
        if (rest.len == 0 or std.mem.eql(u8, rest, "!")) return self.entries.items[self.entries.items.len - 1];

        const n = std.fmt.parseInt(i64, rest, 10) catch return null;
        if (n == 0) return null;

        if (n > 0) {
            const idx: usize = @intCast(n - 1);
            return self.get(idx);
        }

        const abs: usize = @intCast(-n);
        if (abs == 0 or abs > self.entries.items.len) return null;
        return self.entries.items[self.entries.items.len - abs];
    }

    fn trimToMaxEntries(self: *History) void {
        while (self.entries.items.len > self.max_entries) {
            const oldest = self.entries.orderedRemove(0);
            self.allocator.free(oldest);
        }
    }

    fn loadExisting(self: *History) void {
        const path = self.path orelse return;
        var file = std.fs.cwd().openFile(path, .{}) catch return;
        defer file.close();

        const max_line = 4 * 1024 * 1024;
        var reader = file.deprecatedReader();
        while (true) {
            const maybe_line = reader.readUntilDelimiterOrEofAlloc(self.allocator, '\n', max_line) catch break;
            const line = maybe_line orelse break;
            defer self.allocator.free(line);

            const trimmed = std.mem.trim(u8, line, " \t\r\n");
            if (trimmed.len == 0) continue;

            const parsed = std.json.parseFromSlice([]const u8, self.allocator, trimmed, .{}) catch continue;
            defer parsed.deinit();

            const owned = self.allocator.dupe(u8, parsed.value) catch break;
            self.entries.append(owned) catch {
                self.allocator.free(owned);
                break;
            };
            self.trimToMaxEntries();
        }
    }

    fn openAppend(self: *History) void {
        const path = self.path orelse return;
        const parent = std.fs.path.dirname(path) orelse return;
        std.fs.cwd().makePath(parent) catch {};

        var file = std.fs.cwd().createFile(path, .{ .truncate = false }) catch return;
        file.seekFromEnd(0) catch {};
        self.file = file;
    }
};

fn resetHistoryNavigation(allocator: std.mem.Allocator, saved_line: *?[]u8, hist_idx: *?usize) void {
    if (saved_line.*) |s| allocator.free(s);
    saved_line.* = null;
    hist_idx.* = null;
}

fn defaultHistoryPathAlloc(allocator: std.mem.Allocator) !?[]u8 {
    const from_env = std.process.getEnvVarOwned(allocator, "ZSH_LISP_HISTORY") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => null,
    };
    if (from_env) |path| {
        if (path.len == 0) {
            allocator.free(path);
            return null;
        }
        return path;
    }

    const xdg_state = std.process.getEnvVarOwned(allocator, "XDG_STATE_HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => null,
    };
    if (xdg_state) |base| {
        defer allocator.free(base);
        return try std.fs.path.join(allocator, &.{ base, "zsh-lisp", "history" });
    }

    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => null,
        else => null,
    };
    if (home) |base| {
        defer allocator.free(base);
        return try std.fs.path.join(allocator, &.{ base, ".zsh-lisp_history" });
    }

    return null;
}

fn redrawInputLine(stdout: anytype, prompt: []const u8, line: []const u8) !void {
    try stdout.writeAll("\r\x1b[2K");
    try stdout.writeAll(prompt);
    try stdout.writeAll(line);
    try stdout.flush();
}

fn utf8LastCodepointStart(bytes: []const u8) usize {
    if (bytes.len == 0) return 0;
    var idx: usize = bytes.len - 1;
    while (idx > 0 and (bytes[idx] & 0b1100_0000) == 0b1000_0000) {
        idx -= 1;
    }
    return idx;
}

fn readLineInteractive(
    allocator: std.mem.Allocator,
    stdin_fd: std.posix.fd_t,
    stdout: anytype,
    prompt: []const u8,
    history: *const History,
) !ReplLine {
    try stdout.writeAll(prompt);
    try stdout.flush();

    var line = std.array_list.Managed(u8).init(allocator);
    errdefer line.deinit();

    var saved_line: ?[]u8 = null;
    defer if (saved_line) |s| allocator.free(s);
    var hist_idx: ?usize = null;

    const EscapeState = enum { none, esc, csi, ss3 };
    var esc_state: EscapeState = .none;

    var buf: [64]u8 = undefined;
    while (true) {
        const n = std.posix.read(stdin_fd, buf[0..]) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        if (n == 0) {
            if (line.items.len == 0) return .eof;
            break;
        }

        for (buf[0..n]) |b| {
            if (esc_state != .none) {
                switch (esc_state) {
                    .esc => {
                        esc_state = switch (b) {
                            '[' => .csi,
                            'O' => .ss3,
                            else => .none,
                        };
                    },
                    .csi, .ss3 => {
                        esc_state = .none;
                        switch (b) {
                            'A' => { // up
                                if (history.len() == 0) continue;
                                if (hist_idx == null) {
                                    saved_line = try allocator.dupe(u8, line.items);
                                    hist_idx = history.len() - 1;
                                } else if (hist_idx.? > 0) {
                                    hist_idx.? -= 1;
                                }

                                line.items = line.items[0..0];
                                try line.appendSlice(history.get(hist_idx.?).?);
                                try redrawInputLine(stdout, prompt, line.items);
                            },
                            'B' => { // down
                                if (hist_idx == null) continue;
                                if (hist_idx.? + 1 >= history.len()) {
                                    const restore = saved_line orelse "";
                                    line.items = line.items[0..0];
                                    try line.appendSlice(restore);
                                    resetHistoryNavigation(allocator, &saved_line, &hist_idx);
                                } else {
                                    hist_idx.? += 1;
                                    line.items = line.items[0..0];
                                    try line.appendSlice(history.get(hist_idx.?).?);
                                }
                                try redrawInputLine(stdout, prompt, line.items);
                            },
                            else => {},
                        }
                    },
                    .none => unreachable,
                }
                continue;
            }

            switch (b) {
                0x1b => esc_state = .esc,
                '\n', '\r' => {
                    try stdout.writeByte('\n');
                    try stdout.flush();
                    return .{ .line = try line.toOwnedSlice() };
                },
                0x03 => { // Ctrl-C
                    try stdout.writeAll("\r\x1b[2K^C\n");
                    try stdout.flush();
                    return .interrupt;
                },
                0x04 => { // Ctrl-D
                    if (line.items.len == 0) return .eof;
                },
                0x7f, 0x08 => { // backspace
                    resetHistoryNavigation(allocator, &saved_line, &hist_idx);

                    if (line.items.len == 0) continue;
                    const start = utf8LastCodepointStart(line.items);
                    line.items = line.items[0..start];
                    try redrawInputLine(stdout, prompt, line.items);
                },
                else => {
                    resetHistoryNavigation(allocator, &saved_line, &hist_idx);

                    if (b < 0x20) continue;
                    try line.append(b);
                    try stdout.writeByte(b);
                    try stdout.flush();
                },
            }
        }
    }

    try stdout.writeByte('\n');
    try stdout.flush();
    return .{ .line = try line.toOwnedSlice() };
}

const InteractiveMode = enum { repl, shell };

const ShellExecConfig = struct {
    shell_backend_kind: ShellBackendKind = .zsh,
    shell_bin: ?[]const u8 = null,
    shell_rc: bool = false,
};

fn runRepl(allocator: std.mem.Allocator) u8 {
    return runInteractive(allocator, .repl, .{});
}

fn runShell(allocator: std.mem.Allocator, args_z: []const [:0]u8) u8 {
    var exec_config: ShellExecConfig = .{};

    var i: usize = 2;
    while (i < args_z.len) {
        const arg = argSlice(args_z[i]);
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            writeHelp(std.fs.File.stdout()) catch {};
            return 0;
        }
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }
        if (std.mem.eql(u8, arg, "--shell-backend")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            exec_config.shell_backend_kind = shellBackendKindFromCliArg(argSlice(args_z[i])) orelse return usageError();
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--shell-bin")) {
            i += 1;
            if (i >= args_z.len) return usageError();
            exec_config.shell_bin = argSlice(args_z[i]);
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--shell-rc")) {
            exec_config.shell_rc = true;
            i += 1;
            continue;
        }
        return usageError();
    }

    if (i != args_z.len) return usageError();
    return runInteractive(allocator, .shell, exec_config);
}

const ShellEnvDeltaEntry = struct {
    key: []const u8,
    value: ?[]const u8,
};

fn shellShouldPersistEnvKey(key: []const u8) bool {
    if (std.mem.eql(u8, key, "SHLVL")) return false;
    if (std.mem.eql(u8, key, "_")) return false;
    if (std.mem.eql(u8, key, "PWD")) return false;
    return true;
}

fn shellComputeEnvDeltaAlloc(
    scratch_allocator: std.mem.Allocator,
    result_allocator: std.mem.Allocator,
    base_env: *const std.process.EnvMap,
    env_output: []const u8,
) ![]ShellEnvDeltaEntry {
    var current_env = std.process.EnvMap.init(scratch_allocator);
    defer current_env.deinit();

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

    var delta = std.array_list.Managed(ShellEnvDeltaEntry).init(result_allocator);
    defer delta.deinit();
    errdefer {
        for (delta.items) |entry| {
            result_allocator.free(@constCast(entry.key));
            if (entry.value) |value| result_allocator.free(@constCast(value));
        }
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
        const value_copy = try result_allocator.dupe(u8, value);
        try delta.append(.{ .key = key_copy, .value = value_copy });
    }

    var base_it = base_env.iterator();
    while (base_it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!shellShouldPersistEnvKey(key)) continue;
        if (current_env.get(key) != null) continue;

        const key_copy = try result_allocator.dupe(u8, key);
        try delta.append(.{ .key = key_copy, .value = null });
    }

    return try delta.toOwnedSlice();
}

fn shellEnvDeltaDeinit(allocator: std.mem.Allocator, delta: []ShellEnvDeltaEntry) void {
    for (delta) |entry| {
        allocator.free(@constCast(entry.key));
        if (entry.value) |value| allocator.free(@constCast(value));
    }
    allocator.free(delta);
}

const ShellModeState = struct {
    cwd: ?[]u8,
    tmp_dir: []u8,
    pwd_file_name: []u8,
    pwd_file_path: []u8,
    env_file_name: []u8,
    env_file_path: []u8,
    base_env: std.process.EnvMap,
    env_arena: std.heap.ArenaAllocator,
    env_delta: []ShellEnvDeltaEntry,

    fn init(allocator: std.mem.Allocator) !ShellModeState {
        const cwd = std.fs.cwd().realpathAlloc(allocator, ".") catch null;
        errdefer if (cwd) |p| allocator.free(p);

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

        const pwd_file_name = try std.fmt.allocPrint(allocator, "zsh-lisp-shell-pwd-{s}.txt", .{nonce_hex[0..]});
        errdefer allocator.free(pwd_file_name);

        const env_file_name = try std.fmt.allocPrint(allocator, "zsh-lisp-shell-env-{s}.txt", .{nonce_hex[0..]});
        errdefer allocator.free(env_file_name);

        const pwd_file_path = try std.fs.path.join(allocator, &.{ tmp_dir, pwd_file_name });
        errdefer allocator.free(pwd_file_path);

        const env_file_path = try std.fs.path.join(allocator, &.{ tmp_dir, env_file_name });
        errdefer allocator.free(env_file_path);

        const capture_flags: std.fs.File.CreateFlags = .{
            .truncate = true,
            .exclusive = true,
            .mode = if (builtin.os.tag == .windows) 0 else 0o600,
        };
        {
            var file = try std.fs.createFileAbsolute(pwd_file_path, capture_flags);
            file.close();
        }

        {
            var file = try std.fs.createFileAbsolute(env_file_path, capture_flags);
            file.close();
        }

        const base_env = try std.process.getEnvMap(allocator);
        errdefer base_env.deinit();

        var env_arena = std.heap.ArenaAllocator.init(allocator);
        errdefer env_arena.deinit();

        return .{
            .cwd = cwd,
            .tmp_dir = tmp_dir,
            .pwd_file_name = pwd_file_name,
            .pwd_file_path = pwd_file_path,
            .env_file_name = env_file_name,
            .env_file_path = env_file_path,
            .base_env = base_env,
            .env_arena = env_arena,
            .env_delta = &[_]ShellEnvDeltaEntry{},
        };
    }

    fn deinit(self: *ShellModeState, allocator: std.mem.Allocator) void {
        if (std.fs.openDirAbsolute(self.tmp_dir, .{}) catch null) |dir| {
            var tmp = dir;
            defer tmp.close();
            tmp.deleteFile(self.pwd_file_name) catch {};
            tmp.deleteFile(self.env_file_name) catch {};
        }

        self.env_arena.deinit();
        self.base_env.deinit();

        if (self.cwd) |cwd| allocator.free(cwd);
        allocator.free(self.tmp_dir);
        allocator.free(self.pwd_file_name);
        allocator.free(self.pwd_file_path);
        allocator.free(self.env_file_name);
        allocator.free(self.env_file_path);
    }

    fn clearPwdFile(self: *ShellModeState) void {
        const flags: std.fs.File.CreateFlags = .{ .truncate = true, .mode = if (builtin.os.tag == .windows) 0 else 0o600 };
        var file = std.fs.createFileAbsolute(self.pwd_file_path, flags) catch return;
        file.close();
    }

    fn clearEnvFile(self: *ShellModeState) void {
        const flags: std.fs.File.CreateFlags = .{ .truncate = true, .mode = if (builtin.os.tag == .windows) 0 else 0o600 };
        var file = std.fs.createFileAbsolute(self.env_file_path, flags) catch return;
        file.close();
    }

    fn updateCwdFromPwdFile(self: *ShellModeState, allocator: std.mem.Allocator) void {
        var file = std.fs.openFileAbsolute(self.pwd_file_path, .{}) catch return;
        defer file.close();

        const bytes = file.readToEndAlloc(allocator, 64 * 1024) catch return;
        defer allocator.free(bytes);

        const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
        if (trimmed.len == 0) return;
        if (self.cwd) |old| {
            if (std.mem.eql(u8, old, trimmed)) return;
        }

        const new_cwd = allocator.dupe(u8, trimmed) catch return;
        if (self.cwd) |old| allocator.free(old);
        self.cwd = new_cwd;
    }

    fn updateEnvFromEnvFile(self: *ShellModeState, allocator: std.mem.Allocator) void {
        var file = std.fs.openFileAbsolute(self.env_file_path, .{}) catch return;
        defer file.close();

        const bytes = file.readToEndAlloc(allocator, 64 * 1024 * 1024) catch return;
        defer allocator.free(bytes);

        const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
        if (trimmed.len == 0) return;

        var new_arena = std.heap.ArenaAllocator.init(allocator);
        const new_alloc = new_arena.allocator();

        const delta = shellComputeEnvDeltaAlloc(allocator, new_alloc, &self.base_env, trimmed) catch {
            new_arena.deinit();
            return;
        };

        self.env_arena.deinit();
        self.env_arena = new_arena;
        self.env_delta = delta;
    }
};

fn getTempDirPathAlloc(allocator: std.mem.Allocator) ![]u8 {
    if (std.process.getEnvVarOwned(allocator, "TMPDIR") catch null) |tmpdir| return tmpdir;
    if (builtin.os.tag == .windows) {
        if (std.process.getEnvVarOwned(allocator, "TEMP") catch null) |tmpdir| return tmpdir;
        if (std.process.getEnvVarOwned(allocator, "TMP") catch null) |tmpdir| return tmpdir;
        return try allocator.dupe(u8, ".");
    }
    return try allocator.dupe(u8, "/tmp");
}

fn runInteractive(allocator: std.mem.Allocator, mode: InteractiveMode, shell_exec: ShellExecConfig) u8 {
    const env = zsh_lisp.lisp.initCoreEnv(allocator) catch return 1;
    defer env.teardown();

    replInitInspectBindings(env) catch return 1;

    const stdin = std.fs.File.stdin();
    const is_tty = stdin.isTty();

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    const prev_stdout = zsh_lisp.lisp.setStdoutWriter(stdout);
    defer _ = zsh_lisp.lisp.setStdoutWriter(prev_stdout);
    const prev_stderr = zsh_lisp.lisp.setStderrWriter(stderr);
    defer _ = zsh_lisp.lisp.setStderrWriter(prev_stderr);

    var raw_mode: ?TerminalRawMode = null;
    if (is_tty) raw_mode = TerminalRawMode.enable(stdin.handle) catch null;
    defer if (raw_mode) |term_mode| term_mode.disable();

    if (builtin.os.tag != .windows) {
        var old_sigint: ?std.posix.Sigaction = null;
        if (raw_mode != null) {
            const sigint: u8 = @intCast(std.posix.SIG.INT);
            var act: std.posix.Sigaction = .{
                .handler = .{ .handler = sigintHandler },
                .mask = std.posix.sigemptyset(),
                .flags = 0,
            };
            var old: std.posix.Sigaction = undefined;
            std.posix.sigaction(sigint, &act, &old);
            old_sigint = old;
        }
        defer if (old_sigint) |old| {
            const sigint: u8 = @intCast(std.posix.SIG.INT);
            var restore = old;
            std.posix.sigaction(sigint, &restore, null);
        };
    }

    var history = if (is_tty) History.init(allocator) else History.initDisabled(allocator);
    defer history.deinit();

    var in = stdin.deprecatedReader();
    var buffer = std.array_list.Managed(u8).init(allocator);
    defer buffer.deinit();
    var buffer_consumed: usize = 0;
    var lisp_history_prefix: ?[]const u8 = null;

    var shell_state: ?ShellModeState = null;
    if (mode == .shell) shell_state = ShellModeState.init(allocator) catch null;
    defer if (shell_state) |*state| state.deinit(allocator);

    while (true) {
        const awaiting_more = buffer_consumed < buffer.items.len;
        const prompt = if (awaiting_more)
            "...> "
        else switch (mode) {
            .repl => "zsh-lisp> ",
            .shell => "zsh-lisp$ ",
        };
        if (raw_mode) |*term_mode| term_mode.enterInputMode();

        const read_result: ReplLine = if (is_tty and raw_mode != null)
            (readLineInteractive(allocator, stdin.handle, stdout, prompt, &history) catch return 1)
        else blk: {
            if (is_tty) {
                stdout.writeAll(prompt) catch return 1;
                stdout.flush() catch return 1;
            }

            const line = (in.readUntilDelimiterOrEofAlloc(allocator, '\n', 1024 * 1024) catch return 1) orelse break :blk .eof;
            break :blk .{ .line = line };
        };

        const line = switch (read_result) {
            .eof => break,
            .interrupt => {
                replResetBuffer(&buffer, &buffer_consumed);
                lisp_history_prefix = null;
                continue;
            },
            .line => |line| line,
        };
        defer allocator.free(line);

        var line_to_eval: []const u8 = line;
        if (!awaiting_more) {
            const trimmed = std.mem.trim(u8, line, " \t\r\n");
            if (trimmed.len == 0) continue;
            if (std.mem.eql(u8, trimmed, ":q") or std.mem.eql(u8, trimmed, ":quit")) break;
            if (std.mem.eql(u8, trimmed, ":history") or std.mem.eql(u8, trimmed, ":h")) {
                history.print(stdout, 20) catch return 1;
                continue;
            }
            if (std.mem.startsWith(u8, trimmed, ":!")) {
                const expanded = history.resolveBang(trimmed) orelse {
                    stdout.writeAll("No history entry\n") catch return 1;
                    stdout.flush() catch return 1;
                    continue;
                };
                line_to_eval = expanded;
            }

            const trimmed_line_to_eval = std.mem.trim(u8, line_to_eval, " \t\r\n");
            if (replShellCommand(trimmed_line_to_eval)) |cmdline| {
                if (cmdline.len == 0) {
                    stdout.writeAll("Usage: :sh <cmdline>\n") catch return 1;
                    stdout.flush() catch return 1;
                    continue;
                }

                history.add(trimmed_line_to_eval) catch {};

                if (raw_mode) |*term_mode| term_mode.enterExecMode();
                defer if (raw_mode) |*term_mode| term_mode.enterInputMode();

                replRunShellCommand(allocator, env, cmdline, shell_exec) catch |err| {
                    replRememberError(allocator, env, stderr, err);
                };
                continue;
            }

            if (mode == .shell) {
                if (replLispCommand(trimmed_line_to_eval)) |lisp_source| {
                    if (lisp_source.len == 0) {
                        stdout.writeAll("Usage: , <form>\n") catch return 1;
                        stdout.flush() catch return 1;
                        continue;
                    }

                    lisp_history_prefix = ",";
                    line_to_eval = lisp_source;
                } else {
                    const shell_cmdline = trimmed_line_to_eval;
                    if (shell_cmdline.len == 0) continue;
                    if (shell_cmdline[0] == '#') continue;

                    history.add(shell_cmdline) catch {};

                    if (raw_mode) |*term_mode| term_mode.enterExecMode();
                    defer if (raw_mode) |*term_mode| term_mode.enterInputMode();

                    (if (shell_state) |*state|
                        replRunShellCommandWithCwdTracking(allocator, env, state, shell_cmdline, shell_exec)
                    else
                        replRunShellCommand(allocator, env, shell_cmdline, shell_exec)) catch |err| {
                        replRememberError(allocator, env, stderr, err);
                    };
                    continue;
                }
            }
        }

        buffer.appendSlice(line_to_eval) catch return 1;
        buffer.append('\n') catch return 1;

        {
            if (raw_mode) |*term_mode| term_mode.enterExecMode();
            defer if (raw_mode) |*term_mode| term_mode.enterInputMode();

            process: {
                const input = buffer.items[buffer_consumed..];
                var source_map: zsh_lisp.lisp.SourceMap = .empty;
                defer source_map.deinit(allocator);

                const prev_ctx = zsh_lisp.lisp.setErrorSourceContext(.{
                    .source_path = null,
                    .source = input,
                    .base_offset = 0,
                    .source_map = &source_map,
                });
                defer _ = zsh_lisp.lisp.setErrorSourceContext(prev_ctx);

                var reader = zsh_lisp.lisp.Reader.initWithSourceMap(input, &source_map);
                while (true) {
                    const form_start = reader.index;
                    const maybe_form = reader.readNext(allocator) catch |err| {
                        if (replReadNeedsMoreInput(err, reader.index, input)) {
                            zsh_lisp.lisp.clearReaderErrorContext();
                            buffer_consumed += form_start;
                            replCompactBuffer(&buffer, &buffer_consumed);
                            break :process;
                        }

                        replRememberError(allocator, env, stderr, err);
                        replResetBuffer(&buffer, &buffer_consumed);
                        lisp_history_prefix = null;
                        break :process;
                    };

                    if (maybe_form == null) {
                        replHistoryAddWithPrefix(allocator, &history, lisp_history_prefix, buffer.items);
                        replResetBuffer(&buffer, &buffer_consumed);
                        lisp_history_prefix = null;
                        break :process;
                    }

                    var form = maybe_form.?;
                    defer form.deinit(allocator);

                    var out = zsh_lisp.lisp.eval(allocator, env, form) catch |err| {
                        replRememberError(allocator, env, stderr, err);
                        continue;
                    };
                    defer out.deinit(allocator);

                    zsh_lisp.lisp.writeValue(stdout, out) catch return 1;
                    stdout.writeByte('\n') catch return 1;
                    stdout.flush() catch return 1;

                    replRememberValue(allocator, env, out);
                    out = .nil;
                }
            }
        }
    }

    return 0;
}

fn replLispCommand(trimmed: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, trimmed, ",")) return null;
    if (trimmed.len == 1) return "";
    return std.mem.trimLeft(u8, trimmed[1..], " \t");
}

fn replHistoryAddWithPrefix(
    allocator: std.mem.Allocator,
    history: *History,
    prefix: ?[]const u8,
    entry: []const u8,
) void {
    if (!history.isEnabled()) return;
    if (prefix) |p| {
        const prefixed = std.mem.concat(allocator, u8, &[_][]const u8{ p, entry }) catch return;
        defer allocator.free(prefixed);
        history.add(prefixed) catch {};
        return;
    }

    history.add(entry) catch {};
}

fn replShellCommand(trimmed: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, trimmed, ":sh")) return null;
    if (trimmed.len == 3) return "";

    const next = trimmed[3];
    if (next != ' ' and next != '\t') return null;

    return std.mem.trimLeft(u8, trimmed[3..], " \t");
}

fn replRunShellCommandWithCwdTracking(
    allocator: std.mem.Allocator,
    env: *zsh_lisp.lisp.Env,
    shell_state: *ShellModeState,
    cmdline: []const u8,
    shell_exec: ShellExecConfig,
) anyerror!void {
    shell_state.clearPwdFile();
    shell_state.clearEnvFile();

    const wrapped_cmdline = shellWrapCmdlineCaptureStateAlloc(
        allocator,
        cmdline,
        shell_state.pwd_file_path,
        shell_state.env_file_path,
    ) catch null;
    defer if (wrapped_cmdline) |s| allocator.free(s);

    var form = try replShellExecFormOwned(allocator, wrapped_cmdline orelse cmdline, shell_state.cwd, shell_state.env_delta, shell_exec);
    defer form.deinit(allocator);

    var out = try zsh_lisp.lisp.eval(allocator, env, form);
    replRememberValue(allocator, env, out);
    out = .nil;

    shell_state.updateCwdFromPwdFile(allocator);
    shell_state.updateEnvFromEnvFile(allocator);
}

fn shellWrapCmdlineCaptureStateAlloc(
    allocator: std.mem.Allocator,
    cmdline: []const u8,
    pwd_file_path: []const u8,
    env_file_path: []const u8,
) ![]u8 {
    const quoted_path = try shellSingleQuoteAlloc(allocator, pwd_file_path);
    defer allocator.free(quoted_path);

    const quoted_env_path = try shellSingleQuoteAlloc(allocator, env_file_path);
    defer allocator.free(quoted_env_path);

    return std.fmt.allocPrint(
        allocator,
        "{s}\nst=$?\nprintf '%s\\n' \"$PWD\" >| {s}\ncommand env >| {s}\nexit $st\n",
        .{ cmdline, quoted_path, quoted_env_path },
    );
}

fn shellSingleQuoteAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();

    try out.append('\'');
    for (input) |b| {
        if (b == '\'') {
            try out.appendSlice("'\"'\"'");
        } else {
            try out.append(b);
        }
    }
    try out.append('\'');
    return out.toOwnedSlice();
}

fn replRunShellCommand(
    allocator: std.mem.Allocator,
    env: *zsh_lisp.lisp.Env,
    cmdline: []const u8,
    shell_exec: ShellExecConfig,
) anyerror!void {
    var form = try replShellExecFormOwned(allocator, cmdline, null, &[_]ShellEnvDeltaEntry{}, shell_exec);
    defer form.deinit(allocator);

    var out = try zsh_lisp.lisp.eval(allocator, env, form);
    replRememberValue(allocator, env, out);
    out = .nil;
}

fn replShellExecFormOwned(
    allocator: std.mem.Allocator,
    cmdline: []const u8,
    cwd: ?[]const u8,
    env_delta: []const ShellEnvDeltaEntry,
    shell_exec: ShellExecConfig,
) !zsh_lisp.lisp.Value {
    const Value = zsh_lisp.lisp.Value;

    const list_items = try allocator.alloc(Value, 3);
    errdefer {
        for (list_items) |*item| item.deinit(allocator);
        allocator.free(list_items);
    }
    for (list_items) |*item| item.* = .nil;

    list_items[0] = .{ .symbol = try allocator.dupe(u8, "exec") };
    list_items[1] = .{ .map = try replShellExecOptionsOwned(allocator, cwd, env_delta, shell_exec) };
    list_items[2] = .{ .string = try allocator.dupe(u8, cmdline) };
    return .{ .list = list_items };
}

fn replShellExecOptionsOwned(
    allocator: std.mem.Allocator,
    cwd: ?[]const u8,
    env_delta: []const ShellEnvDeltaEntry,
    shell_exec: ShellExecConfig,
) ![]zsh_lisp.lisp.MapEntry {
    const include_env = env_delta.len != 0;
    const env_entries_len: usize = if (include_env) 1 else 0;
    const cwd_entries_len: usize = if (cwd != null) 1 else 0;
    const shell_backend_entries_len: usize = if (shell_exec.shell_backend_kind != .zsh) 1 else 0;
    const shell_bin_entries_len: usize = if (shell_exec.shell_bin != null) 1 else 0;
    const shell_rc_entries_len: usize = if (shell_exec.shell_rc) 1 else 0;
    const shell_entries_len: usize = shell_backend_entries_len + shell_bin_entries_len + shell_rc_entries_len;
    const entries_len: usize = 3 + shell_entries_len + env_entries_len + cwd_entries_len;
    const entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, entries_len);
    errdefer {
        for (entries) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }
    for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };

    entries[0] = .{
        .key = .{ .keyword = try allocator.dupe(u8, "shell") },
        .value = .{ .boolean = true },
    };
    entries[1] = .{
        .key = .{ .keyword = try allocator.dupe(u8, "stdio") },
        .value = .{ .keyword = try allocator.dupe(u8, "inherit") },
    };
    entries[2] = .{
        .key = .{ .keyword = try allocator.dupe(u8, "check") },
        .value = .{ .boolean = false },
    };

    var idx: usize = 3;
    if (shell_exec.shell_backend_kind != .zsh) {
        entries[idx] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "shell-backend") },
            .value = .{ .keyword = try allocator.dupe(u8, shellBackendKeyword(shell_exec.shell_backend_kind)) },
        };
        idx += 1;
    }

    if (shell_exec.shell_bin) |shell_bin| {
        entries[idx] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "shell-bin") },
            .value = .{ .string = try allocator.dupe(u8, shell_bin) },
        };
        idx += 1;
    }

    if (shell_exec.shell_rc) {
        entries[idx] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "shell-rc") },
            .value = .{ .boolean = true },
        };
        idx += 1;
    }

    if (include_env) {
        entries[idx] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "env") },
            .value = .{ .map = try replShellEnvMapOwned(allocator, env_delta) },
        };
        idx += 1;
    }

    if (cwd) |path| {
        entries[idx] = .{
            .key = .{ .keyword = try allocator.dupe(u8, "cwd") },
            .value = .{ .string = try allocator.dupe(u8, path) },
        };
    }

    return entries;
}

fn replShellEnvMapOwned(allocator: std.mem.Allocator, env_delta: []const ShellEnvDeltaEntry) ![]zsh_lisp.lisp.MapEntry {
    const entries = try allocator.alloc(zsh_lisp.lisp.MapEntry, env_delta.len);
    errdefer {
        for (entries) |*entry| {
            entry.key.deinit(allocator);
            entry.value.deinit(allocator);
        }
        allocator.free(entries);
    }
    for (entries) |*entry| entry.* = .{ .key = .nil, .value = .nil };

    for (env_delta, 0..) |delta, i| {
        entries[i] = .{
            .key = .{ .keyword = try allocator.dupe(u8, delta.key) },
            .value = if (delta.value) |value|
                .{ .string = try allocator.dupe(u8, value) }
            else
                .nil,
        };
    }

    return entries;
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

fn childExitCode(payload: anytype) u8 {
    if (payload.exit) |code| return code;
    if (payload.signal) |sig| {
        const code: u32 = 128 + sig;
        if (code > std.math.maxInt(u8)) return std.math.maxInt(u8);
        return @intCast(code);
    }
    return 1;
}

fn writeJsonError(stdout: *std.io.Writer, error_name: []const u8) !void {
    const payload = .{ .@"error" = error_name };
    try std.json.Stringify.value(payload, .{}, stdout);
    try stdout.writeByte('\n');
    try stdout.flush();
}

fn writeReplError(stderr: *std.io.Writer, err: anytype) void {
    zsh_lisp.lisp.writeError(stderr, err) catch {
        stderr.print("Error: {s}\n", .{@errorName(err)}) catch {};
    };
    stderr.flush() catch {};
}

fn argSlice(arg_z: [:0]const u8) []const u8 {
    return arg_z[0..arg_z.len];
}

test "runProgram evaluates forms and prints the last non-nil result" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    try runProgram(allocator, "(+ 1 2)\n(+ 3 4)", null, &[_][]const u8{}, &stdout_alloc.writer, &stderr_alloc.writer, .{});
    try std.testing.expectEqualStrings("7\n", stdout_alloc.written());
}

test "runProgram supports interpreted eval backend" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    try runProgram(
        allocator,
        "(+ 1 2)\n(+ 3 4)",
        null,
        &[_][]const u8{},
        &stdout_alloc.writer,
        &stderr_alloc.writer,
        .{ .eval_backend = .interpreted },
    );
    try std.testing.expectEqualStrings("7\n", stdout_alloc.written());
}

test "parse cache stores compiled forms for faster runs" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = "(+ 1 2)\n(+ 3 4)";

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    {
        var hit = false;
        const parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopyCompiled(arena_allocator, tmp.dir, "main.zl", input, null, &hit);
        try std.testing.expect(!hit);
        try std.testing.expect(parsed.compiled_forms == null);
    }

    var hit = false;
    const parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopyCompiled(arena_allocator, tmp.dir, "main.zl", input, null, &hit);
    try std.testing.expect(hit);
    try std.testing.expect(parsed.compiled_forms != null);

    const env = try zsh_lisp.lisp.initCoreEnv(arena_allocator);
    defer env.teardown();

    var out = try zsh_lisp.lisp.evalCompiledForms(arena_allocator, env, parsed.compiled_forms.?);
    defer out.deinit(arena_allocator);
    try std.testing.expect(std.meta.activeTag(out) == .integer);
    try std.testing.expectEqual(@as(i64, 7), out.integer);
}

test "parse cache stores set! as a compiled form" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const input = "(do (def! x 1) (set! x 2) x)";

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    {
        var hit = false;
        const parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopyCompiled(arena_allocator, tmp.dir, "main.zl", input, null, &hit);
        try std.testing.expect(!hit);
        try std.testing.expect(parsed.compiled_forms == null);
    }

    var hit = false;
    const parsed = try zsh_lisp.lisp.readAllWithSourceMapCachedNoCopyCompiled(arena_allocator, tmp.dir, "main.zl", input, null, &hit);
    try std.testing.expect(hit);
    try std.testing.expect(parsed.compiled_forms != null);

    try std.testing.expectEqual(@as(usize, 1), parsed.compiled_forms.?.len);
    const do_form = switch (parsed.compiled_forms.?[0]) {
        .list => |list| list,
        else => return error.TestExpectedList,
    };
    try std.testing.expectEqual(zsh_lisp.lisp.Lambda.ListKind.do, do_form.kind);

    const set_form = switch (do_form.compiled_items[2]) {
        .list => |list| list,
        else => return error.TestExpectedList,
    };
    try std.testing.expectEqual(zsh_lisp.lisp.Lambda.ListKind.set_bang, set_form.kind);

    const env = try zsh_lisp.lisp.initCoreEnv(arena_allocator);
    defer env.teardown();

    var out = try zsh_lisp.lisp.evalCompiledForms(arena_allocator, env, parsed.compiled_forms.?);
    defer out.deinit(arena_allocator);
    try std.testing.expect(std.meta.activeTag(out) == .integer);
    try std.testing.expectEqual(@as(i64, 2), out.integer);
}

test "runProgram exposes script args via *args*" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    try runProgram(allocator, "*args*", null, &[_][]const u8{ "a", "b" }, &stdout_alloc.writer, &stderr_alloc.writer, .{});
    try std.testing.expectEqualStrings("[\"a\" \"b\"]\n", stdout_alloc.written());
}

test "runProgram supports println for script output" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    try runProgram(allocator, "(println \"hello\")", null, &[_][]const u8{}, &stdout_alloc.writer, &stderr_alloc.writer, .{});
    try std.testing.expectEqualStrings("hello\n", stdout_alloc.written());
}

test "runProgram supports --trace to enable exec/pipe tracing without script changes" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();
    var trace_out = std.io.Writer.Allocating.init(allocator);
    defer trace_out.deinit();

    const prev = zsh_lisp.lisp.setTraceWriter(&trace_out.writer);
    defer _ = zsh_lisp.lisp.setTraceWriter(prev);

    try runProgram(
        allocator,
        "(with-exec-stub {[\"/does/not/exist\"] {:exit 0}} (exec \"/does/not/exist\"))",
        null,
        &[_][]const u8{},
        &stdout_alloc.writer,
        &stderr_alloc.writer,
        .{ .trace = true },
    );
    try std.testing.expect(std.mem.indexOf(u8, trace_out.written(), "\"kind\":\"exec\"") != null);
}

test "run --trace-file writes exec/pipe tracing to a file" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{
        .sub_path = "main.zl",
        .data = "(do (with-exec-stub {[\"/does/not/exist\"] {:exit 0}} (exec \"/does/not/exist\")) nil)\n",
    });

    const script_path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(script_path);

    const tmp_root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_root);
    const trace_path = try std.fs.path.join(allocator, &.{ tmp_root, "trace.jsonl" });
    defer allocator.free(trace_path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "run");
    defer allocator.free(arg1_z);
    const trace_file_z = try allocator.dupeZ(u8, "--trace-file");
    defer allocator.free(trace_file_z);
    const trace_path_z = try allocator.dupeZ(u8, trace_path);
    defer allocator.free(trace_path_z);
    const script_path_z = try allocator.dupeZ(u8, script_path);
    defer allocator.free(script_path_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, trace_file_z, trace_path_z, script_path_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runScriptWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);

    const trace_out = try std.fs.cwd().readFileAlloc(allocator, trace_path, 1024 * 1024);
    defer allocator.free(trace_out);

    try std.testing.expect(std.mem.indexOf(u8, trace_out, "\"kind\":\"exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "\"kind\":\"exec\"") == null);
}

test "run supports --eval-backend interpreted" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(+ 1 2)\n" });

    const script_path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(script_path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "run");
    defer allocator.free(arg1_z);
    const eval_backend_z = try allocator.dupeZ(u8, "--eval-backend");
    defer allocator.free(eval_backend_z);
    const interpreted_z = try allocator.dupeZ(u8, "interpreted");
    defer allocator.free(interpreted_z);
    const script_path_z = try allocator.dupeZ(u8, script_path);
    defer allocator.free(script_path_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, eval_backend_z, interpreted_z, script_path_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runScriptWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("3\n", stdout_alloc.written());
}

test "bench prints JSON results" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "bench");
    defer allocator.free(arg1_z);
    const no_startup_z = try allocator.dupeZ(u8, "--no-startup");
    defer allocator.free(no_startup_z);
    const eval_iters_z = try allocator.dupeZ(u8, "--eval-iters");
    defer allocator.free(eval_iters_z);
    const ten_z = try allocator.dupeZ(u8, "10");
    defer allocator.free(ten_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, no_startup_z, eval_iters_z, ten_z };

    const code = runBenchWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"version\":3") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"startup_help\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"startup_run\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"eval\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"backend\":\"interpreted\"") != null);
}

test "bench supports compiled eval backend" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "bench");
    defer allocator.free(arg1_z);
    const no_startup_z = try allocator.dupeZ(u8, "--no-startup");
    defer allocator.free(no_startup_z);
    const eval_backend_z = try allocator.dupeZ(u8, "--eval-backend");
    defer allocator.free(eval_backend_z);
    const compiled_z = try allocator.dupeZ(u8, "compiled");
    defer allocator.free(compiled_z);
    const eval_iters_z = try allocator.dupeZ(u8, "--eval-iters");
    defer allocator.free(eval_iters_z);
    const ten_z = try allocator.dupeZ(u8, "10");
    defer allocator.free(ten_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, no_startup_z, eval_backend_z, compiled_z, eval_iters_z, ten_z };

    const code = runBenchWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"version\":3") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"startup_help\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"startup_run\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"eval\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"backend\":\"compiled\"") != null);
}

test "bench budgets detect violations" {
    const output: BenchOutput = .{
        .startup_help = .{
            .iterations = 10,
            .min_ms = 1,
            .p50_ms = 2,
            .p95_ms = 3,
            .max_ms = 4,
        },
        .startup_run = .{
            .iterations = 10,
            .min_ms = 1,
            .p50_ms = 2,
            .p95_ms = 3,
            .max_ms = 4,
        },
        .eval = .{
            .backend = "interpreted",
            .iterations = 10,
            .total_ms = 1,
            .ns_per_op = 100,
        },
    };

    const budgets: BenchBudgets = .{
        .max_startup_p95_ms = 2,
        .max_startup_run_p95_ms = 2,
        .max_eval_ns_per_op = 50,
    };

    const violations = benchBudgetViolations(output, budgets);
    try std.testing.expect(violations.startup_p95_ms != null);
    try std.testing.expect(violations.startup_run_p95_ms != null);
    try std.testing.expect(violations.eval_ns_per_op != null);
    try std.testing.expectEqual(@as(usize, 3), violations.count());
}

test "bench budget flags require --check" {
    const budgets: BenchBudgets = .{ .max_eval_ns_per_op = 1000 };
    try std.testing.expect(!validateBenchBudgetFlags(true, true, false, budgets));
}

test "bench --check uses default budgets" {
    const budgets = benchBudgetsWithDefaults(true, true, true, .{});
    try std.testing.expect(budgets.max_startup_p95_ms != null);
    try std.testing.expect(budgets.max_startup_run_p95_ms != null);
    try std.testing.expect(budgets.max_eval_ns_per_op != null);
    try std.testing.expect(validateBenchBudgetFlags(true, true, true, budgets));
}

test "bench --check does not apply defaults when a budget is provided" {
    const budgets = benchBudgetsWithDefaults(true, true, true, .{ .max_startup_p95_ms = 1 });
    try std.testing.expectEqual(@as(?u64, 1), budgets.max_startup_p95_ms);
    try std.testing.expect(budgets.max_startup_run_p95_ms == null);
    try std.testing.expect(budgets.max_eval_ns_per_op == null);
    try std.testing.expect(validateBenchBudgetFlags(true, true, true, budgets));
}

test "bench rejects budgets for disabled benches" {
    const budgets: BenchBudgets = .{ .max_startup_p95_ms = 1 };
    try std.testing.expect(!validateBenchBudgetFlags(false, true, true, budgets));
}

test "bench accepts compatible budgets" {
    const budgets: BenchBudgets = .{
        .max_startup_p95_ms = 100,
        .max_eval_ns_per_op = 10_000_000,
    };

    try std.testing.expect(validateBenchBudgetFlags(true, true, true, budgets));
}

test "runtime errors include stack trace with locations" {
    const allocator = std.testing.allocator;

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    var err_out = std.array_list.Managed(u8).init(allocator);
    defer err_out.deinit();

    runProgram(allocator, "(do (foo))", null, &[_][]const u8{}, &stdout_alloc.writer, &stderr_alloc.writer, .{}) catch |err| {
        try zsh_lisp.lisp.writeError(err_out.writer(), err);
        try std.testing.expect(std.mem.indexOf(u8, err_out.items, "Stack trace:\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, err_out.items, "at do (line 1, column 2)\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, err_out.items, "at foo (line 1, column 6)\n") != null);
        return;
    };

    try std.testing.expect(false);
}

test "formatSource prints canonical formatting" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    try formatSource(allocator, "( + 1   2 )\n(+ 3 4)", out.writer());
    try std.testing.expectEqualStrings("(+ 1 2)\n(+ 3 4)\n", out.items);
}

test "formatSource preserves shebang line" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const source =
        \\#!/usr/bin/env zsh-lisp
        \\( + 1 2 )
    ;
    try formatSource(allocator, source, out.writer());
    try std.testing.expectEqualStrings("#!/usr/bin/env zsh-lisp\n(+ 1 2)\n", out.items);
}

test "formatSource preserves top-level comments" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const source = "( + 1 2 ) ; keep this\n; another\n(+ 3 4)\n";
    try formatSource(allocator, source, out.writer());
    try std.testing.expectEqualStrings("(+ 1 2)\n; keep this\n; another\n(+ 3 4)\n", out.items);
}

test "formatSource refuses to format comments inside forms" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const source = "(+ 1 ; keep this\n 2)\n";
    try std.testing.expectError(error.CommentsNotSupported, formatSource(allocator, source, out.writer()));
    try std.testing.expectEqualStrings("", out.items);
}

test "formatSourceWithOptions can drop comments" {
    const allocator = std.testing.allocator;

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    const source = "( + 1 2 ) ; keep this\n(+ 3 4)\n";
    try formatSourceWithOptions(allocator, source, out.writer(), .{ .drop_comments = true });
    try std.testing.expectEqualStrings("(+ 1 2)\n(+ 3 4)\n", out.items);
}

test "fmt --check exits 0 when already formatted" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(+ 1 2)\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const check_z = try allocator.dupeZ(u8, "--check");
    defer allocator.free(check_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, check_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("", stdout_alloc.written());
    try std.testing.expectEqualStrings("", stderr_alloc.written());
}

test "fmt --check exits 1 when formatting would change" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "( + 1 2 )\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const check_z = try allocator.dupeZ(u8, "--check");
    defer allocator.free(check_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, check_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 1), code);
    try std.testing.expectEqualStrings("", stdout_alloc.written());
    try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Not formatted: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), path) != null);
}

test "fmt --write formats a file in place" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "( + 1 2 )\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const write_z = try allocator.dupeZ(u8, "--write");
    defer allocator.free(write_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, write_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("", stdout_alloc.written());
    try std.testing.expectEqualStrings("", stderr_alloc.written());

    const updated = try std.fs.cwd().readFileAlloc(allocator, path, 1024 * 1024);
    defer allocator.free(updated);
    try std.testing.expectEqualStrings("(+ 1 2)\n", updated);
}

test "fmt reads .zsh-lisp/config.zl to default drop-comments" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath(".zsh-lisp");
    try tmp.dir.writeFile(.{ .sub_path = ".zsh-lisp/config.zl", .data = "{:fmt {:drop-comments true}}\n" });

    try tmp.dir.makePath("sub");
    try tmp.dir.writeFile(.{ .sub_path = "sub/main.zl", .data = "(+ 1 2) ; keep this\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "sub/main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("(+ 1 2)\n", stdout_alloc.written());
    try std.testing.expectEqualStrings("", stderr_alloc.written());
}

test "fmt --no-config ignores .zsh-lisp/config.zl" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath(".zsh-lisp");
    try tmp.dir.writeFile(.{ .sub_path = ".zsh-lisp/config.zl", .data = "{:fmt {:drop-comments true}}\n" });

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(+ 1 2) ; keep this\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const no_config_z = try allocator.dupeZ(u8, "--no-config");
    defer allocator.free(no_config_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, no_config_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("(+ 1 2)\n; keep this\n", stdout_alloc.written());
    try std.testing.expectEqualStrings("", stderr_alloc.written());
}

test "fmt ignores empty .zsh-lisp/config.zl" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath(".zsh-lisp");
    try tmp.dir.writeFile(.{ .sub_path = ".zsh-lisp/config.zl", .data = "" });

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(+ 1 2)\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "fmt");
    defer allocator.free(arg1_z);
    const check_z = try allocator.dupeZ(u8, "--check");
    defer allocator.free(check_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const args_z = [_][:0]u8{ arg0_z, arg1_z, check_z, path_z };
    const code = runFmtWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("", stdout_alloc.written());
    try std.testing.expectEqualStrings("", stderr_alloc.written());
}

test "check rule packs control warnings-as-errors" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(let* [x 1] 2)\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "check");
    defer allocator.free(arg1_z);
    const dev_z = try allocator.dupeZ(u8, "--dev");
    defer allocator.free(dev_z);
    const ci_z = try allocator.dupeZ(u8, "--ci");
    defer allocator.free(ci_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    {
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z };
        const code = runCheckWithIo(allocator, args_z[0..], &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 1), code);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Warning: Unused local: x") != null);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "FAIL ") != null);
    }

    {
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const args_z = [_][:0]u8{ arg0_z, arg1_z, dev_z, path_z };
        const code = runCheckWithIo(allocator, args_z[0..], &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 0), code);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Warning: Unused local: x") != null);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "OK ") != null);
    }

    {
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const args_z = [_][:0]u8{ arg0_z, arg1_z, ci_z, path_z };
        const code = runCheckWithIo(allocator, args_z[0..], &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 1), code);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Warning: Unused local: x") != null);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "FAIL ") != null);
    }
}

test "check fails on errors even with --dev" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(.{ .sub_path = "main.zl", .data = "(do y)\n" });
    const path = try tmp.dir.realpathAlloc(allocator, "main.zl");
    defer allocator.free(path);

    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "check");
    defer allocator.free(arg1_z);
    const dev_z = try allocator.dupeZ(u8, "--dev");
    defer allocator.free(dev_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, dev_z, path_z };
    const code = runCheckWithIo(allocator, args_z[0..], &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 1), code);
    try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Error: Unbound symbol: y") != null);
}

test "writeCheckDiagnostic prefixes path:line:col when span exists" {
    const allocator = std.testing.allocator;

    const source = "(foo)\n";
    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, parts.rest);
    defer parsed.source_map.deinit(allocator);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
    }

    const diags = try zsh_lisp.lisp.checkForms(allocator, parsed.forms);
    defer allocator.free(diags);

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    try writeCheckDiagnostic(out.writer(), "tmp.zl", source, base_offset, &parsed.source_map, diags[0], .@"error");
    try std.testing.expectEqualStrings("tmp.zl:1:2: Error: Unbound symbol: foo\n", out.items);
}

test "writeCheckDiagnostic accounts for shebang base offset" {
    const allocator = std.testing.allocator;

    const source =
        \\#!/usr/bin/env zsh-lisp
        \\(foo)
    ;

    const parts = shebang.splitShebang(source);
    const base_offset: usize = if (parts.line) |line| line.len else 0;

    var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, parts.rest);
    defer parsed.source_map.deinit(allocator);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
    }

    const diags = try zsh_lisp.lisp.checkForms(allocator, parsed.forms);
    defer allocator.free(diags);

    var out = std.array_list.Managed(u8).init(allocator);
    defer out.deinit();

    try writeCheckDiagnostic(out.writer(), "tmp.zl", source, base_offset, &parsed.source_map, diags[0], .@"error");
    try std.testing.expectEqualStrings("tmp.zl:2:2: Error: Unbound symbol: foo\n", out.items);
}

test "lspDocEndPositionUtf16 counts utf16 code units" {
    {
        const pos = lspDocEndPositionUtf16("abc");
        try std.testing.expectEqual(@as(u32, 0), pos.line);
        try std.testing.expectEqual(@as(u32, 3), pos.character);
    }

    {
        const pos = lspDocEndPositionUtf16("a\nb");
        try std.testing.expectEqual(@as(u32, 1), pos.line);
        try std.testing.expectEqual(@as(u32, 1), pos.character);
    }

    {
        const pos = lspDocEndPositionUtf16("a😀b");
        try std.testing.expectEqual(@as(u32, 0), pos.line);
        try std.testing.expectEqual(@as(u32, 4), pos.character);
    }

    {
        const pos = lspDocEndPositionUtf16("a\n😀");
        try std.testing.expectEqual(@as(u32, 1), pos.line);
        try std.testing.expectEqual(@as(u32, 2), pos.character);
    }
}

test "lspPositionFromByteIndexUtf16 matches lspDocEndPositionUtf16 for prefixes" {
    {
        const text = "abc";
        try std.testing.expectEqual(lspDocEndPositionUtf16(text[0..0]), lspPositionFromByteIndexUtf16(text, 0));
        try std.testing.expectEqual(lspDocEndPositionUtf16(text[0..2]), lspPositionFromByteIndexUtf16(text, 2));
        try std.testing.expectEqual(lspDocEndPositionUtf16(text), lspPositionFromByteIndexUtf16(text, text.len));
    }

    {
        const text = "a😀b";
        const prefix_len = "a😀".len;
        try std.testing.expectEqual(lspDocEndPositionUtf16(text[0..prefix_len]), lspPositionFromByteIndexUtf16(text, prefix_len));
    }

    {
        const text = "a\n😀";
        const prefix_len = "a\n".len;
        try std.testing.expectEqual(lspDocEndPositionUtf16(text[0..prefix_len]), lspPositionFromByteIndexUtf16(text, prefix_len));
    }
}

test "lspByteIndexFromPositionUtf16 reverses lspPositionFromByteIndexUtf16" {
    const text = "a😀b\nc";
    var i: usize = 0;
    while (i <= text.len) {
        const pos = lspPositionFromByteIndexUtf16(text, i);
        const back = lspByteIndexFromPositionUtf16(text, pos) orelse return error.TestExpectedEqual;
        try std.testing.expectEqual(i, back);
        const seq_len: usize = blk: {
            if (i == text.len) break :blk 1;
            const len_u3 = std.unicode.utf8ByteSequenceLength(text[i]) catch break :blk 1;
            break :blk @intCast(len_u3);
        };
        i += seq_len;
    }

    {
        const pos: LspPosition = .{ .line = 0, .character = 100 };
        const clamped = lspByteIndexFromPositionUtf16("hi\n", pos) orelse return error.TestExpectedEqual;
        try std.testing.expectEqual(@as(usize, 2), clamped);
    }
}

test "lspCompletionPrefix returns the token before the cursor" {
    {
        const source = "(+ abc 1)";
        const cursor = std.mem.indexOfPos(u8, source, 0, "abc") orelse return error.TestExpectedEqual;
        try std.testing.expectEqualStrings("a", lspCompletionPrefix(source, cursor + 1));
        try std.testing.expectEqualStrings("ab", lspCompletionPrefix(source, cursor + 2));
        try std.testing.expectEqualStrings("abc", lspCompletionPrefix(source, cursor + 3));
    }

    {
        const source = "foo bar";
        const cursor = std.mem.indexOfScalar(u8, source, 'b') orelse return error.TestExpectedEqual;
        try std.testing.expectEqualStrings("", lspCompletionPrefix(source, cursor));
    }

    {
        const source = "(foo)";
        try std.testing.expectEqualStrings("", lspCompletionPrefix(source, 1));
    }

    {
        const source = "foo/a";
        try std.testing.expectEqualStrings("foo/", lspCompletionPrefix(source, "foo/".len));
    }

    {
        const source = ":cwd";
        try std.testing.expectEqualStrings(":c", lspCompletionPrefix(source, 2));
    }
}

test "LspCompletionItem JSON stringifies with label and kind" {
    const allocator = std.testing.allocator;
    const items = [_]LspCompletionItem{.{ .label = "abc", .kind = 1 }};

    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const writer = &out.writer;

    try std.json.Stringify.value(items[0..], .{}, writer);
    try std.testing.expectEqualStrings("[{\"label\":\"abc\",\"kind\":1}]", out.written());
}

test "LspWorkspaceEdit JSON stringifies with changes mapping" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const edit: LspTextEdit = .{
        .range = .{
            .start = .{ .line = 0, .character = 0 },
            .end = .{ .line = 0, .character = 1 },
        },
        .newText = "y",
    };

    const we: LspWorkspaceEdit = .{
        .uri = uri,
        .edits = &[_]LspTextEdit{edit},
    };

    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const writer = &out.writer;

    try std.json.Stringify.value(we, .{}, writer);
    try std.testing.expectEqualStrings(
        "{\"changes\":{\"file:///tmp/main.zl\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":0,\"character\":1}},\"newText\":\"y\"}]}}",
        out.written(),
    );
}

test "lspUriToPathAlloc percent-decodes file URIs" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/hello%20world.zl";
    const path = (try lspUriToPathAlloc(allocator, uri)) orelse return error.TestExpectedEqual;
    defer allocator.free(path);

    try std.testing.expectEqualStrings("/tmp/hello world.zl", path);
}

test "lspUriToPathAlloc returns null for invalid percent escapes" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/%ZZ";
    const path = try lspUriToPathAlloc(allocator, uri);
    defer if (path) |buf| allocator.free(buf);

    try std.testing.expect(path == null);
}

const DecodedSemanticToken = struct {
    line: u32,
    character: u32,
    length: u32,
    token_type: u32,
};

fn decodeSemanticTokensAlloc(allocator: std.mem.Allocator, data: []const u32) ![]DecodedSemanticToken {
    if (data.len % 5 != 0) return error.TestExpectedEqual;
    const token_count = data.len / 5;

    const tokens = try allocator.alloc(DecodedSemanticToken, token_count);
    var i: usize = 0;
    var line: u32 = 0;
    var character: u32 = 0;

    while (i < token_count) : (i += 1) {
        const base = i * 5;
        const delta_line = data[base + 0];
        const delta_start = data[base + 1];
        const length = data[base + 2];
        const token_type = data[base + 3];

        line += delta_line;
        character = if (delta_line == 0) character + delta_start else delta_start;

        tokens[i] = .{
            .line = line,
            .character = character,
            .length = length,
            .token_type = token_type,
        };
    }

    return tokens;
}

test "lspSemanticTokensDataAlloc returns semantic tokens for basic syntax" {
    const allocator = std.testing.allocator;

    const source =
        \\#!/usr/bin/env zsh-lisp
        \\; hello
        \\(def! x 1)
        \\(println :cwd "hi")
    ;

    const data = try lspSemanticTokensDataAlloc(allocator, source);
    defer allocator.free(data);

    const tokens = try decodeSemanticTokensAlloc(allocator, data);
    defer allocator.free(tokens);

    const want_comment = DecodedSemanticToken{
        .line = 1,
        .character = 0,
        .length = "; hello".len,
        .token_type = @intFromEnum(LspSemanticTokenType.comment),
    };

    const want_def = DecodedSemanticToken{
        .line = 2,
        .character = 1,
        .length = "def!".len,
        .token_type = @intFromEnum(LspSemanticTokenType.keyword),
    };

    const want_x = DecodedSemanticToken{
        .line = 2,
        .character = 6,
        .length = 1,
        .token_type = @intFromEnum(LspSemanticTokenType.variable),
    };

    const want_one = DecodedSemanticToken{
        .line = 2,
        .character = 8,
        .length = 1,
        .token_type = @intFromEnum(LspSemanticTokenType.number),
    };

    const want_println = DecodedSemanticToken{
        .line = 3,
        .character = 1,
        .length = "println".len,
        .token_type = @intFromEnum(LspSemanticTokenType.function),
    };

    const want_cwd = DecodedSemanticToken{
        .line = 3,
        .character = 9,
        .length = ":cwd".len,
        .token_type = @intFromEnum(LspSemanticTokenType.keyword),
    };

    const want_hi = DecodedSemanticToken{
        .line = 3,
        .character = 14,
        .length = "\"hi\"".len,
        .token_type = @intFromEnum(LspSemanticTokenType.string),
    };

    const wants = [_]DecodedSemanticToken{
        want_comment,
        want_def,
        want_x,
        want_one,
        want_println,
        want_cwd,
        want_hi,
    };

    for (wants) |want| {
        var found = false;
        for (tokens) |got| {
            if (got.line == want.line and got.character == want.character and got.length == want.length and got.token_type == want.token_type) {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "lspDiagnosticsAlloc includes check diagnostics even with trailing parse errors" {
    const allocator = std.testing.allocator;

    const source =
        \\(unknown)
        \\(def! x 1
    ;

    const result = try lspDiagnosticsAlloc(allocator, source, null);
    defer result.deinit(allocator);

    var saw_unbound = false;
    var saw_parse_error = false;

    for (result.diagnostics) |diag| {
        if (std.mem.eql(u8, diag.message, "Unbound symbol: unknown")) saw_unbound = true;
        if (std.mem.startsWith(u8, diag.message, "Parse error:")) {
            saw_parse_error = true;
            try std.testing.expect(!(diag.range.start.line == 0 and diag.range.start.character == 0));
        }
    }

    try std.testing.expect(saw_unbound);
    try std.testing.expect(saw_parse_error);
}

test "lspCodeActionsAlloc offers quickfix for suspicious exec (add {:shell true})" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(exec \"echo hello | sed 's/hello/world/'\")";
    const cursor = std.mem.indexOfPos(u8, source, 0, "echo") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), result.actions.len);
    try std.testing.expectEqualStrings(uri, result.actions[0].edit.uri);
    try std.testing.expectEqual(@as(usize, 1), result.actions[0].edit.edits.len);

    const edit = result.actions[0].edit.edits[0];
    const start_byte = lspByteIndexFromPositionUtf16(source, edit.range.start) orelse return error.TestExpectedEqual;
    const end_byte = lspByteIndexFromPositionUtf16(source, edit.range.end) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(start_byte, end_byte);

    const fixed = try std.fmt.allocPrint(
        allocator,
        "{s}{s}{s}",
        .{ source[0..start_byte], edit.newText, source[end_byte..] },
    );
    defer allocator.free(fixed);

    try std.testing.expectEqualStrings("(exec {:shell true} \"echo hello | sed 's/hello/world/'\")", fixed);
}

test "lspCodeActionsAlloc offers quickfix for suspicious exec with options map (append :shell true)" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(exec {:cwd \"/tmp\"} \"echo hello | sed 's/hello/world/'\")";
    const cursor = std.mem.indexOfPos(u8, source, 0, "echo") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), result.actions.len);
    const edit = result.actions[0].edit.edits[0];

    const start_byte = lspByteIndexFromPositionUtf16(source, edit.range.start) orelse return error.TestExpectedEqual;
    const end_byte = lspByteIndexFromPositionUtf16(source, edit.range.end) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(start_byte, end_byte);

    const fixed = try std.fmt.allocPrint(
        allocator,
        "{s}{s}{s}",
        .{ source[0..start_byte], edit.newText, source[end_byte..] },
    );
    defer allocator.free(fixed);

    try std.testing.expectEqualStrings("(exec {:cwd \"/tmp\" :shell true} \"echo hello | sed 's/hello/world/'\")", fixed);
}

test "lspCodeActionsAlloc does not offer quickfix when exec already uses :shell true" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(exec {:shell true} \"echo hello | sed 's/hello/world/'\")";
    const cursor = std.mem.indexOfPos(u8, source, 0, "echo") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), result.actions.len);
}

fn applyTextEditsAlloc(
    allocator: std.mem.Allocator,
    source: []const u8,
    edits: []const LspTextEdit,
) std.mem.Allocator.Error![]u8 {
    var current = try allocator.dupe(u8, source);
    errdefer allocator.free(current);

    for (edits) |edit| {
        const start_byte = lspByteIndexFromPositionUtf16(current, edit.range.start) orelse unreachable;
        const end_byte = lspByteIndexFromPositionUtf16(current, edit.range.end) orelse unreachable;

        const next = try std.fmt.allocPrint(
            allocator,
            "{s}{s}{s}",
            .{ current[0..start_byte], edit.newText, current[end_byte..] },
        );
        allocator.free(current);
        current = next;
    }

    return current;
}

test "lspCodeActionsAlloc offers quickfix for suspicious pipe stage (split argv)" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(pipe [\"echo hello\"] [\"cat\"])";
    const cursor = std.mem.indexOfPos(u8, source, 0, "echo") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), result.actions.len);
    try std.testing.expectEqualStrings(uri, result.actions[0].edit.uri);

    const fixed = try applyTextEditsAlloc(allocator, source, result.actions[0].edit.edits);
    defer allocator.free(fixed);

    try std.testing.expectEqualStrings("(pipe [\"echo\" \"hello\"] [\"cat\"])", fixed);
}

test "lspCodeActionsAlloc splits multi-arg suspicious pipe stage into argv" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(pipe [\"git -C /tmp status\"] [\"cat\"])";
    const cursor = std.mem.indexOfPos(u8, source, 0, "git") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), result.actions.len);

    const fixed = try applyTextEditsAlloc(allocator, source, result.actions[0].edit.edits);
    defer allocator.free(fixed);

    try std.testing.expectEqualStrings("(pipe [\"git\" \"-C\" \"/tmp\" \"status\"] [\"cat\"])", fixed);
}

test "lspCodeActionsAlloc does not offer split-argv quickfix for pipe stage with shell metachars" {
    const allocator = std.testing.allocator;

    const uri = "file:///tmp/main.zl";
    const source = "(pipe [\"echo hello | sed 's/hello/world/'\"] [\"cat\"])";
    const cursor = std.mem.indexOfPos(u8, source, 0, "echo") orelse return error.TestExpectedEqual;
    const pos = lspPositionFromByteIndexUtf16(source, cursor);

    const result = try lspCodeActionsAlloc(allocator, uri, source, null, .{ .start = pos, .end = pos });
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), result.actions.len);
}

test "lspHoverAtCursorAlloc returns static docs for builtins and keywords" {
    const allocator = std.testing.allocator;

    {
        const source = "(exec \"echo\" \"hi\")";
        const cursor = std.mem.indexOfPos(u8, source, 0, "exec") orelse return error.TestExpectedEqual;
        const result = try lspHoverAtCursorAlloc(allocator, source, cursor + 1) orelse return error.TestExpectedEqual;
        defer if (result.owned_markdown) |buf| allocator.free(buf);
        try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`exec`") != null);
    }

    {
        const source = "(with-exec-stub {} 1)";
        const cursor = std.mem.indexOfPos(u8, source, 0, "with-exec-stub") orelse return error.TestExpectedEqual;
        const result = try lspHoverAtCursorAlloc(allocator, source, cursor + 1) orelse return error.TestExpectedEqual;
        defer if (result.owned_markdown) |buf| allocator.free(buf);
        try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`with-exec-stub`") != null);
    }

    {
        const source = "(with-pipe-stub {} 1)";
        const cursor = std.mem.indexOfPos(u8, source, 0, "with-pipe-stub") orelse return error.TestExpectedEqual;
        const result = try lspHoverAtCursorAlloc(allocator, source, cursor + 1) orelse return error.TestExpectedEqual;
        defer if (result.owned_markdown) |buf| allocator.free(buf);
        try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`with-pipe-stub`") != null);
    }

    {
        const source = "(exec {:cwd \"/tmp\"} \"echo\" \"hi\")";
        const cursor = std.mem.indexOfPos(u8, source, 0, ":cwd") orelse return error.TestExpectedEqual;
        const result = try lspHoverAtCursorAlloc(allocator, source, cursor + 1) orelse return error.TestExpectedEqual;
        defer if (result.owned_markdown) |buf| allocator.free(buf);
        try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`:cwd`") != null);
    }
}

test "lspHoverAtCursorAlloc shows definition location for user symbols" {
    const allocator = std.testing.allocator;

    const source =
        \\(def! a 1)
        \\(+ a 1)
    ;

    const usage = std.mem.indexOfPos(u8, source, 0, "(+ a 1)") orelse return error.TestExpectedEqual;
    const cursor = usage + "(+ ".len;

    const result = try lspHoverAtCursorAlloc(allocator, source, cursor) orelse return error.TestExpectedEqual;
    defer if (result.owned_markdown) |buf| allocator.free(buf);

    try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`a`") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "Defined at line 1") != null);
}

test "lspHoverAtCursorAlloc does not apply keyword docs to same-named symbols" {
    const allocator = std.testing.allocator;

    const source =
        \\(def! cwd 1)
        \\(+ cwd 1)
    ;

    const usage = std.mem.indexOfPos(u8, source, 0, "(+ cwd 1)") orelse return error.TestExpectedEqual;
    const cursor = usage + "(+ ".len;

    const result = try lspHoverAtCursorAlloc(allocator, source, cursor) orelse return error.TestExpectedEqual;
    defer if (result.owned_markdown) |buf| allocator.free(buf);

    try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`cwd`") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.hover.contents.value, "`:cwd`") == null);
}

test "collectCompletionCandidatesFromValue finds definitions and locals" {
    const allocator = std.testing.allocator;
    const source =
        \\(ns foo)
        \\(def! a 1)
        \\(defmacro! m (fn* [x] x))
        \\(deftest t
        \\  (let* [y 1]
        \\    y))
    ;

    const forms = try zsh_lisp.lisp.readAll(allocator, source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    var candidates: std.StringHashMapUnmanaged(void) = .empty;
    defer candidates.deinit(allocator);

    var owned_names = std.array_list.Managed([]u8).init(allocator);
    defer {
        for (owned_names.items) |buf| allocator.free(buf);
        owned_names.deinit();
    }

    try addStaticCompletionCandidates(allocator, &candidates);
    try std.testing.expect(candidates.contains("with-exec-stub"));
    try std.testing.expect(candidates.contains("with-pipe-stub"));

    var current_ns: ?[]const u8 = null;
    for (forms) |form| try collectCompletionCandidatesFromValue(allocator, &candidates, &owned_names, &current_ns, form);

    try std.testing.expect(candidates.contains("a"));
    try std.testing.expect(candidates.contains("foo/a"));
    try std.testing.expect(candidates.contains("m"));
    try std.testing.expect(candidates.contains("foo/m"));
    try std.testing.expect(candidates.contains("t"));
    try std.testing.expect(candidates.contains("foo/t"));
    try std.testing.expect(candidates.contains("x"));
    try std.testing.expect(candidates.contains("y"));
}

test "collectCompletionCandidatesFromValue ignores quoted definitions" {
    const allocator = std.testing.allocator;
    const source = "'(def! nope 1)";

    const forms = try zsh_lisp.lisp.readAll(allocator, source);
    defer {
        for (forms) |*form| form.deinit(allocator);
        allocator.free(forms);
    }

    var candidates: std.StringHashMapUnmanaged(void) = .empty;
    defer candidates.deinit(allocator);

    var owned_names = std.array_list.Managed([]u8).init(allocator);
    defer {
        for (owned_names.items) |buf| allocator.free(buf);
        owned_names.deinit();
    }

    try addStaticCompletionCandidates(allocator, &candidates);

    var current_ns: ?[]const u8 = null;
    for (forms) |form| try collectCompletionCandidatesFromValue(allocator, &candidates, &owned_names, &current_ns, form);

    try std.testing.expect(!candidates.contains("nope"));
}

test "findDefinitionSpanAtCursor resolves let* and def! bindings" {
    const allocator = std.testing.allocator;

    const source =
        \\(do
        \\  (def! f (fn* [] f))
        \\  (let* [x 1]
        \\    (+ x f)))
    ;

    var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, source);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const usage_f = std.mem.indexOfPos(u8, source, 0, "(+ x f") orelse return error.TestExpectedEqual;
    const cursor_f = usage_f + "(+ x ".len;
    const def_span_f = (try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_f)) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("f", source[def_span_f.start..def_span_f.end]);

    const usage_x = std.mem.indexOfPos(u8, source, 0, "(+ x f") orelse return error.TestExpectedEqual;
    const cursor_x = usage_x + "(+ ".len;
    const def_span_x = (try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_x)) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("x", source[def_span_x.start..def_span_x.end]);
}

test "findDefinitionSpanAtCursor follows namespaces" {
    const allocator = std.testing.allocator;

    const source =
        \\(ns foo)
        \\(def! a 1)
        \\(+ a 1)
        \\foo/a
    ;

    var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, source);
    defer {
        for (parsed.forms) |*form| form.deinit(allocator);
        allocator.free(parsed.forms);
        parsed.source_map.deinit(allocator);
    }

    const usage_a = std.mem.indexOfPos(u8, source, 0, "(+ a 1)") orelse return error.TestExpectedEqual;
    const cursor_a = usage_a + "(+ ".len;
    const def_span_a = (try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_a)) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("a", source[def_span_a.start..def_span_a.end]);

    const usage_qualified = std.mem.indexOfPos(u8, source, 0, "foo/a") orelse return error.TestExpectedEqual;
    const cursor_qualified = usage_qualified + "foo/".len;
    const def_span_qualified = (try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_qualified)) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("a", source[def_span_qualified.start..def_span_qualified.end]);
}

test "lspRenameEditsAtCursorAlloc renames let* bindings without touching shadowed locals" {
    const allocator = std.testing.allocator;

    const source =
        \\(let* [x 1]
        \\  (do
        \\    (let* [x 2] x)
        \\    x))
    ;

    const def = std.mem.indexOfPos(u8, source, 0, "[x 1]") orelse return error.TestExpectedEqual;
    const def_x = def + 1;

    const usage = std.mem.indexOfPos(u8, source, 0, "\n    x))") orelse return error.TestExpectedEqual;
    const usage_x = usage + "\n    ".len;

    const result = (try lspRenameEditsAtCursorAlloc(allocator, source, usage_x, "y")) orelse return error.TestExpectedEqual;
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 2), result.edits.len);

    var starts = [_]usize{0} ** 2;
    for (result.edits, 0..) |edit, idx| {
        const start_byte = lspByteIndexFromPositionUtf16(source, edit.range.start) orelse return error.TestExpectedEqual;
        const end_byte = lspByteIndexFromPositionUtf16(source, edit.range.end) orelse return error.TestExpectedEqual;
        starts[idx] = start_byte;

        try std.testing.expectEqualStrings("x", source[start_byte..end_byte]);
        try std.testing.expectEqualStrings("y", edit.newText);
    }

    std.mem.sort(usize, starts[0..], {}, struct {
        fn lessThan(_: void, a: usize, b: usize) bool {
            return a < b;
        }
    }.lessThan);

    const expected = [_]usize{ def_x, usage_x };
    try std.testing.expectEqualSlices(usize, expected[0..], starts[0..]);
}

test "lspRenameEditsAtCursorAlloc preserves namespace qualifiers" {
    const allocator = std.testing.allocator;

    const source =
        \\(ns foo)
        \\(def! a 1)
        \\(+ a 1)
        \\foo/a
    ;

    const usage_a = std.mem.indexOfPos(u8, source, 0, "(+ a 1)") orelse return error.TestExpectedEqual;
    const cursor_a = usage_a + "(+ ".len;

    const result = (try lspRenameEditsAtCursorAlloc(allocator, source, cursor_a, "b")) orelse return error.TestExpectedEqual;
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 3), result.edits.len);

    var starts = [_]usize{0} ** 3;
    var saw_qualified = false;

    for (result.edits, 0..) |edit, idx| {
        const start_byte = lspByteIndexFromPositionUtf16(source, edit.range.start) orelse return error.TestExpectedEqual;
        const end_byte = lspByteIndexFromPositionUtf16(source, edit.range.end) orelse return error.TestExpectedEqual;
        const before = source[start_byte..end_byte];

        starts[idx] = start_byte;

        if (std.mem.indexOfScalar(u8, before, '/') != null) {
            saw_qualified = true;
            try std.testing.expectEqualStrings("foo/a", before);
            try std.testing.expectEqualStrings("foo/b", edit.newText);
        } else {
            try std.testing.expectEqualStrings("a", before);
            try std.testing.expectEqualStrings("b", edit.newText);
        }
    }

    try std.testing.expect(saw_qualified);

    std.mem.sort(usize, starts[0..], {}, struct {
        fn lessThan(_: void, a: usize, b: usize) bool {
            return a < b;
        }
    }.lessThan);

    const def_a = std.mem.indexOfPos(u8, source, 0, "(def! a 1)") orelse return error.TestExpectedEqual;
    const def_a_start = def_a + "(def! ".len;
    const qualified_a_start = std.mem.indexOfPos(u8, source, 0, "foo/a") orelse return error.TestExpectedEqual;

    const expected = [_]usize{ def_a_start, cursor_a, qualified_a_start };
    try std.testing.expectEqualSlices(usize, expected[0..], starts[0..]);
}

test "findDefinitionSpanAtCursor matches promised visibility rules" {
    const allocator = std.testing.allocator;

    {
        const source = "(let* [x x] x)";
        var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, source);
        defer {
            for (parsed.forms) |*form| form.deinit(allocator);
            allocator.free(parsed.forms);
            parsed.source_map.deinit(allocator);
        }

        const init_x = std.mem.indexOfPos(u8, source, 0, "[x x]") orelse return error.TestExpectedEqual;
        const cursor_init = init_x + "[x ".len;
        try std.testing.expectEqual(@as(?zsh_lisp.lisp.Span, null), try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_init));

        const body_x = std.mem.lastIndexOfScalar(u8, source, 'x') orelse return error.TestExpectedEqual;
        const cursor_body = body_x;
        const body_span = (try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, cursor_body)) orelse return error.TestExpectedEqual;
        try std.testing.expectEqualStrings("x", source[body_span.start..body_span.end]);
    }

    {
        const source = "(def! f ((fn* [] f)))";
        var parsed = try zsh_lisp.lisp.readAllWithSourceMap(allocator, source);
        defer {
            for (parsed.forms) |*form| form.deinit(allocator);
            allocator.free(parsed.forms);
            parsed.source_map.deinit(allocator);
        }

        const inner_f = std.mem.lastIndexOfScalar(u8, source, 'f') orelse return error.TestExpectedEqual;
        try std.testing.expectEqual(@as(?zsh_lisp.lisp.Span, null), try findDefinitionSpanAtCursor(allocator, parsed.forms, &parsed.source_map, inner_f));
    }
}

test "stripShebang removes the first line when present" {
    const source =
        \\#!/usr/bin/env zsh-lisp
        \\(+ 1 2)
    ;
    const stripped = shebang.stripShebang(source);
    try std.testing.expectEqualStrings("(+ 1 2)", stripped);
}

test "repl remembers last values and last error" {
    const allocator = std.testing.allocator;

    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    try replInitInspectBindings(env);

    replRememberValue(allocator, env, .{ .integer = 1 });
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*1*") orelse return error.TestExpectedEqual, .{ .integer = 1 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*2*") orelse return error.TestExpectedEqual, .nil));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*3*") orelse return error.TestExpectedEqual, .nil));

    replRememberValue(allocator, env, .{ .integer = 2 });
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*1*") orelse return error.TestExpectedEqual, .{ .integer = 2 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*2*") orelse return error.TestExpectedEqual, .{ .integer = 1 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*3*") orelse return error.TestExpectedEqual, .nil));

    replRememberValue(allocator, env, .{ .integer = 3 });
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*1*") orelse return error.TestExpectedEqual, .{ .integer = 3 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*2*") orelse return error.TestExpectedEqual, .{ .integer = 2 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*3*") orelse return error.TestExpectedEqual, .{ .integer = 1 }));

    replRememberValue(allocator, env, .{ .integer = 4 });
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*1*") orelse return error.TestExpectedEqual, .{ .integer = 4 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*2*") orelse return error.TestExpectedEqual, .{ .integer = 3 }));
    try std.testing.expect(zsh_lisp.lisp.Value.eql(env.get("*3*") orelse return error.TestExpectedEqual, .{ .integer = 2 }));

    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const symbol_name = try allocator.dupe(u8, "nope");
    var form: zsh_lisp.lisp.Value = .{ .symbol = symbol_name };
    defer form.deinit(allocator);

    _ = zsh_lisp.lisp.eval(allocator, env, form) catch |err| {
        replRememberError(allocator, env, &stderr_alloc.writer, err);
        const e_value = env.get("*e*") orelse return error.TestExpectedEqual;

        const map_entries = switch (e_value) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };

        var err_name: ?[]const u8 = null;
        var message: ?[]const u8 = null;
        var trace: ?[]const zsh_lisp.lisp.Value = null;

        for (map_entries) |entry| {
            const key = switch (entry.key) {
                .keyword => |k| k,
                else => continue,
            };
            if (std.mem.eql(u8, key, "error")) {
                err_name = switch (entry.value) {
                    .string => |s| s,
                    else => null,
                };
            } else if (std.mem.eql(u8, key, "message")) {
                message = switch (entry.value) {
                    .string => |s| s,
                    else => null,
                };
            } else if (std.mem.eql(u8, key, "trace")) {
                trace = switch (entry.value) {
                    .vector => |items| items,
                    else => null,
                };
            }
        }

        try std.testing.expectEqualStrings("UnboundSymbol", err_name orelse return error.TestExpectedEqual);
        const msg = message orelse return error.TestExpectedEqual;
        try std.testing.expect(std.mem.indexOf(u8, msg, "Unbound symbol") != null);
        try std.testing.expect(std.mem.indexOf(u8, stderr_alloc.written(), "Unbound symbol") != null);

        const trace_items = trace orelse return error.TestExpectedEqual;
        try std.testing.expect(trace_items.len > 0);

        const frame_map = switch (trace_items[0]) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };
        var label: ?[]const u8 = null;
        for (frame_map) |entry| {
            const key = switch (entry.key) {
                .keyword => |k| k,
                else => continue,
            };
            if (!std.mem.eql(u8, key, "label")) continue;
            label = switch (entry.value) {
                .string => |s| s,
                else => null,
            };
        }
        try std.testing.expectEqualStrings("nope", label orelse return error.TestExpectedEqual);
        return;
    };

    return error.TestExpectedEqual;
}

test "shell mode , prefix parses Lisp source" {
    try std.testing.expectEqualStrings("(+ 1 2)", replLispCommand(", (+ 1 2)") orelse return error.TestExpectedEqual);
    try std.testing.expectEqualStrings("(+ 1 2)", replLispCommand(",(+ 1 2)") orelse return error.TestExpectedEqual);
    try std.testing.expectEqualStrings("", replLispCommand(",") orelse return error.TestExpectedEqual);
    try std.testing.expectEqual(@as(?[]const u8, null), replLispCommand(":sh echo hi"));
}

test "repl :sh parses and runs shell exec" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    try std.testing.expectEqualStrings("echo hi", replShellCommand(":sh echo hi") orelse return error.TestExpectedEqual);
    try std.testing.expectEqual(@as(?[]const u8, null), replShellCommand(":shell echo hi"));
    try std.testing.expectEqual(@as(?[]const u8, null), replShellCommand(":shx echo hi"));

    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    var form = try replShellExecFormOwned(allocator, "HELLO", null, &[_]ShellEnvDeltaEntry{}, .{ .shell_bin = "/bin/echo" });
    defer form.deinit(allocator);

    const list_items = switch (form) {
        .list => |items| items,
        else => return error.TestExpectedEqual,
    };

    const options_entries = switch (list_items[1]) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };

    for (options_entries) |*entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (!std.mem.eql(u8, key, "stdio")) continue;

        entry.value.deinit(allocator);
        entry.value = .{ .keyword = try allocator.dupe(u8, "capture") };
    }

    var out = try zsh_lisp.lisp.eval(allocator, env, form);
    defer out.deinit(allocator);

    const map_entries = switch (out) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };

    var exit_code: ?i64 = null;
    var stdout_text: ?[]const u8 = null;

    for (map_entries) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (std.mem.eql(u8, key, "exit")) {
            exit_code = switch (entry.value) {
                .integer => |v| v,
                else => null,
            };
        } else if (std.mem.eql(u8, key, "out")) {
            stdout_text = switch (entry.value) {
                .string => |s| s,
                else => null,
            };
        }
    }

    try std.testing.expectEqual(@as(i64, 0), exit_code orelse return error.TestExpectedEqual);
    try std.testing.expectEqualStrings("-f -o pipefail -c HELLO zsh-lisp\n", stdout_text orelse return error.TestExpectedEqual);
}

test "repl shell exec form supports bash backend and shell-rc" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    const env = try zsh_lisp.lisp.initCoreEnv(allocator);
    defer env.teardown();

    const cases = [_]struct {
        exec: ShellExecConfig,
        expected_stdout: []const u8,
    }{
        .{
            .exec = .{
                .shell_backend_kind = .bash,
                .shell_bin = "/bin/echo",
            },
            .expected_stdout = "--noprofile --norc -o pipefail -c HELLO zsh-lisp\n",
        },
        .{
            .exec = .{
                .shell_backend_kind = .bash,
                .shell_bin = "/bin/echo",
                .shell_rc = true,
            },
            .expected_stdout = "-o pipefail -c HELLO zsh-lisp\n",
        },
    };

    for (cases) |case| {
        var form = try replShellExecFormOwned(allocator, "HELLO", null, &[_]ShellEnvDeltaEntry{}, case.exec);
        defer form.deinit(allocator);

        const list_items = switch (form) {
            .list => |items| items,
            else => return error.TestExpectedEqual,
        };

        const options_entries = switch (list_items[1]) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };

        for (options_entries) |*entry| {
            const key = switch (entry.key) {
                .keyword => |kw| kw,
                else => continue,
            };
            if (!std.mem.eql(u8, key, "stdio")) continue;

            entry.value.deinit(allocator);
            entry.value = .{ .keyword = try allocator.dupe(u8, "capture") };
        }

        var out = try zsh_lisp.lisp.eval(allocator, env, form);
        defer out.deinit(allocator);

        const map_entries = switch (out) {
            .map => |entries| entries,
            else => return error.TestExpectedEqual,
        };

        var stdout_text: ?[]const u8 = null;
        for (map_entries) |entry| {
            const key = switch (entry.key) {
                .keyword => |kw| kw,
                else => continue,
            };
            if (!std.mem.eql(u8, key, "out")) continue;

            stdout_text = switch (entry.value) {
                .string => |s| s,
                else => null,
            };
        }

        try std.testing.expectEqualStrings(case.expected_stdout, stdout_text orelse return error.TestExpectedEqual);
    }
}

test "shellWrapCmdlineCaptureStateAlloc appends PWD and env capture and preserves status" {
    const allocator = std.testing.allocator;

    const cmdline = "echo hi # trailing comment";
    const wrapped = try shellWrapCmdlineCaptureStateAlloc(allocator, cmdline, "/tmp/zsh-lisp-pwd", "/tmp/zsh-lisp-env");
    defer allocator.free(wrapped);

    try std.testing.expect(std.mem.indexOf(u8, wrapped, "st=$?") != null);
    try std.testing.expect(std.mem.indexOf(u8, wrapped, "exit $st") != null);
    try std.testing.expect(std.mem.indexOf(u8, wrapped, "# trailing comment\nst=$?") != null);
    try std.testing.expect(std.mem.indexOf(u8, wrapped, "command env >|") != null);
}

test "shellComputeEnvDeltaAlloc computes set/unset deltas and filters session vars" {
    const allocator = std.testing.allocator;

    var base_env = std.process.EnvMap.init(allocator);
    defer base_env.deinit();
    try base_env.put("FOO", "orig");
    try base_env.put("BAR", "same");
    try base_env.put("BAZ", "gone");
    try base_env.put("SHLVL", "1");
    try base_env.put("PWD", "/base");

    const env_output =
        \\FOO=changed
        \\BAR=same
        \\NEW=val
        \\SHLVL=999
        \\PWD=/tmp
        \\_=ignore
        \\
    ;

    const delta = try shellComputeEnvDeltaAlloc(allocator, allocator, &base_env, env_output);
    defer shellEnvDeltaDeinit(allocator, delta);

    var found_foo = false;
    var found_new = false;
    var found_baz_unset = false;
    for (delta) |entry| {
        if (std.mem.eql(u8, entry.key, "FOO")) {
            try std.testing.expectEqualStrings("changed", entry.value orelse return error.TestExpectedEqual);
            found_foo = true;
        } else if (std.mem.eql(u8, entry.key, "NEW")) {
            try std.testing.expectEqualStrings("val", entry.value orelse return error.TestExpectedEqual);
            found_new = true;
        } else if (std.mem.eql(u8, entry.key, "BAZ")) {
            try std.testing.expect(entry.value == null);
            found_baz_unset = true;
        } else {
            try std.testing.expect(!std.mem.eql(u8, entry.key, "BAR"));
            try std.testing.expect(!std.mem.eql(u8, entry.key, "SHLVL"));
            try std.testing.expect(!std.mem.eql(u8, entry.key, "PWD"));
            try std.testing.expect(!std.mem.eql(u8, entry.key, "_"));
        }
    }
    try std.testing.expect(found_foo);
    try std.testing.expect(found_new);
    try std.testing.expect(found_baz_unset);
}

test "replShellExecFormOwned includes :cwd option when provided" {
    const allocator = std.testing.allocator;

    var form = try replShellExecFormOwned(allocator, "echo hi", "/tmp", &[_]ShellEnvDeltaEntry{}, .{});
    defer form.deinit(allocator);

    const list_items = switch (form) {
        .list => |items| items,
        else => return error.TestExpectedEqual,
    };

    const options_entries = switch (list_items[1]) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };

    var found = false;
    for (options_entries) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (!std.mem.eql(u8, key, "cwd")) continue;

        const value = switch (entry.value) {
            .string => |s| s,
            else => return error.TestExpectedEqual,
        };
        try std.testing.expectEqualStrings("/tmp", value);
        found = true;
    }
    try std.testing.expect(found);
}

test "replShellExecFormOwned includes :env option when provided" {
    const allocator = std.testing.allocator;

    const deltas = [_]ShellEnvDeltaEntry{
        .{ .key = "FOO", .value = "bar" },
        .{ .key = "BAZ", .value = null },
    };

    var form = try replShellExecFormOwned(allocator, "echo hi", null, &deltas, .{});
    defer form.deinit(allocator);

    const list_items = switch (form) {
        .list => |items| items,
        else => return error.TestExpectedEqual,
    };

    const options_entries = switch (list_items[1]) {
        .map => |entries| entries,
        else => return error.TestExpectedEqual,
    };

    const env_map = for (options_entries) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (!std.mem.eql(u8, key, "env")) continue;
        break switch (entry.value) {
            .map => |m| m,
            else => return error.TestExpectedEqual,
        };
    } else return error.TestExpectedEqual;

    var found_foo = false;
    var found_baz = false;
    for (env_map) |entry| {
        const key = switch (entry.key) {
            .keyword => |kw| kw,
            else => continue,
        };
        if (std.mem.eql(u8, key, "FOO")) {
            const value = switch (entry.value) {
                .string => |s| s,
                else => return error.TestExpectedEqual,
            };
            try std.testing.expectEqualStrings("bar", value);
            found_foo = true;
        } else if (std.mem.eql(u8, key, "BAZ")) {
            try std.testing.expect(std.meta.activeTag(entry.value) == .nil);
            found_baz = true;
        }
    }
    try std.testing.expect(found_foo);
    try std.testing.expect(found_baz);
}

test "replReadNeedsMoreInput treats incomplete forms as continuations" {
    const allocator = std.testing.allocator;

    {
        const input = "(+ 1";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "\"hello";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "{:a";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "{:a}";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(!replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }

    {
        const input = "(do {:a})";
        var reader = zsh_lisp.lisp.Reader.init(input);
        _ = reader.readNext(allocator) catch |err| {
            try std.testing.expect(!replReadNeedsMoreInput(err, reader.index, input));
            return;
        };
        try std.testing.expect(false);
    }
}

test "repl history persists entries as json lines" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "zsh-lisp-history.jsonl" });
    defer allocator.free(path);

    {
        var history = try History.initWithPath(allocator, path);
        defer history.deinit();

        try history.add("(+ 1 2)");
        try history.add("(do\n  (+ 3 4))");
    }

    {
        var history = try History.initWithPath(allocator, path);
        defer history.deinit();

        try std.testing.expectEqual(@as(usize, 2), history.len());
        try std.testing.expectEqualStrings("(+ 1 2)", history.get(0).?);
        try std.testing.expectEqualStrings("(do\n  (+ 3 4))", history.get(1).?);
    }
}

test "initProject creates a minimal project scaffold" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try initProject(tmp.dir);

    const readme = try tmp.dir.readFileAlloc(allocator, "README.md", 1024 * 1024);
    defer allocator.free(readme);
    try std.testing.expect(std.mem.indexOf(u8, readme, "zsh-lisp run main.zl") != null);

    const gitignore = try tmp.dir.readFileAlloc(allocator, ".gitignore", 1024 * 1024);
    defer allocator.free(gitignore);
    try std.testing.expect(std.mem.indexOf(u8, gitignore, "*.zl.tmp") != null);
    try std.testing.expect(std.mem.indexOf(u8, gitignore, ".zsh-lisp/") != null);

    const ci_yml = try tmp.dir.readFileAlloc(allocator, ".github/workflows/ci.yml", 1024 * 1024);
    defer allocator.free(ci_yml);
    try std.testing.expect(std.mem.indexOf(u8, ci_yml, "zsh-lisp test tests/basic.zl") != null);

    const main_source = try tmp.dir.readFileAlloc(allocator, "main.zl", 1024 * 1024);
    defer allocator.free(main_source);
    try std.testing.expect(std.mem.indexOf(u8, main_source, "(pipe") != null);

    const tests_source = try tmp.dir.readFileAlloc(allocator, "tests/basic.zl", 1024 * 1024);
    defer allocator.free(tests_source);
    try std.testing.expect(std.mem.indexOf(u8, tests_source, "(deftest") != null);

    try std.testing.expectError(error.InitTargetExists, initProject(tmp.dir));
}

test "initKoans creates a koans scaffold" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try initKoans(tmp.dir);

    const readme = try tmp.dir.readFileAlloc(allocator, "koans/README.md", 1024 * 1024);
    defer allocator.free(readme);
    try std.testing.expect(std.mem.indexOf(u8, readme, "Koans are small") != null);

    const basics = try tmp.dir.readFileAlloc(allocator, "koans/01_basics.zl", 1024 * 1024);
    defer allocator.free(basics);
    try std.testing.expect(std.mem.indexOf(u8, basics, "(deftest") != null);

    try std.testing.expectError(error.InitTargetExists, initKoans(tmp.dir));
}

test "install copies the current executable to a bin dir" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("bin");
    const bin_abs = try tmp.dir.realpathAlloc(allocator, "bin");
    defer allocator.free(bin_abs);

    const name = if (builtin.os.tag == .windows) "zsh-lisp-test-install.exe" else "zsh-lisp-test-install";

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "install");
    defer allocator.free(arg1_z);
    const bin_dir_flag_z = try allocator.dupeZ(u8, "--bin-dir");
    defer allocator.free(bin_dir_flag_z);
    const bin_dir_z = try allocator.dupeZ(u8, bin_abs);
    defer allocator.free(bin_dir_z);
    const name_flag_z = try allocator.dupeZ(u8, "--name");
    defer allocator.free(name_flag_z);
    const name_z = try allocator.dupeZ(u8, name);
    defer allocator.free(name_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, bin_dir_flag_z, bin_dir_z, name_flag_z, name_z };

    {
        var stdout_alloc = std.io.Writer.Allocating.init(allocator);
        defer stdout_alloc.deinit();
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const code = runInstallWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 0), code);
        try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "Installed:") != null);
    }

    const dest_rel = try std.fs.path.join(allocator, &.{ "bin", name });
    defer allocator.free(dest_rel);

    const src_path = try std.fs.selfExePathAlloc(allocator);
    defer allocator.free(src_path);
    var src_file = try std.fs.openFileAbsolute(src_path, .{});
    defer src_file.close();
    const src_stat = try src_file.stat();

    var dest_file = try tmp.dir.openFile(dest_rel, .{});
    defer dest_file.close();
    const dest_stat = try dest_file.stat();

    try std.testing.expectEqual(src_stat.size, dest_stat.size);

    {
        var stdout_alloc = std.io.Writer.Allocating.init(allocator);
        defer stdout_alloc.deinit();
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const code = runInstallWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 0), code);
        try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "Installed:") != null);
    }
}

test "install is a no-op when destination matches source" {
    const allocator = std.testing.allocator;

    const src_path = try std.fs.selfExePathAlloc(allocator);
    defer allocator.free(src_path);

    const src_dir = std.fs.path.dirname(src_path) orelse return error.SkipZigTest;
    const src_name = std.fs.path.basename(src_path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "install");
    defer allocator.free(arg1_z);
    const bin_dir_flag_z = try allocator.dupeZ(u8, "--bin-dir");
    defer allocator.free(bin_dir_flag_z);
    const bin_dir_z = try allocator.dupeZ(u8, src_dir);
    defer allocator.free(bin_dir_z);
    const name_flag_z = try allocator.dupeZ(u8, "--name");
    defer allocator.free(name_flag_z);
    const name_z = try allocator.dupeZ(u8, src_name);
    defer allocator.free(name_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, bin_dir_flag_z, bin_dir_z, name_flag_z, name_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runInstallWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "Already installed:") != null);
}

test "updateTargetTripleAlloc matches zig build dist targets" {
    const allocator = std.testing.allocator;

    if (builtin.os.tag != .macos and builtin.os.tag != .linux and builtin.os.tag != .windows) return error.SkipZigTest;
    if (builtin.cpu.arch != .aarch64 and builtin.cpu.arch != .x86_64) return error.SkipZigTest;

    const triple = try updateTargetTripleAlloc(allocator);
    defer allocator.free(triple);

    const expected = switch (builtin.os.tag) {
        .macos => try std.fmt.allocPrint(allocator, "{s}-macos", .{@tagName(builtin.cpu.arch)}),
        .linux => try std.fmt.allocPrint(allocator, "{s}-linux-musl", .{@tagName(builtin.cpu.arch)}),
        .windows => try std.fmt.allocPrint(allocator, "{s}-windows-gnu", .{@tagName(builtin.cpu.arch)}),
        else => unreachable,
    };
    defer allocator.free(expected);

    try std.testing.expectEqualStrings(expected, triple);
}

test "selectGitHubReleaseAssetDownloadUrl finds expected asset" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "assets": [
        \\    { "name": "zsh-lisp-x86_64-macos", "browser_download_url": "https://example.com/a" },
        \\    { "name": "zsh-lisp-aarch64-macos", "browser_download_url": "https://example.com/b" }
        \\  ]
        \\}
    ;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const url = selectGitHubReleaseAssetDownloadUrl(parsed.value, "zsh-lisp-aarch64-macos") orelse {
        try std.testing.expect(false);
        return;
    };
    try std.testing.expectEqualStrings("https://example.com/b", url);
}

test "windowsStagedExeNameAlloc inserts .new before .exe" {
    const allocator = std.testing.allocator;

    const staged = try windowsStagedExeNameAlloc(allocator, "zsh-lisp.exe");
    defer allocator.free(staged);

    try std.testing.expectEqualStrings("zsh-lisp.new.exe", staged);
}

test "deps installs git and path deps and writes deps.lock.zl" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("project");
    try tmp.dir.makePath("repo");
    try tmp.dir.makePath("pathdep");

    try tmp.dir.writeFile(.{
        .sub_path = "repo/lib.zl",
        .data = "(def! from-git 1)\n",
    });
    const repo_abs = try tmp.dir.realpathAlloc(allocator, "repo");
    defer allocator.free(repo_abs);

    {
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        try runCmdExpectOk(allocator, &stderr_alloc.writer, repo_abs, &[_][]const u8{ "git", "init", "--quiet" });
        try runCmdExpectOk(allocator, &stderr_alloc.writer, repo_abs, &[_][]const u8{ "git", "config", "user.email", "test@example.com" });
        try runCmdExpectOk(allocator, &stderr_alloc.writer, repo_abs, &[_][]const u8{ "git", "config", "user.name", "Test" });
        try runCmdExpectOk(allocator, &stderr_alloc.writer, repo_abs, &[_][]const u8{ "git", "add", "lib.zl" });
        try runCmdExpectOk(allocator, &stderr_alloc.writer, repo_abs, &[_][]const u8{ "git", "commit", "--quiet", "-m", "init" });
    }

    try tmp.dir.writeFile(.{
        .sub_path = "pathdep/lib.zl",
        .data = "(def! from-path 2)\n",
    });
    const pathdep_abs = try tmp.dir.realpathAlloc(allocator, "pathdep");
    defer allocator.free(pathdep_abs);

    const deps_source = try std.fmt.allocPrint(
        allocator,
        "{{:deps {{\"foo\" {{:git \"{s}\"}} \"bar\" {{:path \"{s}\"}}}}}}\n",
        .{ repo_abs, pathdep_abs },
    );
    defer allocator.free(deps_source);
    try tmp.dir.writeFile(.{ .sub_path = "project/deps.zl", .data = deps_source });

    const project_abs = try tmp.dir.realpathAlloc(allocator, "project");
    defer allocator.free(project_abs);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "deps");
    defer allocator.free(arg1_z);
    const dir_flag_z = try allocator.dupeZ(u8, "--dir");
    defer allocator.free(dir_flag_z);
    const project_z = try allocator.dupeZ(u8, project_abs);
    defer allocator.free(project_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, dir_flag_z, project_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runDepsWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "Wrote deps.lock.zl") != null);

    var project_dir = try std.fs.openDirAbsolute(project_abs, .{});
    defer project_dir.close();

    const lock = try project_dir.readFileAlloc(allocator, "deps.lock.zl", 1024 * 1024);
    defer allocator.free(lock);
    try std.testing.expect(std.mem.indexOf(u8, lock, ":deps") != null);
    try std.testing.expect(std.mem.indexOf(u8, lock, ":git") != null);
    try std.testing.expect(std.mem.indexOf(u8, lock, ":rev") != null);
    try std.testing.expect(std.mem.indexOf(u8, lock, ":path") != null);

    const git_lib = try project_dir.readFileAlloc(allocator, ".zsh-lisp/deps/foo/lib.zl", 1024 * 1024);
    defer allocator.free(git_lib);
    try std.testing.expect(std.mem.indexOf(u8, git_lib, "from-git") != null);

    const path_lib = try project_dir.readFileAlloc(allocator, ".zsh-lisp/deps/bar/lib.zl", 1024 * 1024);
    defer allocator.free(path_lib);
    try std.testing.expect(std.mem.indexOf(u8, path_lib, "from-path") != null);
}

test "dap runs a script, captures output, and reports a stack trace on error" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("project");
    try tmp.dir.writeFile(.{
        .sub_path = "project/main.zl",
        .data =
        \\(do
        \\  (println "hello")
        \\  (exec {:stdio :inherit} "/bin/sh" "-c" "echo world; exit 1"))
        \\
        ,
    });

    const script_abs = try tmp.dir.realpathAlloc(allocator, "project/main.zl");
    defer allocator.free(script_abs);

    var input = std.array_list.Managed(u8).init(allocator);
    defer input.deinit();

    const w = input.writer();

    const init_req = "{\"seq\":1,\"type\":\"request\",\"command\":\"initialize\",\"arguments\":{}}";
    try w.print("Content-Length: {d}\r\n\r\n{s}", .{ init_req.len, init_req });

    const launch_req = try std.fmt.allocPrint(
        allocator,
        "{{\"seq\":2,\"type\":\"request\",\"command\":\"launch\",\"arguments\":{{\"program\":\"{s}\",\"args\":[],\"trace\":false}}}}",
        .{script_abs},
    );
    defer allocator.free(launch_req);
    try w.print("Content-Length: {d}\r\n\r\n{s}", .{ launch_req.len, launch_req });

    const config_req = "{\"seq\":3,\"type\":\"request\",\"command\":\"configurationDone\"}";
    try w.print("Content-Length: {d}\r\n\r\n{s}", .{ config_req.len, config_req });

    const stack_req = "{\"seq\":4,\"type\":\"request\",\"command\":\"stackTrace\",\"arguments\":{}}";
    try w.print("Content-Length: {d}\r\n\r\n{s}", .{ stack_req.len, stack_req });

    const disconnect_req = "{\"seq\":5,\"type\":\"request\",\"command\":\"disconnect\"}";
    try w.print("Content-Length: {d}\r\n\r\n{s}", .{ disconnect_req.len, disconnect_req });

    var stdin_stream = std.io.fixedBufferStream(input.items);
    var stdin_reader = stdin_stream.reader();

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "dap");
    defer allocator.free(arg1_z);
    const args_z = [_][:0]u8{ arg0_z, arg1_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runDapWithIo(allocator, args_z[0..], &stdin_reader, &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);

    var out_stream = std.io.fixedBufferStream(stdout_alloc.written());
    var out_reader = out_stream.reader();

    var saw_initialized = false;
    var saw_output = false;
    var saw_stopped = false;
    var saw_stack_trace = false;

    while (true) {
        const msg = (try readLspMessageAlloc(allocator, &out_reader)) orelse break;
        defer allocator.free(msg);

        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, msg, .{});
        defer parsed.deinit();

        const msg_type = jsonStringField(parsed.value, "type") orelse continue;

        if (std.mem.eql(u8, msg_type, "event")) {
            const event = jsonStringField(parsed.value, "event") orelse continue;

            if (std.mem.eql(u8, event, "initialized")) saw_initialized = true;

            if (std.mem.eql(u8, event, "output")) {
                const body = jsonObjectField(parsed.value, "body") orelse continue;
                const output = jsonStringField(body, "output") orelse continue;
                if (std.mem.indexOf(u8, output, "hello") != null and std.mem.indexOf(u8, output, "world") != null) {
                    saw_output = true;
                }
            }

            if (std.mem.eql(u8, event, "stopped")) saw_stopped = true;
        } else if (std.mem.eql(u8, msg_type, "response")) {
            const command = jsonStringField(parsed.value, "command") orelse continue;

            if (std.mem.eql(u8, command, "stackTrace")) {
                const body = jsonObjectField(parsed.value, "body") orelse continue;
                const frames = jsonArrayField(body, "stackFrames") orelse continue;
                if (frames.len > 0) saw_stack_trace = true;
            }
        }
    }

    try std.testing.expect(saw_initialized);
    try std.testing.expect(saw_output);
    try std.testing.expect(saw_stopped);
    try std.testing.expect(saw_stack_trace);
}

test "cache shows cache locations and clears parse cache by default" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("project/.zsh-lisp/cache/parse");
    try tmp.dir.makePath("project/.zsh-lisp/deps/foo");
    try tmp.dir.writeFile(.{ .sub_path = "project/.zsh-lisp/cache/parse/a.zlpc", .data = "x" });

    const project_abs = try tmp.dir.realpathAlloc(allocator, "project");
    defer allocator.free(project_abs);

    {
        const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
        defer allocator.free(arg0_z);
        const arg1_z = try allocator.dupeZ(u8, "cache");
        defer allocator.free(arg1_z);
        const dir_flag_z = try allocator.dupeZ(u8, "--dir");
        defer allocator.free(dir_flag_z);
        const project_z = try allocator.dupeZ(u8, project_abs);
        defer allocator.free(project_z);

        const args_z = [_][:0]u8{ arg0_z, arg1_z, dir_flag_z, project_z };

        var stdout_alloc = std.io.Writer.Allocating.init(allocator);
        defer stdout_alloc.deinit();
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const code = runCacheWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 0), code);

        const out = stdout_alloc.written();
        try std.testing.expect(std.mem.indexOf(u8, out, "parse-cache: present\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "deps-dir: present\n") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "deps-lock: missing\n") != null);
    }

    {
        const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
        defer allocator.free(arg0_z);
        const arg1_z = try allocator.dupeZ(u8, "cache");
        defer allocator.free(arg1_z);
        const clear_z = try allocator.dupeZ(u8, "clear");
        defer allocator.free(clear_z);
        const dir_flag_z = try allocator.dupeZ(u8, "--dir");
        defer allocator.free(dir_flag_z);
        const project_z = try allocator.dupeZ(u8, project_abs);
        defer allocator.free(project_z);

        const args_z = [_][:0]u8{ arg0_z, arg1_z, clear_z, dir_flag_z, project_z };

        var stdout_alloc = std.io.Writer.Allocating.init(allocator);
        defer stdout_alloc.deinit();
        var stderr_alloc = std.io.Writer.Allocating.init(allocator);
        defer stderr_alloc.deinit();

        const code = runCacheWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
        try std.testing.expectEqual(@as(u8, 0), code);
    }

    var project_dir = try std.fs.openDirAbsolute(project_abs, .{});
    defer project_dir.close();

    try std.testing.expectError(error.FileNotFound, project_dir.openDir(".zsh-lisp/cache", .{}));
    var deps_dir = try project_dir.openDir(".zsh-lisp/deps", .{});
    deps_dir.close();
}

test "cache clear is idempotent when caches are missing" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("project");

    const project_abs = try tmp.dir.realpathAlloc(allocator, "project");
    defer allocator.free(project_abs);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "cache");
    defer allocator.free(arg1_z);
    const clear_z = try allocator.dupeZ(u8, "clear");
    defer allocator.free(clear_z);
    const dir_flag_z = try allocator.dupeZ(u8, "--dir");
    defer allocator.free(dir_flag_z);
    const project_z = try allocator.dupeZ(u8, project_abs);
    defer allocator.free(project_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, clear_z, dir_flag_z, project_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runCacheWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);

    var project_dir = try std.fs.openDirAbsolute(project_abs, .{});
    defer project_dir.close();

    try std.testing.expectError(error.FileNotFound, project_dir.openDir(".zsh-lisp", .{}));
}

test "cache clear --all removes .zsh-lisp" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("project/.zsh-lisp/cache/parse");
    try tmp.dir.makePath("project/.zsh-lisp/deps/foo");
    try tmp.dir.writeFile(.{ .sub_path = "project/.zsh-lisp/cache/parse/a.zlpc", .data = "x" });

    const project_abs = try tmp.dir.realpathAlloc(allocator, "project");
    defer allocator.free(project_abs);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "cache");
    defer allocator.free(arg1_z);
    const clear_z = try allocator.dupeZ(u8, "clear");
    defer allocator.free(clear_z);
    const all_z = try allocator.dupeZ(u8, "--all");
    defer allocator.free(all_z);
    const dir_flag_z = try allocator.dupeZ(u8, "--dir");
    defer allocator.free(dir_flag_z);
    const project_z = try allocator.dupeZ(u8, project_abs);
    defer allocator.free(project_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, clear_z, all_z, dir_flag_z, project_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runCacheWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);

    var project_dir = try std.fs.openDirAbsolute(project_abs, .{});
    defer project_dir.close();

    try std.testing.expectError(error.FileNotFound, project_dir.openDir(".zsh-lisp", .{}));
}

test "test --json prints a JSON summary" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    {
        var file = try tmp.dir.createFile("basic.zl", .{});
        defer file.close();
        try file.writeAll("(deftest ok (is true))\n");
    }

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "basic.zl" });
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "test");
    defer allocator.free(arg1_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);
    const json_z = try allocator.dupeZ(u8, "--json");
    defer allocator.free(json_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z, json_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runTestWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);
    try std.testing.expectEqualStrings("{\"total\":1,\"passed\":1,\"failed\":0,\"failures\":[]}\n", stdout_alloc.written());
}

test "test --json returns a non-zero exit code on failures" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    {
        var file = try tmp.dir.createFile("basic.zl", .{});
        defer file.close();
        try file.writeAll("(deftest bad (is (= 1 2)))\n");
    }

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "basic.zl" });
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "test");
    defer allocator.free(arg1_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);
    const json_z = try allocator.dupeZ(u8, "--json");
    defer allocator.free(json_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z, json_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runTestWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 1), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"failed\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"name\":\"bad\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "\"error\":\"AssertionFailed\"") != null);
}

test "test --junit prints a JUnit XML report" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    {
        var file = try tmp.dir.createFile("basic.zl", .{});
        defer file.close();
        try file.writeAll(
            \\(deftest ok (is true))
            \\(deftest bad (is (= 1 2)))
            \\
        );
    }

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "basic.zl" });
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "test");
    defer allocator.free(arg1_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);
    const junit_z = try allocator.dupeZ(u8, "--junit");
    defer allocator.free(junit_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z, junit_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runTestWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 1), code);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "<testsuites") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "<testcase name=\"ok\"/>") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "<testcase name=\"bad\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_alloc.written(), "<failure message=\"AssertionFailed\"") != null);
}

test "test --update-snapshots writes snapshot files" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    {
        var file = try tmp.dir.createFile("basic.zl", .{});
        defer file.close();
        try file.writeAll("(deftest snap (snapshot :answer 42))\n");
    }

    const path = try std.fs.path.join(allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "basic.zl" });
    defer allocator.free(path);

    const arg0_z = try allocator.dupeZ(u8, "zsh-lisp");
    defer allocator.free(arg0_z);
    const arg1_z = try allocator.dupeZ(u8, "test");
    defer allocator.free(arg1_z);
    const path_z = try allocator.dupeZ(u8, path);
    defer allocator.free(path_z);
    const update_z = try allocator.dupeZ(u8, "--update-snapshots");
    defer allocator.free(update_z);

    const args_z = [_][:0]u8{ arg0_z, arg1_z, path_z, update_z };

    var stdout_alloc = std.io.Writer.Allocating.init(allocator);
    defer stdout_alloc.deinit();
    var stderr_alloc = std.io.Writer.Allocating.init(allocator);
    defer stderr_alloc.deinit();

    const code = runTestWithIo(allocator, args_z[0..], &stdout_alloc.writer, &stderr_alloc.writer);
    try std.testing.expectEqual(@as(u8, 0), code);

    const snapshot_contents = try tmp.dir.readFileAlloc(allocator, "__snapshots__/basic.snap.zl", 1024 * 1024);
    defer allocator.free(snapshot_contents);
    try std.testing.expectEqualStrings("{\n  :answer 42\n}\n", snapshot_contents);
}

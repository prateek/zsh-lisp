# Experiment: zsh-lisp

## Goal

Build a modern Lisp designed for shell automation that exposes zsh power with Lisp ergonomics, strong tooling, and performance.

## Where to look first

- See `references/index.md` for the inventory of repos, links, and notes.
- See `PRD.md` for the product requirements draft.
- Cloned repos live under `references/repos/` and are ignored by git.

## Build & test

- Toolchain: Zig 0.15.2 (pinned in `.tool-versions`; minimum in `build.zig.zon` `.minimum_zig_version`)
- Build: `zig build` (outputs `zig-out/bin/zsh-lisp`)
- Install (copy binary into a bin dir): `zig-out/bin/zsh-lisp install` (defaults to `$XDG_BIN_HOME`, else `$HOME/.local/bin`; override with `--bin-dir <dir>`)
- Test: `zig build test`
- Tip: run both `zig build` and `zig build test` (tests may pass even if `src/main.zig` doesn’t compile; CI runs both).
- Dist (release artifacts): `zig build dist` (writes `zig-out/dist/<target>/zsh-lisp[.exe]`)
- CI (GitHub Actions): `.github/workflows/ci.yml` runs `zig fmt --check build.zig build.zig.zon src`, `zig build`, `zig build test` (installs `zsh` on ubuntu-latest).
- Run (via build): `zig build run -- exec -- /bin/echo hi`
- Run zsh commandlines (pipelines/globs): `zig build run -- exec --shell -- 'echo hello | sed s/hello/world/'`
- CLI scaffolds can embed templates with `@embedFile("assets/...")` under `src/` (see `src/assets/koans/`).
- Shell-mode exec backend is selectable: `--shell-backend zsh|bash` (CLI) or `:shell-backend :zsh|:bash` with `:shell true` (Lisp).
- Shell-mode exec enables `pipefail` by default (zsh: `zsh -f -o pipefail -c ...`; bash: `bash --noprofile --norc -o pipefail -c ...`), so pipeline exit reflects failures.
- Shell-mode exec defaults to no startup files; use `--shell-rc` (CLI) or `:shell-rc true` with `:shell true` (Lisp) to allow reading startup files (zsh: omits `-f`; bash: omits `--noprofile --norc`).
- Shell-mode exec can override the shell executable: `--shell-bin <path>` (CLI) or `:shell-bin "<path>"` with `:shell true` (Lisp). For tests without zsh: `(exec {:shell true :shell-bin "/bin/echo"} "HELLO")`.
- Background processes: `(exec {:detach true :stdio :inherit|:ignore} ...)` returns `{:pid ... :duration-ms ...}` and reaps in a detached waiter thread (avoids zombies); unsupported on Windows / single-threaded builds.
- `zsh-lisp shell` persists session state by capturing `$PWD` and `command env` to temp files and applying `:cwd` + `:env` deltas on the next command; filter `SHLVL`, `PWD`, and `_` to avoid per-command drift when spawning a new shell per line.
- Run language server (LSP over stdio): `zig build run -- lsp`
- Run debug adapter (DAP over stdio): `zig build run -- dap`
- Run playground (local web UI): `zig build run -- playground --port 0`
- Note: stdio protocol servers (LSP/DAP) use stdout for messages; use `zsh_lisp.lisp.setExecPipeProtocolMode(true)` when evaluating code under the server so `exec`/`pipe` don’t inherit stdout/stderr (prevents corrupting the protocol stream).
- Run benchmarks (JSON): `zig build run -- bench` (tune with `--startup-iters <n>`, `--eval-iters <n>`, `--no-startup`, `--no-eval`; enforce default budgets with `--check` (defaults apply only when no budget flags are provided), override via `--check --max-startup-p95-ms <n> --max-startup-run-p95-ms <n> --max-eval-ns-per-op <n>`)
- VS Code syntax highlighting extension: `mkdir -p ~/.vscode/extensions && ln -s "$(pwd)/editors/vscode" ~/.vscode/extensions/zsh-lisp`
- LSP best-effort parsing for editor buffers: loop `Reader.readNext(...)` and stop on error (instead of `readAll*`) so features can work on incomplete forms.
- LSP `uri` values are `file://` URIs; if you need a filesystem path (e.g. resolving file-relative `load`/`require` in diagnostics), strip `file://` and percent-decode.
- LSP diagnostics locate spans via `SourceMap` using the token slice pointer/len; set `diag.symbol` to an existing token slice (not a constant string) so it can be mapped.
- `SourceMap` keys are token slice pointer/len, so cloning token strings breaks span lookup; if you clone forms (e.g. `Lambda.create` cloning bodies), propagate spans from the original token slice to the cloned slice (see `src/lisp/errors.zig` `propagateSpanForClone`, called from `Value.clone`).
- CLI diagnostics with spans (e.g. `zsh-lisp check`): parse with `readAllWithSourceMapCached` on `shebang.splitShebang(source).rest` (use an absolute path as the cache key) and add the shebang `base_offset` when computing `path:line:col`.
- Parse cache (`.zsh-lisp/cache/parse/*.zlpc`) stores file metadata (size/mtime/shebang base_offset); `run`/`load`/`require` can evaluate from cache without reading source bytes, and stack trace locations are computed by reading the file on error when needed.
- Parse-cache no-copy mode: `readAllWithSourceMapCachedNoCopy` / `readCacheForFileNoCopyAlloc` borrow token slices from cache bytes (use an arena allocator); `run` enables this for nested `load`/`require` via `zsh_lisp.lisp.setParseCacheBorrowTokens(true)`.
- Parse-cache compiled mode: `readAllWithSourceMapCachedNoCopyCompiled` / `readCacheForFileNoCopyCompiledAlloc` can return cached compiled top-level forms (stored in `.zlpc`) so `run`/`load`/`require` can skip per-run compilation (use `evalCompiledForms`).
- `SourceMap` is mutated during `Value.clone` span propagation (`propagateSpanForClone` calls `source_map.put(allocator, ...)`), so parsing/caching and eval should use a consistent allocator when spans matter (avoid growing the map with a different allocator).
- When adding a new special form: update `evalList` + `isSpecialFormHead` (`src/lisp/eval.zig`) and teach the checker (`src/lisp/check.zig`) so `check`/LSP don’t flag it as unbound.
- When adding a new special form: also update the compiled-eval path (`compileListKind` / `evalCompiledList`) in `src/lisp/eval.zig` (lambda bodies run through cached compiled IR).
- When adding a new special form: also update LSP completion/hover lists in `src/main.zig` (`addStaticCompletionCandidates`, `staticHoverMarkdownForSymbol`) so editors can discover it.
- When adding a new core builtin: update `initCoreEnv` (`src/lisp/eval.zig`), checker core symbols (`src/lisp/check.zig` `Scope.defineCore`), and LSP completion/hover lists in `src/main.zig`.
- Core prelude lives in `src/assets/prelude.zl` (embedded + loaded in `initCoreEnv`); exported helpers are surfaced via `resolvePreludeSymbol` (avoid unqualified bindings that would shadow ns-qualified macros).
- Zsh: `status` is a read-only special parameter; avoid `status=...` in `--shell` snippets/tests (use `st`/`code` instead).
- Lisp can run zsh commandlines: `(exec {:shell true} "echo hello | sed 's/hello/world/'")`
- `exec` capture is capped by default; override with `zig build run -- exec --max-output-bytes 2000000 -- <cmd> ...` or `(exec {:max-output-bytes 2000000} <cmd> ...)`.
- Run a Lisp script: `zig build run -- run <file>` (shebang `#!...` line is ignored)
- Script args in `run` are available as `*args*`; pass them via `zig build run -- run <file> -- <args...>`
- File-relative loading: `load`/`require` resolve relative paths against the current script/test file’s directory (and nested `load`/`require` update it while evaluating the loaded file).
- Project deps: `zsh-lisp deps [--dir <dir>]` syncs `deps.zl` (git/path) into `.zsh-lisp/deps/` and writes `deps.lock.zl`; `load`/`require` can resolve paths under `.zsh-lisp/deps/`.
- Run Lisp tests: `zig build run -- test <file>`
- Focus Lisp tests: `zig build run -- test <file> --filter <substring>`
- Machine-readable test reports: `zig build run -- test <file> --json` (JSON) or `zig build run -- test <file> --junit > report.xml` (JUnit XML).
- Snapshot tests: use `(snapshot :key <expr>)`; update snapshot files with `zig build run -- test <file> --update-snapshots` (writes `__snapshots__/*.snap.zl`).
- Language: `def!` inside `fn*` defines in the call env (won’t mutate an outer/global var); use `set!` to update an existing binding.
- Formatter prints to stdout; use `zsh-lisp fmt --write <file>` for in-place formatting and `zsh-lisp fmt --check <file>` for CI checks.
- Formatter does not preserve `;` comments; it refuses by default, but `zsh-lisp fmt --drop-comments` formats while dropping comments.
- `fmt` can default `--drop-comments` via `.zsh-lisp/config.zl` (walks up parent dirs) with `{:fmt {:drop-comments true}}`; disable with `--no-config`.
- Zig unit tests: use `zig build test` (direct `zig test src/lisp/*.zig` fails on Zig 0.15+ due to imports outside the module path, e.g. `src/lisp/errors.zig` importing `../shebang.zig`).
- Zig 0.15 treats “local variable is never mutated” as an error; prefer `const` for temporaries.
- Zig 0.15 treats unused function parameters as an error; remove them or rename to `_`.
- Zig 0.15: avoid `_ = param;` if you still use `param` later (errors with “pointless discard of function parameter”).
- Zig: in `catch` expressions returning a tagged union, use an explicit typed union literal (e.g. `child.wait() catch std.process.Child.Term{ .Unknown = 0 }`).
- `Env.replaceOwned(name, value)` replaces a binding without cloning and returns the previous `Value` (caller must `deinit` it).
- Ref-count cycles: avoid storing a lambda in the same `Env` it captures; `let*` uses an env chain (store each binding in a new child env) to prevent leaks.
- Zig: if you need `errdefer value.deinit(allocator)`, the value must be `var` (since `deinit` takes `*Value`).
- Zig 0.15 errors on name shadowing; avoid reusing top-level names in nested scopes (e.g. prefer `builtin_mod` over `builtin`).
- Zig 0.15: if you hit `comptime-only type 'comptime_int' depends on runtime control flow`, cast `if` branches to a runtime int type (e.g. `const n: usize = if (cond) 2 else 0`).
- Zig 0.15 `std.ArrayList` has no `.init`; use `std.array_list.Managed(T).init(allocator)` (or the new unmanaged API with `std.ArrayList(T).empty` + allocator args).
- Zig: `if (maybe_dir) |dir| { ... }` captures `dir` as `const`; to call methods requiring `*std.fs.Dir` (like `close()`), use `var tmp = dir; defer tmp.close();`.
- Zig fs: for temp/sidecar files, prefer `std.fs.File.CreateFlags{ .exclusive = true, .mode = if (builtin.os.tag == .windows) 0 else 0o600 }` to avoid collisions and keep them private.
- Zig std I/O: `std.fs.File.writer()` is positional; for append-style writes use `file.writerStreaming(&buf)` (or keep a single Writer) so you don’t keep writing at offset 0.
- Zig std I/O: `std.fs.File.Writer` has no `.flush()`; use `writer.interface.flush()` (or flush via a `*std.io.Writer`).
- Trace events (`:trace`) write to the trace writer (`zsh_lisp.lisp.setTraceWriter`); `setStderrWriter` doesn’t affect it (default: process stderr).
- Zig time: use `std.Thread.sleep(<ns>)` for sleeps (Zig 0.15 has no `std.time.sleep`).
- Zig random: for deterministic tests use `var prng = std.Random.DefaultPrng.init(std.testing.random_seed); const random = prng.random();`.
- Zig 0.15 `std.fmt`: `fmtSliceHexLower` doesn’t exist; use `std.fmt.bytesToHex(<bytes>, .lower)` for hex encoding.
- Zig format strings: escape literal `{`/`}` in `std.fmt.allocPrint` with `{{`/`}}` (easy to hit when embedding Lisp maps like `{:stdio :capture}` in test strings).
- Zig JSON: `std.json.Stringify.value(...)` expects a `*std.Io.Writer`; for test capture use `var out = std.io.Writer.Allocating.init(allocator); defer out.deinit();` then pass `&out.writer` and assert on `out.written()`.
- Zig `std.io.Writer.Allocating` has no `.reset()`; to clear captured output, `deinit()` and re-`init(allocator)` (or create a new instance).
- Zig JSON: `std.json.ParseOptions.duplicate_field_behavior` defaults to `."error"`; use `.use_last` for “last-wins” parsing when desired.
- LSP JSON: when a response needs runtime/dynamic object keys (e.g. `WorkspaceEdit.changes` mapping `uri` → edits), implement `jsonStringify` and call `jws.objectField(uri)` instead of building `std.json.Value`.
- LSP quick-fixes: `textDocument/codeAction` is implemented in `src/main.zig` via `lspCodeActionsAlloc` (adds `{:shell true}` for `suspicious_exec`, and splits simple `suspicious_pipe` stage strings into argv).
- LSP code actions: `LspTextEdit.newText` isn’t owned by the result; prefer constant `newText` (or thread ownership through `LspCodeActionsResult` if allocating).
- Zig modules: if you see `file exists in modules 'root' and 'zsh_lisp'`, you’re importing the same file by path from both `src/main.zig` and the `zsh_lisp` module; export shared helpers from `src/root.zig` and reference them via `zsh_lisp.<helper>` in `src/main.zig`.
- Windows cross-compilation: `std.posix.Sigaction` is `void`; gate `std.posix.*` usage with `if (builtin.os.tag != .windows)`.
- If you hit `unable to resolve inferred error set` (often from mutually-recursive `!void` fns), add an explicit error set like `std.mem.Allocator.Error!void`.
- Zig 0.15: avoid referencing nested types like `Value.BuiltinFn` from other files (can trigger a dependency loop); prefer a local alias like `const BuiltinFn = *const fn (std.mem.Allocator, []const Value) anyerror!Value`.
- When casting from `*anyopaque` back to an aligned pointer type, use `@ptrCast(@alignCast(ptr))` (Zig errors on alignment increases).
- Zig: `std.process.Child.run` accepts `.cwd` and `.env_map` for working dir / env overrides (`std.process.getEnvMap(allocator)` starts from the current env).
- Zig multiline strings (`\\...`) are raw (no escape processing); if embedding shell scripts, write backslash escapes literally (e.g. `printf '%s\0'`, not `printf '%s\\0'`).
- Windows env var names are case-insensitive: for env-name comparisons, use `std.process.EnvMap.EnvNameHashContext{}.eql(a, b)` and validate WTF-8 via `std.unicode.wtf8ValidateSlice(...)` on Windows targets.
- Zig HTTP: with `std.http.Client.fetch`, put `Authorization` in `privileged_headers` so it’s stripped on cross-domain redirects (e.g. GitHub Releases assets redirect to `objects.githubusercontent.com`).
- Zig HTTP server: `std.net.Stream.Reader` uses `reader.interface()` (not a field); for request bodies use `io_reader.allocRemaining(allocator, std.io.Limit.limited(<max>))`.
- When providing stdin while capturing stdout/stderr, write stdin concurrently (e.g. `std.Thread.spawn` + `child.collectOutput`) to avoid pipe deadlocks; guard `std.Thread.spawn` with `if (builtin.single_threaded) ...` to avoid compile errors in single-threaded builds.
- Zig: `std.process.Child.StdIo` has no “redirect to file” option; implement output redirection via `.Pipe` + `std.Io.poll(...)` to drain stdout/stderr to files (and/or capture).
- Stream-to-stream redirection (`:stderr :stdout`, `:stdout :stderr`) is implemented via `.Pipe` + forwarding, so redirected streams may not see a TTY (and interleaving can differ from true fd-dup semantics like `2>&1`).
- Reader nuance: `error.MapMissingValue` can mean **EOF** *or* “next char is `}`”; for REPL multi-line continuation, treat it as incomplete only when `reader.index >= input.len`.
- Reader parse errors: set `errors.setSourceContext` before calling `readAll*` so `writeError` can report `file:line:col` correctly (including shebang offsets via `base_offset`).
- Error cause context: use `errors.pushFileContext(.load|.require, <path>)` (often via `errdefer`) to add “while loading/requiring” context printed as a cause chain by `writeError`.
- `writeError` clears the stored error context after formatting; if you need to surface trace/contexts as data (e.g. REPL `*e*`), capture them before calling `writeError`.
- Reader/values: keywords are stored without the leading `:` (`Value.keyword == "cwd"`), but `SourceMap` spans cover the full token including `:` and the printer re-adds `:`.
- Progress log timestamps use UTC: `date -u '+%Y-%m-%d %H:%M'`

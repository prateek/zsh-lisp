# PRD: zsh-lisp (working name)

Status: Draft (all listed requirements prototyped)  
Last updated: 2026-01-19  

## 1) Summary

zsh-lisp is a modern, batteries-included Lisp for shell automation *and* interactive use: it should feel as productive as Clojure for scripting, while exposing the full power of zsh (and other shells underneath) in a Lispy, composable way.

## 2) Problem

Shell scripting is ubiquitous, but most scripts become fragile as they grow:

- Stringly-typed pipelines make data flow hard to reason about.
- Quoting, globbing, and error propagation are easy to get subtly wrong.
- Tooling (formatting, linting, testing, IDE support, debugging) is often inconsistent.
- Performance and startup time matter, but the “fast path” is unclear for many tools.

## 3) Goals (what success looks like)

### 3.1 Product goals

- Make shell automation *maintainable*: data-oriented programming, great errors, great defaults.
- Make shell automation *safe*: opinionated checks that catch common shell mistakes early.
- Make shell automation *fast*: excellent startup time, good steady-state performance, scalable compilation story.
- Make it *easy to adopt*: works in existing repos/CI, integrates with editors, has a clear on-ramp.
- Be *batteries included*: core stdlib + common workflows included and discoverable.

### 3.2 Adoption goals

- First-class “replace a bash/zsh script” workflow (including `#!/usr/bin/env …`).
- Status (prototype, 2026-01-17): `zsh-lisp run <file> [-- <args...>]` forwards script args and exposes them as `*args*` (vector of strings).
- Status (prototype, 2026-01-18): `zsh-lisp run` prints only the last form result (when it’s non-nil); scripts can emit output explicitly via `print`/`println` and `eprint`/`eprintln`.
- Smooth install/update story and good cross-platform support.
- Status (prototype, 2026-01-19): `zsh-lisp install` warns when the install dir isn’t on PATH.
- Great docs, koans/katas, and a playground for learning.
- Status (prototype, 2026-01-18): Add a root `README.md` with a quickstart for building, running, and using the CLI (including `fmt --write`/`--check` guidance).

## 4) Non-goals (initially)

- Full parity with the zsh interactive ecosystem in v0 (prompts, plugins, completion frameworks) — start with a usable interactive mode and iterate.
- Becoming a general-purpose “everything language” on day one.
- Perfect cross-shell parity at the semantic level in v0 — prioritize zsh as the reference while designing for additional backends.

## 5) Target users & primary use cases

### 5.1 Personas

- Power users (dotfiles, automation, one-liners that become scripts)
- Infra/SRE/DevOps (CI scripts, provisioning, incident tooling)
- Backend engineers (build tooling, release scripts, local dev workflows)

### 5.2 Use cases (must support)

- Run external commands with structured results (stdout/stderr/exit-status, timing).
- Compose pipelines with proper streaming semantics.
- File + process automation (globs, paths, env vars, cwd, signals, job control).
- Use the language interactively for day-to-day shell workflows (commands + data inspection + REPL-driven iteration).
- Create robust scripts with unit tests and CI-friendly output.

## 6) Key inspirations (explicit)

- MAL (Make a Lisp): incremental, testable path to a Lisp + strong learning asset. See `references/links.md`.
- Clojure: data-first philosophy, REPL-driven workflows, strong ergonomics for scripting.
- Astral/uv strategy: speed, single-tool UX, pragmatic interoperability, “fast by default”.

## 7) Product principles

- **Shell-native semantics**: pipelines, redirection, exit codes, and job control are first-class.
- **Data-first**: parse/produce structured values; strings are not the default interchange format.
- **Great defaults**: safe-by-default error handling; batteries included; consistent UX.
- **Fast feedback**: REPL, great error messages, formatting and linting are instant.
- **Interop over purity**: calling into the shell/tooling ecosystem is a feature, not a hack.

## 8) Requirements

### 8.1 Language (modern Lisp)

Must:
- S-expression syntax with a powerful reader and macro system.
- Status (prototype, 2026-01-17): Reader parses lists/vectors/maps/sets (`#{...}`), strings, ints/floats, symbols/keywords, and `'` quote sugar.
- Status (prototype, 2026-01-16): Minimal evaluator supports `quote`, `if`, `do`, `def!`, `let*`, `fn*` (lexical closures), and built-in arithmetic/comparison (`+`, `-`, `*`, `/`, `=`).
- Status (prototype, 2026-01-19): Add `and` and `or` short-circuit special forms.
- Status (prototype, 2026-01-18): Evaluator supports `set!` to update an existing binding.
- Status (prototype, 2026-01-16): Macro system supports `defmacro!` and `macroexpand`.
- Status (prototype, 2026-01-17): Deterministic printer supports core values (nil/bool/numbers/strings, symbols/keywords, lists/vectors/maps/sets).
- Status (prototype, 2026-01-17): `zsh-lisp repl` supports multi-line input for unterminated forms (continuation prompt `...> `).
- Status (prototype, 2026-01-17): `zsh-lisp repl` supports history (TTY Up/Down arrows, plus `:history`/`:!` recall) persisted to a history file.
- Status (prototype, 2026-01-18): `zsh-lisp repl` supports `:sh <cmdline>` as a shortcut to run shell commandlines (uses `exec` with `:shell true`, `:stdio :inherit`, `:check false`).
- Clojure-inspired core types (nil/boolean/number/string, keywords, symbols, vectors/lists, maps/sets).
- Status (prototype, 2026-01-17): Map/set literals dedupe duplicates (map last-wins), and `=` compares maps/sets ignoring order.
- Modules/namespaces (a stable import story).
- Status (prototype, 2026-01-17): Add `(ns <name>)` for basic namespaces; `def!`/`defmacro!`/`deftest` define `<ns>/<sym>` by default, and unqualified symbol lookup falls back to the current namespace.
- Status (prototype, 2026-01-18): Extend `(ns <name> ...)` to accept `(require ...)` / `(load ...)` directives (e.g. `(ns user (require foo.bar :as fb))`).
- Status (prototype, 2026-01-17): Add `(load "<path>")` to evaluate another file in the root environment (leading shebang line is ignored).
- Status (prototype, 2026-01-17): Add `(require "<path>")` to load a file at most once (canonicalizes paths); `load`/`require` resolve relative paths against the current file directory when available.
- Status (prototype, 2026-01-19): `require` detects circular dependencies and errors instead of silently skipping partially-loaded modules.
- Status (prototype, 2026-01-18): Extend `load`/`require` to also accept module symbols (e.g. `(require foo.bar)` resolves `foo/bar.zl`) in addition to string paths.
- Status (prototype, 2026-01-18): `require` supports `:as` namespace aliases for module-symbol requires (e.g. `(require foo.bar :as fb)` lets `fb/x` resolve to `foo.bar/x`).
- Status (prototype, 2026-01-18): `load`/`require` also search `$ZSH_LISP_PATH` for non-absolute paths (after file-relative and `.zsh-lisp/deps` resolution).
- Ergonomic error model (stack traces, source spans, causal chains).
- Status (prototype, 2026-01-17): REPL and script mode print friendlier error messages for common failures (unbound symbols, wrong arity, exec non-zero exits, and output exceeding `:max-output-bytes`).
- Status (prototype, 2026-01-17): Runtime errors include a stack trace with best-effort source locations (line/column).
- Status (prototype, 2026-01-18): Reader/parse errors include file/line/column when available.
- Status (prototype, 2026-01-18): Error reporting supports causal chains for file evaluation (nested `load`/`require`) via “while loading/while requiring” contexts.

Should:
- Persistent/immutable data structures by default.
- Status (prototype, 2026-01-19): Core collection operations (`assoc`/`dissoc`/`conj`) return new values and do not mutate their inputs.
- A small, principled stdlib (collections, strings, paths, time, concurrency primitives).
- Status (prototype, 2026-01-19): Add `atom`, `deref`, `reset!`, and `swap!` core builtins for mutable references.
- Status (prototype, 2026-01-19): Add prelude helper `exec-parallel` to run multiple commands concurrently (via `exec {:detach true}` + `wait`).
- Status (prototype, 2026-01-17): Add `str` and `pr-str` for basic string concatenation and value stringification.
- Status (prototype, 2026-01-19): Add `string/split` core builtin to split a string by a delimiter (returns a vector of strings).
- Status (prototype, 2026-01-19): Add `string/join` core builtin to join a list/vector into a string (optional separator).
- Status (prototype, 2026-01-18): Add `print`/`println` and `eprint`/`eprintln` core builtins to write values to stdout/stderr (strings are written as-is).
- Status (prototype, 2026-01-18): Add `json/parse` and `json/stringify` core builtins for JSON parsing/serialization.
- Status (prototype, 2026-01-17): Add `slurp` and `spit` core builtins for basic file I/O (read/write strings; `spit` supports `{:append true}`).
- Status (prototype, 2026-01-17): Add core collection builtins: `count`, `first`, `rest`, `nth`, `get`, `assoc`, `dissoc`, `conj`, `map`.
- Status (prototype, 2026-01-18): Add core collection builtin `filter`.
- Status (prototype, 2026-01-18): Add core collection builtin `reduce`.
- Status (prototype, 2026-01-19): Add core builtin `apply` to call a function with args, splicing the final list/vector argument.
- Status (prototype, 2026-01-18): Add core path helpers: `path/join`, `path/dirname`, `path/basename`.
- Status (prototype, 2026-01-19): Add core builtin `path/exists?` to check filesystem existence (respects `with-exec :cwd`).
- Status (prototype, 2026-01-19): Add core builtin `path/expand-user` to expand a leading `~` using HOME/USERPROFILE (respects `with-exec :env`).
- Status (prototype, 2026-01-18): Add core time helpers: `time/now-ms` and `time/sleep-ms`.
- Deterministic printing/serialization for stable tests and tooling.
- Status (prototype, 2026-01-19): Evaluated maps/sets are sorted into a canonical order so printed output is stable (e.g., `pr-str` and test snapshots).

### 8.2 Shell integration (zsh-first)

Must:
- Execute external commands with structured results:
  - `{:exit <int> :out <bytes|string|stream> :err <bytes|string|stream> :signal <int?> :duration-ms <int>}`
  - Status (prototype, 2026-01-17): `zsh-lisp exec -- <cmd> [args...]` runs a command and prints JSON with exit/signal, duration, and captured stdout/stderr (capture capped by default; configurable via `--max-output-bytes`).
  - Status (prototype, 2026-01-18): `zsh-lisp exec` supports `--stdin <text>` / `--stdin-b64 <b64>` / `--stdin-file <path>` to write to the child process stdin.
  - Status (prototype, 2026-01-17): `zsh-lisp exec --shell [--shell-backend <zsh|bash>] [--shell-bin <path>] [--shell-rc] -- <cmdline>` runs via `zsh -f -o pipefail -c` by default with `$0` set to `zsh-lisp` (enables shell pipelines/globbing/redirection); `--shell-backend` selects the shell backend; `--shell-bin` overrides the shell executable; `--shell-rc` allows reading startup files (zsh: omits `-f`; bash: omits `--noprofile --norc`).
  - Status (prototype, 2026-01-17): Lisp builtin `(exec [<opts-map>] <cmd> <args...>)` runs a command and (when successful) returns a map with `:exit/:signal/:duration-ms` plus `:out/:err` (UTF-8 when valid) and base64 via `:out-b64/:err-b64`.
  - Status (prototype, 2026-01-18): Lisp builtin `exec` supports `{:stdin "<text>"}` / `{:stdin-b64 "<b64>"}` / `{:stdin-file "<path>"}` to write to the child process stdin.
  - Status (prototype, 2026-01-17): Lisp builtin `(exec {:shell true :shell-backend <kw?> :shell-bin <path?> :shell-rc <bool?>} <cmdline> [args...])` runs via `zsh -f -o pipefail -c` by default with `$0` set to `zsh-lisp` (enables shell pipelines/globbing/redirection); `:shell-backend` is `:zsh` (default) or `:bash`; `:shell-bin` overrides the shell executable; `:shell-rc true` allows reading startup files (zsh: omits `-f`; bash: omits `--noprofile --norc`).
  - Status (prototype, 2026-01-17): Lisp builtin `exec` supports `{:stdio :inherit}` / `{:stdio :ignore}` to avoid capturing stdout/stderr into memory.
  - Status (prototype, 2026-01-17): Lisp builtin `exec` supports `{:max-output-bytes <n>}` to control capture limits when `:stdio` is `:capture`.
  - Status (prototype, 2026-01-17): Lisp builtin `exec` supports per-stream `:stdout` / `:stderr` options, including `{:file "<path>" :append <bool?>}` to redirect output to files.
- First-class pipelines with streaming (avoid loading entire stdout into memory by default).
  - Status (prototype, 2026-01-18): Lisp builtin `(pipe [<cmd> <args...>] [<cmd> <args...>]...)` runs a streaming pipeline between processes (no intermediate full-buffering). It defaults to `{:stdio :inherit}` (so `:out/:err` are `nil`); use `{:stdio :capture}` to capture output into the structured result map.
  - Status (prototype, 2026-01-18): Lisp builtin `pipe` supports `{:stdin "<text>"}` / `{:stdin-b64 "<b64>"}` / `{:stdin-file "<path>"}` for first-stage stdin.
- Predictable error semantics:
  - Script mode: `pipefail`-like defaults; non-zero exit is an error by default (opt-out when explicitly requested).
  - Status (prototype, 2026-01-17): Shell-mode `exec` enables `pipefail` by default (zsh: `zsh -o pipefail`, bash: `bash -o pipefail`).
  - Status (prototype, 2026-01-17): Lisp builtin `exec` throws on non-zero exit or signals by default; opt out with `{:check false}` to always receive the structured result map.
  - Interactive mode: failures don’t kill the shell; they’re inspectable values with ergonomic helpers.
  - Status (prototype, 2026-01-18): `repl` remembers the last three values in `*1*`/`*2*`/`*3*`, and the last error in `*e*` (a map with `:error`, `:message`, and `:trace` frames).
  - Status (prototype, 2026-01-18): Add `zsh-lisp shell` for a shell-first interactive mode (runs shell commandlines by default; evaluate Lisp with `, <form>`).
  - Status (prototype, 2026-01-19): `zsh-lisp shell` supports `--shell-backend`, `--shell-bin`, and `--shell-rc` to configure shell-mode execution.
  - Status (prototype, 2026-01-19): `zsh-lisp shell` persists the working directory across shell commandlines by capturing the child shell’s `$PWD` and passing it as `:cwd` for subsequent runs.
  - Status (prototype, 2026-01-19): `zsh-lisp shell` persists exported environment variables across shell commandlines by capturing the child shell’s environment and applying deltas via `:env`.
- Redirection and file descriptor control.
  - Status (prototype, 2026-01-17): Lisp builtin `exec` supports redirecting stdout/stderr to files via `:stdout` / `:stderr`.
  - Status (prototype, 2026-01-18): Lisp builtin `pipe` supports redirecting stdout/stderr to files via `:stdout` / `:stderr`.
  - Status (prototype, 2026-01-18): Lisp builtins `exec`/`pipe` support redirecting streams via `:stderr :stdout` and `:stdout :stderr` (similar to `2>&1` / `1>&2`; implemented via piping/forwarding so TTY-ness and interleaving may differ).
  - Status (prototype, 2026-01-18): Lisp builtins `exec`/`pipe` support streaming stdin from a file via `:stdin-file`.
- Environment variable + working directory control scoped to blocks/threads/tasks.
  - Status (prototype, 2026-01-16): `zsh-lisp exec` supports `--cwd <dir>` and `--env <KEY=VALUE>` overrides.
  - Status (prototype, 2026-01-17): Lisp builtin `(exec {:cwd <dir> :env <map>} ...)` supports `:cwd` and `:env` overrides.
  - Status (prototype, 2026-01-19): `:env` map entries can use `nil` values to unset environment variables.
  - Status (prototype, 2026-01-17): Add `(with-exec {:cwd <dir?> :env <map?>} <forms...>)` to scope default `:cwd`/`:env` for nested `exec` and `pipe` calls.
  - Status (prototype, 2026-01-18): Add core builtin `(env/get <key> [<default>])` to read environment variables (including `with-exec {:env ...}` overrides).
- Interop with zsh as the “ground truth” for quoting/globbing behaviors (configurable).
  - Status (prototype, 2026-01-18): Add core builtin `(zsh/glob "<pattern>")` to expand zsh globs into a vector of matches (respects `with-exec {:cwd ...}`).
- A shell-backend interface that makes `zsh` the reference backend while keeping room for future backends.
  - Status (prototype, 2026-01-17): Add a minimal `ShellBackend` abstraction with a `ZshBackend` implementation, and centralize shell-mode `exec` argv construction on it (CLI + Lisp builtin).
  - Status (prototype, 2026-01-18): Add a `BashBackend` and `--shell-backend` / `:shell-backend` to run `exec {:shell true}` via zsh (default) or bash.

Should:
- A clean FFI surface for shell builtins and functions (where feasible).
  - Status (prototype, 2026-01-19): `exec` supports `:capture-shell-state true` in shell mode to return `:cwd` and `:env` deltas (captured from `$PWD` and `command env`; filters `PWD`, `SHLVL`, and `_`).
- Job control primitives (foreground/background, signals).
  - Status (prototype, 2026-01-18): Add `(kill <pid> [<signal>])` builtin to send signals to processes (default `:term`; signal can be a keyword like `:term`/`:kill` or an integer).
  - Status (prototype, 2026-01-19): `exec` supports `{:detach true :stdio :inherit|:ignore}` to spawn a background process (returns `{:pid ... :duration-ms ...}`) and reaps it on exit to avoid zombies.
  - Status (prototype, 2026-01-19): Add `wait` to block until detached processes exit: `(wait)` waits for all detached pids and returns a vector of results; `(wait <pid>)` returns `{:pid ... :exit ... :signal ...}`, and `(wait <pid>...)` / `(wait [<pid>...])` return a vector of those maps.
- A “shell AST” abstraction so the same program can target zsh first, then bash where possible (fish later).
  - Status (prototype, 2026-01-19): Add core builtins `shell/quote` and `shell/template` to safely build shell commandlines from template strings (POSIX single-quote style; compatible with zsh and bash). `shell/quote` and `shell/template` stringify non-string args like `str` before quoting.

### 8.3 Testing (world-class, from day 1)

Must:
- Built-in unit test framework + runner:
  - `deftest`, assertions (`is`), fixtures, focused runs, snapshot/golden support.
- Status (prototype, 2026-01-16): Minimal test framework exists with `deftest`, `is`, and `run-tests`, plus `zsh-lisp test <file>`.
- Status (prototype, 2026-01-17): Focused runs supported via `(run-tests {:filter "<substring>"})` and `zsh-lisp test <file> --filter <substring>`.
- Status (prototype, 2026-01-17): Add `use-fixtures` to register `:before-each` / `:after-each` test fixtures applied by `run-tests`.
- Status (prototype, 2026-01-17): Snapshot/golden tests supported via `(snapshot :key <expr>)` + `zsh-lisp test <file> --update-snapshots` (writes `__snapshots__/*.snap.zl`).
- Status (prototype, 2026-01-17): GitHub Actions CI runs `zig fmt --check`, `zig build`, and `zig build test` (installs `zsh`).
- Testable command execution with deterministic stubbing/mocking primitives.
  - Status (prototype, 2026-01-17): Add `(with-exec-stub <map> ...)` to stub `(exec ...)` deterministically (supports `[:shell ...]` keys for `:shell true`; respects `:check`, `:max-output-bytes`, and stdout/stderr file redirects).
  - Status (prototype, 2026-01-19): Add `(with-pipe-stub <map> ...)` to stub `(pipe ...)` deterministically (keys are stage argv vectors; respects `:check`, `:max-output-bytes`, and stdout/stderr file redirects).
- CI-friendly output (JUnit/JSON) and great diffs.
  - Status (prototype, 2026-01-17): `zsh-lisp test <file> --json` prints a machine-readable JSON summary (including failures).
  - Status (prototype, 2026-01-17): `zsh-lisp test <file> --junit` prints a JUnit XML report (including failures).

Should:
- Property testing for core language semantics.
- Status (prototype, 2026-01-18): Add a Zig property test for printer/reader roundtrips over randomly-generated core values (including nested collections).
- Fuzzing for the reader/parser + compiler front-end.
- Status (prototype, 2026-01-18): Add a Zig fuzz-style unit test that feeds random bytes into the reader to ensure it fails safely (no crashes/leaks).
- Status (prototype, 2026-01-19): Add a Zig fuzz-style unit test that compiles parsed forms from random bytes to ensure the compiler front-end does not crash.
- Conformance suite borrowing ideas from MAL’s stepwise tests (adapted to this language).
- Status (prototype, 2026-01-18): Add a MAL-inspired conformance test suite (table-driven Zig tests) for core eval/print semantics.

### 8.4 Formatting (gofmt-like)

Must:
- Official formatter with stable output (idempotent).
- CLI integration: `zsh-lisp fmt` for files/stdin.
- Status (prototype, 2026-01-16): `zsh-lisp fmt [--drop-comments] [<file>]` prints canonical formatting to stdout (preserves a leading shebang line).
- Status (prototype, 2026-01-19): `fmt` preserves top-level `;` line comments; it still refuses to format when comments appear inside forms (use `--drop-comments` to drop comments).
- Status (prototype, 2026-01-18): `zsh-lisp fmt --check` exits with non-zero status when formatting would change, and `zsh-lisp fmt --write` formats files in place.

Should:
- Minimal config surface, with “house style” defaults.
  - Status (prototype, 2026-01-19): `zsh-lisp fmt` reads `.zsh-lisp/config.zl` (auto-discovered by walking up parent dirs) to default `{:fmt {:drop-comments true}}` for comment-dropping formatting; disable with `--no-config`.

### 8.5 Linting / static analysis (“ShellCheck for zsh-lisp”)

Must:
- Analyzer that catches:
  - unbound vars, unused locals, unreachable forms
  - suspicious command invocations and quoting/globbing footguns
  - pipeline error handling issues (e.g., ignored non-zero exit codes)
  - unsafe string interpolation when building command lines
- CLI integration: `zsh-lisp check`.
- Status (prototype, 2026-01-16): `zsh-lisp check <file>` reports unbound symbols without executing code.
- Status (prototype, 2026-01-18): `zsh-lisp check <file>` (and LSP diagnostics) treat names defined in literal `(require ...)` / `(load ...)` targets as bound, so qualified symbols from dependencies don’t get flagged as unbound.
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` also reports unused locals (names starting with `_` are ignored).
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` flags unreachable `if` branches when the condition is a constant value.
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` flags suspicious `(exec ...)` calls that look like shell commandlines without `:shell true`.
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` flags `exec` argv arguments that look like globs/tilde paths (since they won’t expand without `:shell true`).
- Status (prototype, 2026-01-18): `zsh-lisp check <file>` flags suspicious `(pipe ...)` stages that look like shell commandlines, and `pipe` argv arguments that look like globs/tilde paths (since `pipe` doesn’t run a shell).
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` flags `:shell` exec calls where the command is computed (non-literal), to discourage unsafe command string interpolation.
- Status (prototype, 2026-01-19): `zsh-lisp check <file>` treats `(shell/template "<literal>" ...)` as safe for `:shell` exec commands (does not emit the computed-command warning).
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` flags `(exec {:check false} ...)` and `(pipe {:check false} ...)` since it disables non-zero exit checks.
- Status (prototype, 2026-01-17): `zsh-lisp check <file>` reports `path:line:col` for diagnostics when spans are available.
- Status (prototype, 2026-01-18): `zsh-lisp check <file>` reuses the on-disk reader parse cache (`.zsh-lisp/cache/parse/`) for faster repeated runs.

Should:
- Status (prototype, 2026-01-18): LSP supports `textDocument/codeAction` quick-fixes for some `check` diagnostics (suspicious `exec` missing `:shell true`, and suspicious `pipe` stages by splitting commandlines into argv).
- Status (prototype, 2026-01-18): `zsh-lisp check` supports rule packs for CI vs local dev: `--ci` (default; warnings are errors) and `--dev` (warnings are non-fatal).

### 8.6 Compiler / JIT (world-class)

Must:
- A clear, incremental compilation story (bytecode or IR with caching).
- Status (prototype, 2026-01-18): Compile `fn*`/`deftest` bodies into a cached in-memory IR (with compiled execution for common special forms and calls; falls back to the interpreter for the rest).
- Status (prototype, 2026-01-19): Compiled evaluation supports `set!` (including parse-cache compiled forms), avoiding interpreter fallback for RHS evaluation inside compiled code.
- Fast startup for scripts (compile cache + prelude snapshots).
- Status (prototype, 2026-01-19): Load an embedded prelude (`src/assets/prelude.zl`) during `initCoreEnv` and cache its parsed/compiled forms in the on-disk parse cache; expose prelude helpers (`inc`/`dec`/`not`) via symbol-resolution fallback.
- Status (prototype, 2026-01-19): Store compiled top-level forms in the on-disk parse cache and reuse them on cache hits for `run` and `load`/`require` to skip per-run compilation.
- Status (prototype, 2026-01-19): Reduce compiled-eval overhead by skipping compilation of quoted subtrees and non-compiled special forms (they fall back to the interpreter).
- Status (prototype, 2026-01-19): Reduce compiled-eval call overhead by evaluating small argument lists without per-call heap allocations (stack fast path).
- Status (prototype, 2026-01-19): Reduce compiled-eval call overhead for larger argument lists by allocating the evaluated args slice up front (no incremental ArrayList growth).
- Status (prototype, 2026-01-19): Optimize `if` by skipping evaluation of literal conditions (nil/bool/number/string/keyword) so truthiness checks don’t allocate (interpreter + compiled eval).
- Status (prototype, 2026-01-19): Evaluate `load`/`require` file forms via the compiled evaluator (`evalFormsCompiled`) for faster module loading (especially parse-cache hits).
- Status (prototype, 2026-01-19): Evaluate top-level forms via the compiled evaluator (`evalFormsCompiled`) for faster script execution; `with-exec`, `with-exec-stub`, and `with-pipe-stub` are compiled-eval supported (no interpreter fallback) and can be stored in `.zlpc` compiled forms.
- Status (prototype, 2026-01-19): Speed up warm `run`/`load`/`require` parse-cache hits by decoding cached tokens without per-token allocations/copies (borrow slices from the cache file bytes under an arena allocator).
- Status (prototype, 2026-01-18): `zsh-lisp run` evaluates scripts using an arena allocator (including parse-cache hits) to reduce allocation/cleanup overhead.
- Status (prototype, 2026-01-18): Speed up cold startup by storing core builtin names as static Env keys (no per-builtin string duplication/freeing during `initCoreEnv`).
- Status (prototype, 2026-01-18): `zsh-lisp bench` measures warm script startup via `startup_run` (a `run` benchmark with the parse cache already populated).
- Status (prototype, 2026-01-18): Warm `run`/`load`/`require` can load parsed forms/spans from the on-disk parse cache using file metadata (size/mtime/shebang base_offset), avoiding re-reading and hashing source files on repeated runs (stack traces still report locations via lazy file reads when needed).
- Status (prototype, 2026-01-18): `fn*`/`deftest` bodies compile lazily on first call (avoids eager compilation overhead for unused defs).
- Status (prototype, 2026-01-17): Add an on-disk reader parse cache for file evaluation (`run`/`load`/`require`) under `.zsh-lisp/cache/parse/` (stores forms + SourceMap spans; invalidated by content hash).
- Explicit performance budgets for both startup (cold/warm) and throughput (hot loops).
- Status (prototype, 2026-01-18): `zsh-lisp bench --check` enforces default budgets: `startup_help.p95_ms <= 200ms`, `startup_run.p95_ms <= 300ms`, and `eval.ns_per_op <= 250_000ns` (override with `--max-startup-p95-ms` / `--max-startup-run-p95-ms` / `--max-eval-ns-per-op`; when any budget flags are provided, only those budgets are enforced).
- Status (prototype, 2026-01-18): `zsh-lisp bench` runs a minimal benchmark suite (startup/help, startup/run, + in-process eval), prints JSON results, and supports `--check` with `--max-startup-p95-ms` / `--max-startup-run-p95-ms` / `--max-eval-ns-per-op`.
- A stable embedding API (host can run code, call functions, capture diagnostics).
  - Status (prototype, 2026-01-17): Add `zsh_lisp.Runtime` embedding API (eval strings/files, call functions by name, and format errors for host diagnostics).

Should:
- Tiered execution: interpreter → baseline compiler → optimizing JIT for hot paths.
- Status (prototype, 2026-01-19): Add configurable tiered execution for lambdas: interpret the first N calls and compile on subsequent calls (set N via `$ZSH_LISP_TIERED_COMPILE_AFTER_CALLS`; default 0 compiles on the first call).
- Status (prototype, 2026-01-19): Compiled evaluation fast-paths builtin `+`/`-`/`*`/`/`/`=` calls when all args are non-allocating literals (avoids per-arg compiled-eval overhead).
- Multiple backends (e.g., Cranelift/LLVM) evaluated with a performance budget.
- Status (prototype, 2026-01-19): `zsh-lisp run` supports `--eval-backend interpreted|compiled` to force the evaluator backend (useful for debugging and perf comparisons).
- Status (prototype, 2026-01-19): `zsh-lisp bench` supports `--eval-backend interpreted|compiled` so eval throughput budgets can be checked across the interpreter and compiled evaluator.

### 8.7 Developer experience & integration

Must:
- Language server (LSP): completion, hover docs, go-to-def, rename, diagnostics.
- Status (prototype, 2026-01-17): `zsh-lisp lsp` implements a minimal stdio LSP server with `textDocument/formatting` + `textDocument/completion` + `textDocument/hover` + `textDocument/definition` + `textDocument/rename` (and `textDocument/prepareRename`), and publishes diagnostics (unbound symbols / unused locals / exec safety lints) on open/edit.
- Status (prototype, 2026-01-18): LSP diagnostics and go-to-definition use best-effort parsing (stop on read errors) so partially-edited files still get results when possible.
- Status (prototype, 2026-01-18): LSP completion/hover include the `with-exec-stub` and `with-pipe-stub` testing helpers.
- Syntax highlighting (tree-sitter or similar).
- Status (prototype, 2026-01-17): Add a minimal VS Code TextMate grammar extension for `.zl` under `editors/vscode`.
- Status (prototype, 2026-01-19): Add a minimal tree-sitter grammar for `.zl` under `editors/tree-sitter-zsh-lisp`.
- Status (prototype, 2026-01-19): LSP supports semantic tokens (`textDocument/semanticTokens/full`) for syntax highlighting.
- Debugging integration (DAP or adapter) + tracing (“why did this run?”).
- Status (prototype, 2026-01-18): Add `zsh-lisp dap` to run a minimal Debug Adapter Protocol (DAP) server over stdio (run scripts via `launch`, stop on exceptions, and serve `stackTrace`).
- Status (prototype, 2026-01-18): `exec`/`pipe` support `:trace` (and default via `with-exec {:trace ...}`) to emit JSON trace events to stderr (includes best-effort callsite `path:line:col` when spans are available).
- Status (prototype, 2026-01-18): Add `zsh-lisp run --trace` to enable `:trace` for all `exec`/`pipe` calls in a script (emits JSON trace events to stderr).
- Status (prototype, 2026-01-18): Add `zsh-lisp run --trace-file <path>` to write JSON trace events for `exec`/`pipe` to a file (one JSON object per line).

Should:
- Local playground (CLI + optional web UI).
- Status (prototype, 2026-01-19): Add `zsh-lisp playground` to start a local web UI that evaluates forms in a persistent session (captures `print`/`println` stdout/stderr with a cap and returns the last value).
- WASM story:
  - run the interpreter in the browser
  - embed in other systems as a sandboxable runtime
  - Status (prototype, 2026-01-19): Add `zig build wasm` to build a browser-friendly WASM module + a minimal `index.html` harness (runs core eval in-browser; host features like `exec` are unavailable).
- Koans/katas as a first-class learning path.
- Status (prototype, 2026-01-18): Add `zsh-lisp koans` to scaffold a `koans/` directory with guided exercises.
- Contribution path that’s welcoming and fast (templates, good issues, extension points).
- Status (prototype, 2026-01-18): Add `CONTRIBUTING.md` plus GitHub issue/PR templates for contributor onboarding.

### 8.8 Distribution & “uv-like” strategy

Must:
- Single fast CLI with subcommands (`run`, `repl`, `test`, `fmt`, `check`, `lsp`, `init`).
  - Status (prototype, 2026-01-17): Zig project scaffolding exists; `zsh-lisp` implements `exec`, `check`, `fmt`, `run`, `test`, `repl`, `lsp`, `init`, and `--help`.
  - Status (prototype, 2026-01-17): `zsh-lisp init [<dir>]` creates `README.md`, `main.zl`, `tests/basic.zl`, `.gitignore`, and `.github/workflows/ci.yml`.
- Fast installs and updates (one command, deterministic, minimal deps).
- Status (prototype, 2026-01-18): Add `zsh-lisp install` to copy the current executable into a bin dir (defaults to `$XDG_BIN_HOME`, else `$HOME/.local/bin`).
- Status (prototype, 2026-01-19): `zsh-lisp install` warns when the install dir isn’t on PATH.
- Status (prototype, 2026-01-18): Add `zsh-lisp update` to self-update from GitHub Releases (requires `--repo` or `$ZSH_LISP_UPDATE_REPO`; uses `$GITHUB_TOKEN`/`$GH_TOKEN` when set).
- Dependency story starts with git/path deps + a lockfile (no registry required initially).
- Status (prototype, 2026-01-17): Add `zsh-lisp deps` to sync `deps.zl` (git/path deps) into `.zsh-lisp/deps/` and write a pinned `deps.lock.zl`; `load`/`require` also resolve paths under `.zsh-lisp/deps/`.
- Clear caching model (build cache, dependency cache, compiled artifacts).
  - Status (prototype, 2026-01-18): Add `zsh-lisp cache` to show and clear `.zsh-lisp/cache` (parse cache) and `.zsh-lisp/deps` (installed deps).
- Ship as a single self-contained binary across major platforms (leverage Zig’s cross-compilation story).
- Status (prototype, 2026-01-17): Add `zig build dist` to build ReleaseFast binaries for macOS/Linux/Windows into `zig-out/dist/<target>/`.

Should:
- `zsh-lisp init` generates a project with sensible defaults (tests, config, CI hints).
  - Status (prototype, 2026-01-17): `init` scaffolds a minimal runnable script + a basic test file + `.gitignore` + a GitHub Actions CI template.
- Reproducible builds + pinned toolchain versions (lockfile for language deps, and for toolchain if needed).
- Status (prototype, 2026-01-18): Add `.tool-versions` pinning Zig `0.15.2` (matches CI).

## 9) MVP scope (v0)

The smallest “wow” that proves the idea:

- A MAL-derived core interpreter (reader/eval/print, macros, functions, collections).
- Zsh command execution + pipelines with structured results.
- Built-in test runner + a handful of example tests.
- Formatter (even if minimal) and linter (even if minimal) shipped together.
- A simple REPL with history and good errors.

## 10) Milestones (proposed)

- M0: Language core + zsh exec + REPL + test runner
- M1: Formatter + linter + CI template + docs quickstart
- M2: Interactive shell mode (usable day-to-day) + module system + deps/lockfile
- M3: LSP + tracing + debugger integration
- M4: Compiler baseline + cache + perf budget
- M5: WASM playground + koans + contributor guide

## 11) Success metrics

- Time-to-first-script: < 5 minutes from install to running a script with a pipeline.
- Quality: high test coverage for the core; CI runs fast; low flaky test rate.
- Tooling: formatter and linter become “always on” (fast enough to run on save).
- Performance: startup and “hot loop” targets defined and tracked with benchmarks.
  - Status (prototype, 2026-01-18): `zsh-lisp bench --check` enforces default budgets for startup (p95 ms) and eval throughput (ns/op); override via `--max-startup-p95-ms` / `--max-eval-ns-per-op` (when any budget flags are provided, only those budgets are enforced).

## 12) Risks & mitigations

- **Semantic mismatch with shells** → define a shell-interop layer (AST + runtime) and document differences.
- **Scope explosion** → timebox MVP; maintain a clear non-goals list and milestone gates.
- **JIT complexity** → tiered plan; start with caching + baseline compiler before an optimizing JIT.
- **Security concerns** → sandboxing story for WASM/embedding and safe defaults for command construction.

## 13) Decisions & open questions

### 13.1 Decisions (as of 2026-01-16)

1. First home: **both** — great scripting *and* a serious interactive mode.
2. Shell targets: **zsh-first** with a **shell-backend interface**; target **bash** after MVP; **fish** later.
3. Implementation language: **Zig** (curiosity-driven, but with a serious engineering bar; optimize for single-binary distribution).
4. Pipeline/error defaults: script mode is strict by default; interactive mode is inspectable and non-fatal by default.
5. Dependencies: **git/path deps + lockfile** (no registry initially).
6. “World-class JIT”: optimize for **both** startup time and throughput (tiered execution + caching).

### 13.2 Open questions (remaining)

1. What should the command invocation surface look like (argv-first vs “shell string” escaping, and how does quoting/globbing behave)?
2. What’s the initial concurrency model (threads, async, or “just processes” in v0)?
3. What are the v0 security boundaries (especially for WASM/embedding and “safe command construction”)?

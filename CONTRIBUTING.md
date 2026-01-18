# Contributing to zsh-lisp

Thanks for helping improve zsh-lisp.

## Prereqs

- Zig 0.15.2 (see `.tool-versions`)
- `zsh` on `PATH` (CI installs it; some exec/shell behavior is zsh-specific)

## Build + test (what CI runs)

```sh
zig fmt --check build.zig build.zig.zon src
zig build
zig build test
```

Tip: run both `zig build` and `zig build test` (tests may pass even if `src/main.zig` doesn’t compile).

## Run locally

```sh
zig build run -- --help
zig build run -- repl
zig build run -- exec -- /bin/echo hi
zig build run -- exec --shell -- 'echo hello | sed s/hello/world/'
```

## Lisp formatting + linting

```sh
zig-out/bin/zsh-lisp fmt --check path/to/file.zl
zig-out/bin/zsh-lisp fmt --write path/to/file.zl
zig-out/bin/zsh-lisp check path/to/file.zl
```

Tip: run the CLI via Zig without installing it (e.g. `zig build run -- fmt --check path/to/file.zl`).

Note: the formatter currently refuses to format sources containing `;` comments unless `--drop-comments` is set.

## Lisp tests + snapshots

```sh
zig build run -- test path/to/tests.zl
zig build run -- test path/to/tests.zl --filter substring
zig build run -- test path/to/tests.zl --update-snapshots
```

## Benchmarks

```sh
zig build run -- bench --check
```

## Guidelines

- Keep diffs focused and add tests for new behavior.
- Prefer `const` for temporaries (Zig 0.15 treats “never mutated” locals as an error).
- Avoid name shadowing (Zig 0.15 treats it as an error).

# zsh-lisp (prototype)

A modern, batteries-included Lisp for shell automation (and interactive use), with zsh as the reference shell backend.

## Build

Prereqs:
- Zig 0.15.2 (see `.tool-versions`)

Commands:
- Build: `zig build` (binary: `zig-out/bin/zsh-lisp`)
- Tests: `zig build test`
- Tip: run via Zig with `zig build run -- <args...>` (example: `zig build run -- --help`)

## Quickstart

Run a command and get structured JSON:

```sh
./zig-out/bin/zsh-lisp exec -- /bin/echo hello
```

Run a shell commandline (pipelines/globs/redirection) with `pipefail`:

```sh
./zig-out/bin/zsh-lisp exec --shell -- 'echo hello | sed s/hello/world/'
```

Format and lint a file:

```sh
./zig-out/bin/zsh-lisp fmt --write path/to/script.zl
./zig-out/bin/zsh-lisp check path/to/script.zl
```

Note: `fmt` prints formatted source to stdout by default (use `--write` for in-place formatting, and `--check` for CI), and currently refuses to format sources containing `;` comments (to avoid dropping comments) unless `--drop-comments` is set.

Run a script (supports shebang `#!/usr/bin/env -S zsh-lisp run`):

```sh
./zig-out/bin/zsh-lisp run path/to/script.zl -- arg1 arg2
```

## Interactive modes

- Lisp REPL: `./zig-out/bin/zsh-lisp repl`
- Shell-first mode: `./zig-out/bin/zsh-lisp shell` (evaluate Lisp with `, <form>`)

## Tooling

- LSP over stdio: `./zig-out/bin/zsh-lisp lsp`
- Project deps: `./zig-out/bin/zsh-lisp deps` (reads `deps.zl`, writes `deps.lock.zl`)
- Caches: `./zig-out/bin/zsh-lisp cache` / `./zig-out/bin/zsh-lisp cache clear --all`
- Koans (learning exercises): `./zig-out/bin/zsh-lisp koans` (then `./zig-out/bin/zsh-lisp test koans/01_basics.zl`)

## Install / update

- Install the current build into a bin dir:

  ```sh
  ./zig-out/bin/zsh-lisp install
  ```

- Self-update from GitHub Releases (requires `--repo` or `$ZSH_LISP_UPDATE_REPO`):

  ```sh
  ./zig-out/bin/zsh-lisp update --repo owner/name
  ```

## More

Run `./zig-out/bin/zsh-lisp --help` for the full command list and notes.

## Contributing

See `CONTRIBUTING.md`.

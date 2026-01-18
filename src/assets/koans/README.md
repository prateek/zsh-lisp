# zsh-lisp koans (prototype)

Koans are small, guided exercises. Each file contains one or more failing tests.
Replace the placeholder `nil` values until the tests pass.

## Getting started

From your project root:

- Run the first koan:

  ```sh
  zsh-lisp test koans/01_basics.zl
  ```

- Then continue:

  ```sh
  zsh-lisp test koans/02_collections.zl
  zsh-lisp test koans/03_shell.zl
  ```

## Notes

- These koans assume a POSIX-y environment (e.g. `/bin/echo`, `sed`).
- If you installed via `zig build`, use `./zig-out/bin/zsh-lisp ...` instead of `zsh-lisp ...`.


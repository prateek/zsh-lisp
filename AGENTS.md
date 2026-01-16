# Experiment: zsh-lisp

## Goal

Build a modern Lisp designed for shell automation that exposes zsh power with Lisp ergonomics, strong tooling, and performance.

## Where to look first

- See `references/index.md` for the inventory of repos, links, and notes.
- See `PRD.md` for the product requirements draft.
- Cloned repos live under `references/repos/` and are ignored by git.

## Build & test

- Build: `zig build` (outputs `zig-out/bin/zsh-lisp`)
- Test: `zig build test`
- Run (via build): `zig build run -- exec -- /bin/echo hi`

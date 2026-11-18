# AGENTS.md

Instructions for coding agents working in this repository (gris: windowing, GPU and drawing layer; and `src/ui`, an experimental UI framework).

## The one rule: the `gris` interface is frozen for fugon

The Fugon editor depends on the `gris` module (`src/root.zig`) at a pinned commit. **Do not change, rename, remove or alter the
behaviour of anything exported from `src/root.zig`.** Changes to gris are additive only (new functions, new fields with defaults), and only
when `ui` needs them. If a change could affect fugon, stop and report instead.

`ui` (`src/ui/`, module `ui`) is EXPERIMENTAL and meant for fast prototyping. It imports `gris`; `gris` never imports `ui`. fugon does
not use it and must not. Its interface may change freely.

## Build and test

```
zig build test --summary none       # gris (unchanged by ui work)
zig build test-ui --summary none    # the ui module (pure parts need no window or GPU)
zig fmt --check src build.zig       # everything is zig fmt clean
```

Zig 0.17.1: `std.ArrayList(T)` is unmanaged (`.empty`, allocator on each call); the testing allocator reports leaks, so free everything on
every path; `zig fmt` rewrites `@intFromEnum` to `@backingInt`, keep what it writes. Test results are cached: use another `-Doptimize=` to force a run.

## Rules

- Tests are the specification. Never weaken, skip or edit a test to make it pass; if a test seems wrong, say why in the report.
- Any bytes/inputs in, no panic out: sizes may be NaN, negative or huge; results stay finite.
- No `git commit/push/checkout/stash/worktree`. Never `pkill`/`killall`/`kill`. Do not read other worktrees.
- Docs are part of the change (`README.md`, `docs/`).

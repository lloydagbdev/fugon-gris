# fugon-gris

gris (short for *grisaille*, painting in greys) is a small Zig toolkit for GPU-drawn desktop apps: a window, input, 2D drawing and fonts, a few widget models, a tiling
model and a grid of text cells. Its repository is `fugon-gris`: it belongs to the fugon family, and fugon's desktop is
its first app and not its only one. Nothing in the code knows about fugon, and an app owns its own name, its window
identity and its debug switches. This file becomes the README of the repository when it is cut out; see
`docs/design/restructure.md`.

## What is in it

One package and one module, `gris` (`src/gris.zig`). Inside it, the tiers are directories, lowest first:

| Tier | What | Sees |
|---|---|---|
| `geom` | `Rect`, `Point`, `Align`, `Halves` | std |
| `input` | keys, modifiers, pointer and the typed `Input` events | `geom` |
| `model/` | state with no drawing: `model/widgets` (`Menu`, `LineEdit`, `Drag`) | `geom`, `input` |
| `platform/` | windows (X11, Wayland, Windows), clipboard, wake-ups, a headless window | `geom`, `input` |
| `render/` | the GPU (`gpu`, `gl`, `metal`), then `font`, then `paint` (canvas, paths, theme) | the tiers below, `platform` |
| `app/` | the loop (`run`), `Context`, `Config`, the window frame (`chrome`), the headless test driver | everything below |
| `grid/` | cells of one monospace font: geometry, styled runs, a cursor, a scrollable view; it draws with a `Canvas` | everything below |

`gris.zig` re-exports the flat toolkit names (`gris.Canvas`, `gris.Menu`, …) and one namespace that keeps its own:
`gris.grid`. `zig build check` here formats, builds the examples, runs the tests and checks the tiers.

## The rules

- **It never imports an app or a protocol.** Not `desktop`, not `protocol`, `host` or `service`. The package has no
  dependencies, and `zig build check-layers` fails on a file that reaches outside `src/`.
- **The app names itself.** `Config.title` and `Config.app_id` (the launcher and taskbar identity) default to a neutral
  `"app"`. `Config.env_prefix` sets the prefix of the debug switches (`<PREFIX>_HEADLESS`, `_SHOT`, `_SCALE`,
  `_LINUX_BACKEND`), `GFX` by default, so two apps built on it do not read each other's switches.
- **A tier imports its own tier or a lower one** (`build/check_layers.zig`). `model` and `platform` sit side by side and do not
  see each other; `geom` sees only itself, `input` only `geom`.
- **Models do not draw.** `Menu`, `LineEdit` and `Drag` hold state and answer questions; the app draws them.
- **A known exception, not a rule:** `grid` reads `Rect`, `Color`, `Canvas`, `Font` and the test `Driver` through
  `gris.zig`, which re-exports `grid` in turn. The check allows exactly that import. Pointing those files at the files
  that own the types is part of the API pass; `grid`'s geometry and runs would then be separable from its drawing.

## The smallest app

```zig
const std = @import("std");
const gris = @import("gris");

const App = struct {
    pub fn input(_: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| if (k.key == .escape and k.action == .press) cx.quit(),
            else => {},
        }
    }

    pub fn draw(_: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        c.rect(g.body, .{ .fill = g.theme.background });
    }
};

pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try gris.run(App, &app, init, .{ .title = "minimal", .app_id = "minimal", .env_prefix = "MINIMAL" });
}
```

The examples in `examples/app` (`zig build run-minimal`, `run-click`, `run-gallery`, `run-custom-frame`)
are the canonical call sites. `GFX_HEADLESS=1 GFX_SHOT=out.ppm zig build run-gallery -- --frames 3` draws without a
window system and writes the last frame to a file.

## Not here, on purpose

- Anything that speaks the fugon protocol. The desktop's `painter` is the join between a protocol picture and a
  `gris.grid`.
- macOS: there is a placeholder backend and no real one.

## Design

What exists (this shape and the earlier one, `b9e9e9c`), the gaps and the plan for the rework: [docs/design.md](docs/design.md).

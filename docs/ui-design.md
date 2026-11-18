# ui: a GPUI-style framework on top of gris (design, draft)

> **EXPERIMENTAL.** Nothing here is stable. Fugon depends on the flat `gris` module only; agents working on fugon must stick to the
> current gris interface and never use `ui`.

Goal: fast prototyping of desktop apps in Zig, with the shape of GPUI: a per-frame element tree, flexbox layout, chained style
builders, typed state, framework-owned hit-testing and focus. `ui` is a second module of this repository (`b.dependency("gris").module("ui")`).
`ui` imports `gris`; `gris` never imports `ui`. The flat `gris` module (`src/root.zig`) is not changed in behaviour: only additive
changes, so the pinned dependency in fugon is unaffected.

## Decisions (made with the developer, 2026-11-18)

- Paradigm: GPUI-like. Not immediate mode, not Elm.
- Location: `src/ui/` in this repo, module `ui`, tests with `zig build test`.
- Milestone 1: core + basic widgets + a runnable demo. Text input, images, animation and virtualized lists come after.

## Model

1. **App** owns the window, the `Gpu`, `Fonts`, the entity store and the frame loop (`while (window.nextFrame())`). It requests
   frames only when something changed (state notified, animation, hover change): idle stays at 0% CPU like gris.
2. **State**: typed `Entity(T)` handles into an app-owned store. `cx.notify()` marks an entity dirty and requests a frame.
   Views are entities with `fn render(self: *T, cx: *Cx) Element`.
3. **Elements** are built every frame in a frame arena (cheap, no diffing): `div()`, `text("..")`, `.child(..)`, `.children(..)`.
   A tree is plain data: layout, then paint, then hit-test run on it.
4. **Style** is a struct plus chained builders on every element: `.w(px(200)).h_full().flex_row().gap(8).p(12).bg(c).rounded(6).border(1, c)`.
   Hover/active/focus variants: `.hover(.{ .bg = c })`.
5. **Layout**: flexbox (direction, grow/shrink/basis, wrap, align/justify, gap, padding, margin, min/max, absolute position),
   written in Zig, pure (no window, no GPU), tested headless. Text measures through a `Measurer` interface so tests use a fake.
6. **Events**: gris `Event`s are routed by the framework: mouse down/up/click, move/enter/leave (hover), scroll, key to the
   focused element, `on_click(fn)`, `on_key`, `on_scroll`. Handlers get `(*State, Event, *Cx)`; no global callbacks.
7. **Focus and keyboard**: focus handles, tab order, key contexts (actions bound to key chords, as GPUI actions), IME via `setImeRect`.
8. **Painting**: elements paint through `gris.Canvas` (rect, rounded rect, border, clip, text). Scroll containers clip and translate.

## Layers (each testable on its own)

```
src/ui/geom_style.zig   Style, Length, Color helpers, theme tokens           (pure)
src/ui/layout.zig       flexbox solver over a node tree + Measurer           (pure)
src/ui/element.zig      Element tree, builders, arena                        (pure)
src/ui/hit.zig         hit-testing, hover/active/focus state machine         (pure)
src/ui/paint.zig        tree -> gris.Canvas calls (behind a Painter interface so tests record the calls)
src/ui/app.zig          App, Window handle, Cx, entities, frame loop, dirty tracking
src/ui/widgets/         button, label, checkbox, scroll view, list, tooltip, then text input
src/ui/root.zig         public interface
examples/ui_demo.zig    runnable prototype
```

Everything except `app.zig` and the real `Painter` needs no window, so the tests run in CI without a GPU. `app.zig` is tested with
gris's headless window and `Window.inject`.

### Text width and scroll offsets (element.zig, paint.zig)

- A text leaf measures through `text.wrap` at the width layout asks about. For drawing it is re-wrapped at its own content-box
  width, capped by the content-box width of the element it sits in: an item whose max-content width overflows its container still
  draws its lines inside that container.
- `ScrollState` keeps offsets by element `key` between frames. A `.scroll` element shifts its children in the scene and in painting
  (never in layout), so `absoluteRect` is the layout position plus every ancestor's offset.

### The frame loop (app.zig)

`Core.frame` is pure (no window, no GPU). It feeds the frame's events through `hit.State` against the previous build, runs
the handlers of the resulting interactions (a scroll offset moves before its handler), and then rebuilds the tree only when
something that can change what is drawn changed: the first frame, new bounds, a handler that ran, a scroll offset that moved,
focus/press/release, a hover change that a hover or active look (or a hover handler) depends on, or a dirty entity. A rebuild
resets the frame arena, runs `root.render` and lays the tree out; the state then forgets nodes that are gone and re-checks the
pointer, dispatching what that produces without a second rebuild. `render` asks for a later frame with
`cx.requestFrameAfter(seconds)`; the frame result carries the smallest request back to `App`.

A hover change is a rebuild reason when the old or new target (or an ancestor) has a hover or active look or a hover handler.
Painting always reads the live `hit.State`, so a hover over an element without such a look never needs a rebuild.

`App.run` owns the window, the `Gpu`, the `Fonts` and the `Core`. It asks `Window.nextFrame` for frames, passes the events, the
bounds, the pointer and a monotonic millisecond count to `Core.frame`, closes the window on `quit`, schedules the requested
frame with `Window.requestFrameAfter`, and paints every frame it is handed (an expose needs pixels) through
`paint.GrisPainter`, after filling the frame with the background colour.

## What gris lacks that ui needs (additive only)

- Image/texture drawing and icons (milestone 2; milestone 1 draws shapes and text).
- Box shadow (a blurred rounded rect) and per-corner radii: later, as `RectStyle` fields with defaults.
- Pointer capture (`Window.capturePointer` is a no-op): needed for drags and sliders; the ui can approximate by tracking the active element.
- Font fallback in `measure`, so layout matches drawing (listed in `gris-rework.md`).
- Wrapped text measurement (the ui does word wrapping with `Font.measure`).

## Not goals

Shaping, bidi, ligatures (same limit as gris), a web view, accessibility tree (design the node tree so it can be added), macOS backend.

## Status (2026-11-18)

Done and tested (`zig build test-ui`): style, flexbox layout with fit-content, text wrapping, entity store with dirty tracking, hit-testing and
focus/click/drag/scroll state, the element builders, scroll state, painting through a `Painter`, the frame loop `Core` / `App.run`, and the
`widgets` module: `button`, `checkbox`, `input` (with the pure `TextField` model: codepoint cursors, selection, backspace/delete, arrows
and ctrl+a, and a caret drawn only while the input has focus) and `virtualList` (a scroll view of any row count that builds only the
visible rows plus overscan; `visibleRange` is the pure calculation). Focus is exposed to a render as `Cx.focused_key` / `cx.isFocused(key)`,
read from the focused node of the previous build, and the scroll offset of a view as `cx.scrollOffset(key)`, so a render can choose what
to build from it. After each rebuild `Core` clamps every stored scroll offset to its view's new content (`contentSize - viewport`), so a
list that shrinks cannot leave the view scrolled past its end. `examples/ui_demo.zig` shows a checkbox, an input and a 100000-row
virtualized list next to the counter.
Try it: `zig build run-ui-demo` (`examples/ui_demo.zig`).

Known limits and next steps:
- Widgets still missing: tooltip; multi-line input, mouse selection and clipboard are not implemented.
- Min-content: an auto-width row item shrinks down to its longest unbreakable run (`Tree.minContentWidth`, asked of a leaf's measure as `measure(ctx, 0)`), so long texts side by side wrap. Items still do not break a word.
- Images, icons, shadows, per-corner radii, animation helpers, pointer cursors per element, clipboard and IME wiring.
- `App.run` itself is only exercised by the demo (it needs a window); `Core` plus painting through a real `Gpu` is covered by a headless pixel test.
- Layout limits: negative margins are clamped to 0; the width of an absolute child with `auto` width is its max-content, not fit-content; a wrapped column with an auto width can measure its height at a different width than it is laid out at.
- A `Core` must not be moved after its first frame (elements point at `core.ctx`).
- The font `sans-serif` (NotoSans-Regular.ttf here) fails with `FT_New_Face failed` in gris's `Gpu` font load, so the demo asks for `monospace`.
  The failure is in gris, not in `ui`, and fugon is not affected (it uses `monospace`).

## Next steps, in the order I would take them (not started)

1. Images and icons (gris needs texture drawing first, additive), then box shadows and per-corner radii (`RectStyle` fields with defaults).
2. Per-element mouse cursors, clipboard, mouse selection and IME in `input`; a multi-line input after that.
3. Tooltip (an absolute element shown after a hover delay: `cx.requestFrameAfter` already exists for the timer).
4. Animation helpers on top of `requestFrameAfter`.
5. A decision on `AGENTS.md`: it exists untracked in the primary gris checkout (`main`) and in this branch, so merging `claude/ui` into `main` needs that copy removed or committed first.

Working method for every unit: skeleton and tests first (seen failing), an OpenCode run in its own worktree, then validate the diff and the tests in Debug, ReleaseSafe and ReleaseFast, plus `zig build test` for gris, before merging.

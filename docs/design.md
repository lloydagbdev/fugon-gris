# gris: design

gris is the windowing, GPU and drawing layer under the Fugon editor and the prototypes around it: native windows and
input, a GPU renderer, font lookup and glyph rasterization, and a canvas to draw on. This document describes what gris
is meant to be, what exists today, what is missing, and how the planned rework gets from one to the other.

**Nothing in this document is decided yet.** Only two kinds of statement are firm:

- **Facts about fugon-gris:** [what exists](#4-what-exists), [the dependencies of today](#52-today) and the gaps
  themselves. They describe code that exists and has been read.
- **Decisions:** recorded in [the decisions log](#9-decisions), each from a probe's verdict in grisx. The log is empty.

Everything else (principles, layering, dependency candidates, the ideas against each gap, the order) is a starting idea:
mostly how fugon-gris already works, or the obvious next step from it. It is written plainly so it can be argued with,
and it stays open until a probe or a real call site settles it.

Three repositories are involved (see [repositories](#71-repositories)):

- **fugon-gris** (`ssh://git@code.nukli.dev:2222/fugon-dev/fugon-gris.git`): today's gris, in two states that go in
  different directions (see [what exists](#4-what-exists)): `b9e9e9c`, a thin window and drawing layer, and
  `e603914` (its `main` since 21 November 2026), a fuller toolkit with an app loop, widget models and a text grid. The
  paths in this document refer to `b9e9e9c` unless they say otherwise. The history before the extraction is in the
  fugon repository, up to fugon commit `1ed1e61`.
- **gris** (`ssh://git@code.nukli.dev:2222/lloyd/gris.git`): the reworked gris. Empty until the first validated pieces.
- **grisx** (`ssh://git@code.nukli.dev:2222/lloyd/grisx.git`): probes and validations.

Contents:

1. [Goals and users](#1-goals-and-users)
2. [Principles](#2-starting-principles)
3. [Scope and layering](#3-scope-and-layering-a-first-idea)
4. [What exists](#4-what-exists)
5. [Dependencies](#5-dependencies)
6. [Gaps](#6-gaps)
7. [The rework](#7-the-rework)
8. [Open questions](#8-open-questions)
9. [Decisions](#9-decisions)

## 1. Goals and users

Users, now and planned:

- **Fugon** (the editor). Does not depend on gris at the moment: fugon `d2f1fe9` (25 November 2026) depends only on
  libvaxis, for a terminal interface. A desktop fugon would be a user of the reworked gris.
- **Prototypes** built on gris, directly or through `ui` (`src/ui`, experimental).
- **A word processor** (planned, near future): simpler and lighter than Word, centred on a semantic document model (an
  IR/AST) that is independent of any file format but rich enough for Typst, AsciiDoc, Markdown (lossy) and others.
  Import, export and PDF output belong to it, not to gris, and may rely on third-party tools (a Typst compiler, for
  example). It sets most of the requirements below that an editor of code alone would not: proportional and mixed
  fonts, real text shaping, bidi, images, many sizes and zoom, rich clipboard, file dialogs, printing and accessibility.

Goals:

- **Light.** OS libraries first; a few small C libraries where the OS has nothing usable on every platform; no large
  frameworks. See [dependencies](#5-dependencies).
- **Native.** Real platform windows, input methods, clipboard, decorations and snap layouts, not an emulation.
- **Idle at zero.** Nothing runs or draws unless there is a reason (input, a timer, a wake).
- **Testable without a display.** Headless windows, injected input and pixel readback; pure code wherever possible.
- **Same output everywhere.** A document breaks lines and pages the same way on every platform, and pixel tests mean the
  same thing on each. (How is open: see [dependencies](#53-candidates).)

Non-goals:

- A widget toolkit or layout system (that is `ui` or the application).
- 3D, game rendering, a scene graph or a retained-mode compositor.
- Mobile platforms and the web.

## 2. Starting principles

How fugon-gris `b9e9e9c` works. They are the default for the rework, kept unless a probe or a real call site shows a
reason to change one. `e603914` already departs from the first (its loop calls the app's handlers) and from the scope
in [section 3](#3-scope-and-layering-a-first-idea) (widgets and the grid are inside gris); both are
[open questions](#8-open-questions).

- **Pull-based loop, plain values.** `while (window.nextFrame()) |frame| { ... }`: the frame carries the events, the
  bounds, the scale, the pointer and why it was handed out. gris never draws, clears, resizes or calls back on the app's
  behalf.
- **Immediate-mode drawing.** A `Canvas` per frame; the app draws everything it wants seen. Caching (glyphs, textures,
  batches) is gris's business and invisible to the app.
- **Pure where it can be.** Anything that needs no window, GPU or font file (geometry, hit-testing, atlas bookkeeping,
  title bar layout) is pure and tested as such.
- **Backends chosen at compile time.** No runtime dispatch or interface objects; a `switch` over platforms, with a
  contract each backend meets.
- **Any input, no panic.** Sizes may be NaN, negative or huge; bytes may be malformed; results stay finite and nothing
  crashes.
- **Failures reach the caller.** Errors are returned, not swallowed. Where one cannot be returned (a draw call), it is
  recorded and reported at the next point that can return one.
- **No hidden global state** (a goal: the current code still has some, see [gaps](#6-gaps)).

## 3. Scope and layering: a first idea

The test and the layers below follow from how fugon-gris is split today and from the users in [section 1](#1-goals-and-users).
They are a starting point; where text layout lives, in particular, is [open](#8-open-questions).

```
application (fugon, the word processor, prototypes)
    ui            widgets, layout, title bar behaviour        (pure + Canvas)
    text layout   paragraphs, styled runs, line breaking,     (pure + shaped runs)
                  pagination
word processor  document model (IR/AST), import and export    (no window, GPU or font file needed;
                (Typst, AsciiDoc, Markdown), PDF output        may use third-party tools)
gris            windows, input, clipboard, dialogs, GPU, canvas, fonts, shaping
OS              Wayland/X11, Win32, Cocoa; GL/Metal; FreeType/fontconfig, DirectWrite, CoreText
```

The test for what belongs in gris: **if something needs a window, a GPU or a font file, it is gris. If it needs only the
vocabulary types (`Rect`, `Point`, `Color`), shaped text and a `Canvas` to draw on, it is above gris.**

- In gris: the platform backends, `Window`, `Gpu`, `Canvas`, `Fonts`, shaping (it reads font files), and the shared
  vocabulary in `geom`. The platform's hit vocabulary (`Region`, `Hit`, `setRegions`) is gris too, because the system
  consumes it.
- Not in gris: layout, widgets (menus, line edit, drag handling), tile and split models, the glyph grid, paragraph layout
  and pagination, the title bar's layout, hover/press state and drawing, and anything about documents: the document
  model, file formats, conversion to and from clipboard formats, PDF output. `chrome.zig` is in gris for now only
  because `ui` does not have it yet; it moves there, leaving the region types behind.
- Why: pure code is testable without a window; gris stays small; the layers change at different rates; and the module
  boundary (`ui` imports `gris`, never the reverse) enforces the direction. The glyph grid in particular is closer to the
  editor and to how services draw screens than to a toolkit.
- Text layout is its own module rather than part of `ui` because it is pure (shaped runs in, lines and pages out) and
  tested without a window, and because more than one user needs it: `ui`'s widgets and the word processor's document
  view.

## 4. What exists

Sections 4.1 to 4.4 describe fugon-gris at commit `b9e9e9c`, and paths are relative to it: about 12,800 lines of Zig
and a few small C shims; tests pass headless (`zig build test`). Section 4.5 describes `e603914`, which reuses the same
low-level code under a different interface.

### 4.1 Public interface (`src/root.zig`)

A thin layer (`event.zig`, `window.zig`, `gpu.zig`, `fonts.zig`, `chrome.zig`, `geom.zig`) over internals that came from
an earlier prototype and are **not yet reshaped**. The interface was designed from fugon's call site (in the fugon
repository: `src/desktop/main.zig`, `src/proposal.zig`), not from the internals, so the two do not match everywhere.

| Area | Types | What they do |
|---|---|---|
| Window and loop | `Window`, `Size`, `Frame`, `Reason` | `init` with title, app id, size, `decorations` (`system` or `none`), resize band, vsync, `headless`. `nextFrame` sleeps until there is a reason and returns the frame. `poll`/`wait`, `requestFrame`, `requestFrameAfter`, `close`, `wake` (thread-safe), `watchFds`. |
| Window properties | | `setTitle`, `setCursor`, `setDragRegions` (rectangles only), `capturePointer` (no-op for now). |
| Input | `Event`, `Key`, `Mods`, `Action`, `MouseButton`, `Cursor`, `Preedit` | Events: `close`, `key` (US-QWERTY position plus the character it types on the user's layout), `text` (one codepoint), `preedit`, `button`, `scroll`, `focus`. Pointer position is frame state, not an event. Key actions: press, repeat, release. |
| Clipboard and IME | | `clipboard`/`setClipboard`, `primary`/`setPrimary` (plain text), `setImeRect`, `setImeEnabled`. |
| Tests | | `inject` queues any event except `close`; `Gpu.readPixels` and `setCapture`. |
| Drawing | `Gpu`, `Canvas`, `RectStyle`, `Color` | `Gpu.init` from the first window; `begin` returns a `Canvas` or null (zero-sized window). `Canvas`: `rect` (fill, border, radius), `line`, `save`/`restore`, `clip`, `translate`, `text` (returns the pen's x, so styled runs chain), `end` (flushes and presents). |
| Geometry | `Point`, `Rect` | Logical pixels, origin top-left, y down. `Rect` has slicing (`takeLeft`, `splitH`, `cell`), insets, placement and intersection. |
| Fonts | `Fonts`, `Font`, `FontDesc`, `Metrics` | Load by family, size, bold, italic, or file, with a fallback list. `Font.metrics`, `Font.measure` (one line). CPU only. |
| Decorations | `chrome` | Pure geometry of an app-drawn title bar: `Style`, `layoutOf`, `partAt`, `titleX`, `regions`. |

### 4.2 Internals

| Directory | What | State |
|---|---|---|
| `platform/` | `window.zig` (one `Window` over a tagged union of backends: Wayland, X11, Win32, headless), `wayland.zig` (about 2,300 lines), `x11.zig` (1,130), `win32.zig` (1,250), `win32_frame.zig` (frameless window hit-testing and snap layouts), `headless.zig`, `clipboard.zig`, `hit.zig`, `wake.zig` (self-pipe), `watchfds.zig`, `time.zig`, `native.zig` (what a GPU surface draws into, with a placeholder `cocoa` variant) | Works. Only Wayland has been run on the current interface. Has global state. |
| `render/gpu.zig` | The one place that names a GPU backend, and the contract a backend meets (`Renderer`, `Surface`, `Texture`, `Format`, `Color`) | Keep. The base for a Metal backend. |
| `render/gl/` | OpenGL 3.3 renderer: one vertex buffer per frame, drawn in as few calls as textures and blending allow; rounded rectangles and segments as signed-distance shapes; EGL (Wayland), GLX (X11), WGL (Windows); offscreen targets | Works. One surface per `Gpu`. |
| `render/font/` | Rasterizer (FreeType and fontconfig on Linux, DirectWrite on Windows, through C shims), glyph atlas (RGB coverage for subpixel text, a few pages, least-recently-used page eviction by generation), packer, page bookkeeping (pure) | Works. Atlas is per surface; glyphs looked up one codepoint at a time. |
| `render/paint/` | The painter under `Canvas`: rectangles, lines, circles, polygons, paths (`raster.zig`, `path.zig`, about 730 lines, CPU-rasterized), clip stack, transforms, opacity, window corners, text with per-glyph fallback, a per-font memo of glyph indices and advances | Works. Much of it is not exposed. |
| `input/` | Keys, modifiers, actions; the old app layer's `Pointer`, `Input`, `Button` | `keys.zig` keeps; most of `pointer.zig` is a leftover. |
| `geom/` | `Rect`, `Point`, `Align`, `Halves` | Keep. |

### 4.3 How a frame works

1. `nextFrame` polls without sleeping when a frame is already owed, otherwise waits on the display connection, the wake
   pipe, the watched descriptors and the timer.
2. It converts platform events into `Event` values, turns composition state into `preedit` events when it changes, and
   reports a close request without closing.
3. It records why the frame is owed (`Reason`) and returns the frame. The first frame comes immediately.
4. The app calls `gpu.begin`, draws on the `Canvas`, and `end` flushes the batch and presents.

### 4.4 Platform status

| Platform | Window and input | GPU | Fonts | Run on the current interface |
|---|---|---|---|---|
| Linux, Wayland | Yes, including fractional scale, text-input v3, primary selection, server-side decoration negotiation | GL via EGL | FreeType, fontconfig | Yes: opens, draws, idles at 0% CPU |
| Linux, X11 | Yes, including XIM input methods | GL via GLX | FreeType, fontconfig | No (compiles) |
| Windows | Yes, including IMM input, frameless windows with snap layouts | GL via WGL | DirectWrite | No (cross-compiles and links) |
| macOS | No | No | No | The build refuses it (`gris: unsupported target`) |
| Headless | Injected input only | GL offscreen | As the host | Yes: used by the tests |

### 4.5 fugon-gris `main` (`e603914`): the toolkit shape

Committed on 21 November 2026 on top of `b9e9e9c`, about 18,000 lines. Its tests and its layer check pass headless
(checked on 10 December 2026: `zig build test`, `zig build check-layers`). It keeps `platform/` and most of `render/`
from `b9e9e9c` nearly unchanged and replaces the interface:

- **One module, `gris` (`src/gris.zig`)**, replacing `src/root.zig` (`Window`, `Gpu`, the CPU-only `Fonts` and
  `chrome` as geometry are gone). The tiers are directories (`geom`, `input`, `model`, `platform`, `render`, `app`,
  `grid`), and `zig build check-layers` fails when a tier imports a higher one.
- **An app loop that calls the app.** `gris.run(App, &app, init, config)` drives an app struct's `input`, `update`
  and `draw` handlers; `update` gets a `Context` (the one object that changes things), `draw` a read-only `Frame` and
  a `Canvas`. Pacing is event-driven, with pointer motion capped at 60 draws a second and `setAnimating` for ~60 Hz.
- **Several windows** (`Context.openWindow`, `closeWindow`, up to 8, X11 and Wayland only). They share one GL context,
  surface, canvas and the fonts, on one thread: the device and target split is still to do.
- **Window controls and regions on `Context`:** `minimize`, `maximize`, `restore`, `isMaximized`, `setRegions` with
  hit kinds, `edgeCursor`.
- **The title bar ported** (`app/chrome.zig`, 801 lines): `Titlebar.step`, `draw`, `drawBorder`, reserved rectangles,
  `Style`. Opt-in with `Config.frame = .custom`.
- **Widget models** that hold state and do not draw: `Menu`, `LineEdit`, `Drag`. A colour `Theme`.
- **A text grid** (`gris.grid`): cells of one monospace font, styled runs, a cursor, a scrollable view, cell widths
  for wide and combining characters.
- **Fonts on the canvas only:** two faces per run (`sans`, `mono`), more with `Context.loadSystemFont`. Fonts are no
  longer loaded twice, but there is no measuring without a GPU surface.
- **Pointer state per frame** (`Pointer`: position, motion, button states, click count) next to typed `Input` events.
- **Tests that drive the real loop:** `gris.testing.Engine` and `Driver` (key, text, move, press, click, read a pixel)
  against a headless window. `Config.env_prefix` names the debug switches (headless, screenshot, scale, Linux backend).
- **macOS placeholders:** `platform/cocoa.zig`, `render/metal/`, `render/font/coretext.zig` declare the contracts and
  compile everywhere; nothing is written behind them.

Loose ends in it: its README links `docs/design/restructure.md`, which is not in the repository; it keeps
`docs/gris-rework.md`, which says widgets and the grid do not belong in gris; some notes still use older names (`gfx`,
`glyph_grid`); and `AGENTS.md`'s rule that `src/root.zig` is frozen for fugon no longer has a `src/root.zig` to apply
to.

## 5. Dependencies

### 5.1 Policy

1. **OS libraries first.** Use what ships with the system.
2. **Small C libraries, built from source by `zig build`, only where the OS has nothing usable on every platform.**
   Pinned in `build.zig.zon`. On Linux, link the system copy instead where distributions ship one.
3. **No large frameworks:** no Skia, ICU, GLib/GTK, Qt or SDL. The one exception being considered is SDL3 under gris's
   interface if a native macOS backend proves too costly ([open questions](#8-open-questions)).

The policy is the user's stated aim (gris stays light), not an architecture decision; the libraries below are judged
against it.
4. **No dependency for convenience alone.** A library has to solve something that is large, subtle or
   platform-specific (shaping, bidi, Unicode line breaking, safe image decoding).

### 5.2 Today

| Platform | Libraries | Build tools |
|---|---|---|
| Linux | GL, EGL, freetype, fontconfig, X11, wayland-client, wayland-egl, wayland-cursor, xkbcommon | `wayland-scanner` and the wayland-protocols XML (xdg-shell, xdg-decoration, fractional-scale, viewporter, text-input v3, primary-selection) |
| Windows | opengl32, gdi32, user32, ole32, imm32, dwrite, plus libc++ for the DirectWrite shim | — |

All OS libraries. Nothing is vendored.

### 5.3 Candidates

Libraries that would close gaps under the policy above. Each is a candidate until a probe gives a verdict; the
alternatives are listed where there are real ones.

| Library | Why | Linux | Windows | macOS |
|---|---|---|---|---|
| HarfBuzz | Shaping (kerning, ligatures, marks, complex scripts) on every platform, so layout is identical everywhere | system `libharfbuzz` | built by zig | built by zig |
| SheenBidi | Bidi (Unicode bidirectional algorithm): smaller than FriBidi, no GLib | built by zig | built by zig | built by zig |
| libunibreak | Line, word and grapheme boundaries, instead of ICU | built by zig | built by zig | built by zig |
| Wuffs (or stb_image) | Image decoding. Wuffs is memory-safe, which fits "any bytes in, no panic" | built by zig | WIC (OS) is an alternative | ImageIO (OS) is an alternative |
| D-Bus | Portals (file dialogs, settings and theme, open URI, print) and AT-SPI (screen readers) | system `libdbus`, or a minimal client in Zig | — | — |
| Hunspell (optional) | Spellcheck. Could live in the word processor, not gris | system or built by zig | built by zig, or the OS spellchecker | built by zig, or `NSSpellChecker` |
| libcups (optional) | The print dialog's job without the portal | system | — | — |
| macOS frameworks | The macOS backend | — | — | AppKit, Metal, QuartzCore, CoreText (OS) |

Shaping is the main open choice. The leading idea is HarfBuzz on every platform, because the native shapers
(DirectWrite, CoreText) give slightly different advances, and in a document that moves line breaks and then page breaks.
The alternative is native shaping on Windows and macOS (no extra library there, at the cost of three code paths and
layout that differs by platform), with HarfBuzz only on Linux, where it is the system's shaper anyway. Probe 03 decides.
Font lookup and rasterization stay native in either case, as in fugon-gris.

## 6. Gaps

The gaps are facts about fugon-gris. The status says what fugon-gris has; the starting idea against each gap is one way to
close it, usually the obvious one given the existing code, and not a decision.

Status:

- **Keep:** works at a low level; a candidate to reuse.
- **Rework:** works, but the interface or structure likely changes.
- **Add:** missing.

### 6.1 Platform and windows

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| X11 and Win32 never run on the current interface | Keep, verify | Run them; CI (Linux; Windows by cross-compiling, then natively) | — |
| No macOS backend | Add | Cocoa window, Metal renderer meeting `render/gpu.zig`'s contract, CoreText rasterizer behind `rasterizer.zig`. `native.zig` already has the `cocoa` variant. A macOS CI runner builds and tests it without owning a Mac. `e603914` has placeholders declaring the three contracts, nothing behind them | OS |
| Hidden global state: the Wayland connection, the Win32 window class registration, the shared GL context, the wake pipe and the watched descriptor set are process-wide | Rework | An explicit context object (`App`) that owns them | — |
| One `Gpu` serves one window; `begin` returns null for any other | Rework | Split the GL surface into a device (context, shaders, buffers, glyph atlas) and per-window targets. `e603914` shares one context, surface and canvas between up to 8 windows: the split is still to do | — |
| No waiting on several windows | Add | `nextFrame` over a set of windows (for example `gris.nextFrame(&.{ &a, &b })`) returning which window the frame is for. Addressed differently in `e603914`: its loop serves every window and runs the handlers once per window (X11 and Wayland only) | — |
| `Window.create` returns a heap pointer and the backends re-point their callbacks afterwards (`claim()`) | Rework | Initialize in place, or a stable address by construction | — |
| `wake` is safe from another thread only while the `Window` does not move | Rework | Follows from a stable address | — |
| Backends agree by convention only (`inline else`) | Rework | A compile-time check that each backend has every function, so one not being built still fails. `e603914` compiles the Metal placeholders everywhere to keep their contract in step, and checks the tiers' imports, but does not check the window backends | — |
| `Window.init` alone does not show a window on Wayland: it is mapped only once it has a buffer. `nextFrame` hands out the first frame at once for this reason, but a loop built on `poll`/`wait` must draw before waiting. (Presenting a cleared frame at the end of `wayland.Window.create` was tried and not kept) | Rework | Fix it in the backend, or make it a documented rule of the loop | — |
| `Window.poll` and `Window.wait` only pump the platform: they do not collect events, so a loop built on them receives no input | Rework | Make them full halves of `nextFrame`, or remove them | — |
| No monitors, DPI changes, fullscreen | Add | List monitors and their scale, report scale changes, fullscreen | OS |
| Window controls: `minimize`, `maximize`, `restore`, `isMaximized`; `setRegions` with hit kinds (caption, resize edges, the three buttons) instead of `setDragRegions`, which takes rectangles only; resize cursors from the hit under the pointer (`platform/event.zig: cursorForHit`). The platform layer already understands the full vocabulary, which is what makes snap layouts work on Windows 11 | Add | Expose what is internal. Addressed in `e603914` (`app/context.zig`) | — |
| Title bar behaviour and drawing: hover, press, double-click to maximize, reserved rectangles, title and control icons, `drawBorder`. In fugon's history at `715bff4`, `src/gris/app/chrome.zig` (`Titlebar.step`, `Titlebar.draw`, `Titlebar.drawBorder`) | Add, in `ui` | Port onto `chrome`'s geometry; `chrome` itself moves to `ui`, leaving the region types. Ported in `e603914` (`app/chrome.zig`), but inside gris | — |
| Blocking waits do not take `std.Io` | Rework | Pass `std.Io` through | — |
| No system theme (dark mode, accent color, reduced motion) | Add | Linux settings portal; Windows registry and `UISettings`; macOS `NSAppearance` | D-Bus on Linux |
| Large backend files (`wayland.zig` about 2,300 lines) | Rework | Split by concern (connection, window, input, clipboard, IME) | — |
| Doc comments in the platform code describe the old design (regions, wake, "the app") | Rework | Rewrite with the interface | — |

### 6.2 Input

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| `capturePointer` is a no-op | Add | Wire the X11 grabs and Win32 `SetCapture` that exist in the backends; Wayland pointer constraints | OS |
| Pointer movement is not an event (position is frame state), and leaving the window only shows as `pointer = null` | Keep, document | Enough for drawing; a drag that needs every intermediate point would need motion events. `e603914` adds per-frame motion and click counts (`Pointer`) | — |
| `Preedit.cursor` is a single offset; the platforms report a range | Rework | Report the range | — |
| Scrolling is one delta | Add | High-resolution and precise deltas (Wayland `axis_value120`, Win32 high-resolution wheel, touchpads), and whether a delta is in lines or pixels | OS |
| No touch or pen | Add, later | Wayland touch and tablet, Win32 `WM_POINTER` | OS |
| Key handling consistent across backends | Keep, verify | Tests through `inject` on every backend | xkbcommon (already linked) |

### 6.3 Clipboard, drag and drop, dialogs

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| Clipboard is plain text only | Rework | Several formats per copy (plain text, HTML, RTF, images, an application's own format); read the wanted format lazily. gris carries the bytes and their format names; converting them to and from a document model is the application's | OS |
| Clipboard and headless code use `std.heap.page_allocator`; conversions fail silently (`catch {}`) | Rework | The caller's allocator; errors returned | — |
| No drag and drop | Add | Files and text in, text out (`wl_data_device`, XDND, OLE `IDropTarget`/`IDropSource`, `NSDraggingDestination`) | OS |
| No file open or save dialogs | Add | Linux: the FileChooser portal; Windows: `IFileDialog`; macOS: `NSOpenPanel`/`NSSavePanel` | D-Bus on Linux |
| No way to open a URL or file in the default application | Add | Linux: the OpenURI portal; Windows: `ShellExecute`; macOS: `NSWorkspace` | D-Bus on Linux |
| No print dialog | Add | Show the system's print dialog and hand it a document the application produced (a PDF, or page images). Linux: the Print portal (or CUPS); Windows: `PrintDlgEx` and XPS; macOS: `NSPrintOperation`. Producing the pages is not gris | OS; D-Bus on Linux; optional libcups |

### 6.4 Rendering

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| GL renderer, batching, clip and transform | Keep | Reshape for the device and target split | — |
| No image or texture drawing, no icons | Add | Texture upload and `Canvas.image(rect, texture, source, opacity)`; decoding in a separate module | Wuffs or stb_image; WIC/ImageIO |
| Vector paths internal (`raster.zig`, `path.zig`); unused painter methods (`fillCircle`, `fillPolygon`, `fillPath`, `strokePath`, `scale`, `setWindowCorners`, `unloadFont`, `glyphAt`, `snapX`, `snapY`) | Rework | Expose what the users need (paths for underlines, shapes, anti-aliased borders; scale for zoom), cut the rest | — |
| The window's rounded corners (`setWindowCorners` exists, unexposed) | Add | Expose on `Canvas` or `Window` | — |
| Shadows | Add | Blurred rectangle shadows in the shader | — |
| `Canvas.end` and the swap cannot report failure; a lost GPU context has no path to the caller | Rework | `end` returns an error; a way to recreate the device | — |
| Offscreen targets (`offscreen.zig`) not exposed | Rework | Render into a texture (page thumbnails, cached pages) | — |
| No Metal | Add | macOS renderer | OS |
| No Vulkan or Direct3D | Not a candidate now | GL and Metal look enough for documents and editors; revisit if GL drivers or Metal's absence elsewhere cause trouble | — |

### 6.5 Fonts and text

The largest area for the word processor.

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| Each font is loaded twice: `Fonts` is CPU-only, and a `Gpu` loads its own copy into its canvas on first draw | Rework | A `Font` becomes a CPU object (face, metrics, advances); the `Gpu` rasterizes and uploads glyphs on demand when a canvas draws them. `e603914` removes the double load by keeping fonts on the canvas only, at the cost of measuring without a GPU | — |
| The glyph atlas is per surface and not keyed by scale | Rework | Key by (face, size, scale, subpixel position) so a window moving between screens keeps sharp text; shared across windows by the device | — |
| Zoom through many sizes | Rework | Grayscale or path-drawn glyphs at large sizes; the atlas already recycles pages | — |
| Rasterizers (FreeType, DirectWrite), packer, page bookkeeping | Keep | — | — |
| System font lookup | Keep, extend | List all families (a font picker), weights and styles beyond bold and italic | OS |
| No shaping: one codepoint at a time, so no ligatures, combining marks, complex scripts or emoji sequences. A deliberate limit until now | Add | HarfBuzz on every platform | HarfBuzz |
| No bidi | Add | Directional runs per paragraph, reordered per line | SheenBidi |
| No line, word or grapheme boundaries | Add | Line breaking, caret movement, selection | libunibreak |
| Fallback is per glyph, and `Font.measure` ignores fallback fonts, so it can differ from what is drawn | Rework | Split text into runs by font and script, shape each run; measuring and drawing take the same path | — |
| No color emoji | Add | COLR, CBDT and sbix glyphs as color bitmaps in the atlas | FreeType (linked); DirectWrite color glyphs |
| No font features | Add | Ligatures on or off, tabular figures, small caps, passed to HarfBuzz | — |
| `Canvas.text` takes a string | Rework | Also draw shaped runs (glyph ids and positions) produced by text layout | — |
| Shaping results are not data the caller can keep | Add | Shaped runs as plain values (face, glyph ids, advances, offsets, cluster mapping back to the text), so text layout, hit-testing and any other consumer work from the same glyphs as the screen | — |
| No access to a face's data or design metrics | Add | A face's file path or bytes, and metrics in font units (units per em) as well as pixels, for consumers outside the GPU (an exporter embedding fonts, layout that must not depend on screen scale) | — |
| Paragraph layout and pagination | Add, above gris | The text layout module (see [scope](#3-scope-and-layering-a-first-idea)), pure and tested without a window | — |

### 6.6 Documents (not gris)

The document model, file formats and PDF output belong to the word processor (see [goals](#1-goals-and-users)), and may
use third-party tools. gris's part is limited to what they need from below, listed where it belongs: font data and
shaped runs as values (6.5), clipboard formats as bytes (6.3), and the print dialog (6.3).

### 6.7 Accessibility

| Gap | Status | Starting idea | Deps |
|---|---|---|---|
| No screen reader support | Add | A tree of accessible nodes the application supplies each frame or on change; backends for UI Automation (Windows), NSAccessibility (macOS), AT-SPI (Linux) | OS; D-Bus. AccessKit (C API) is an alternative but brings a Rust build |
| IME caret rectangle | Keep | `setImeRect` exists | — |

### 6.8 Errors and lifecycle

| Gap | Status | Starting idea |
|---|---|---|
| An event that cannot be stored (out of memory) is dropped silently | Rework | A fixed-capacity queue, or report the drop |
| `catch {}` and `catch return` in the platform code hide failures (clipboard conversions, poll calls) | Rework | Errors reach the caller, or are logged where they cannot be returned |
| A lost display connection ends the loop with no reason given | Rework | Report it (an error, or a reason on the last frame) |

### 6.9 Testing and code layout

| Gap | Status | Starting idea |
|---|---|---|
| Headless windows, `inject`, `readPixels` | Keep | — |
| No CI | Add | Linux headless; Windows cross-compiled, then on a Windows runner; macOS once the backend exists |
| No pixel tests for text | Add | Possible once layout is identical on every platform (HarfBuzz everywhere) and the tests use bundled fonts |
| `input/pointer.zig` keeps the old app layer's `Pointer`, `Input`, `Button`; only `KeyEvent` is used | Rework | Remove what is unused |
| Facade files sit next to the old directories | Rework | Organize by concept (`window/`, `gpu/`, `fonts/`, `text/`) once the interface settles |

## 7. The rework

### 7.1 Repositories

The rework restarts the project rather than reshaping fugon-gris in place. It uses two new repositories:

- **gris:** the project itself. It starts empty and takes in only pieces that have passed a probe: code from
  fugon-gris that was kept, and new code. Its interface is designed fresh from the call sites.
- **grisx, probes and validations:** small, separate programs that each answer one question before gris commits to an
  answer: does a library integrate cleanly, does an approach work on every platform, is it fast enough, what does it
  cost in size and build time. A probe ends in a verdict (adopt, reject, or adopt with changes), and the verdict and its
  evidence are recorded in grisx, where gris's design can cite them. Probes may be quick and throwaway; gris may not.

**fugon-gris** stays as it is: the source the probes and the new gris take working low-level code from, and the two
interface shapes (`b9e9e9c` and `e603914`) the probes compare. Fugon does not depend on it today; a desktop fugon would
use the new gris.

### 7.2 Rules

- **Nothing enters gris unvalidated.** A piece with an open question (a library, a backend approach, a data structure
  with performance risk) goes through a probe first. Pieces with no open question can be ported directly, with tests.
- **Keep what works at a low level, redesign the interfaces.** The backends' protocol and API handling, the GL renderer,
  the rasterizers and the atlas bookkeeping are taken from fugon-gris; the facades and the way they connect are
  redesigned.
- **Design from call sites.** The interface is written from fugon's and the word processor's use, then the internals are
  made to fit it, not the other way round.
- **Tests first.** Each piece arrives in gris with headless tests; a probe's validation tests can become gris's tests.
- **Docs move with the code.** The design document, the README and the reference are updated in the same change.

### 7.3 Probes

What grisx should answer, roughly in the order gris needs the answers:

| Probe | Question | Feeds |
|---|---|---|
| Loop and context | Which loop shape, from fugon-gris's two: `b9e9e9c`'s `nextFrame` (the app pulls frames) or `e603914`'s `run(App)` (gris calls the app's handlers), judged on a real call site with several windows? Then: do an explicit context object, stable addresses and one GL device with per-window targets work on Wayland, X11 and Windows? | Foundations |
| Backend contract | Does a compile-time interface check over the backends catch a missing function on a platform that is not being built? | Foundations |
| Text stack | HarfBuzz everywhere, or native shapers with HarfBuzz on Linux only? Do the candidates (HarfBuzz, SheenBidi, libunibreak) build with `zig build` on every target, and what do they add in size and build time? Does fallback by run give the same output on Linux and Windows? | Text |
| Atlas keyed by scale | Does the atlas keyed by (face, size, scale, subpixel position) stay within memory and frame time while zooming through many sizes? | Text |
| Paragraph layout | Is a simple paragraph layout with styled runs, line breaking and justification fast enough on long documents? | Text layout |
| Images | Wuffs or stb_image, or the OS decoders: safety on malformed files, size, speed | Rendering |
| D-Bus | `libdbus` or a minimal client in Zig, enough for the file chooser, settings and OpenURI portals | Platform features |
| Rich clipboard and drag and drop | HTML, RTF and image formats round-tripping between gris and other applications on each platform | Platform features |
| Print dialog | Can gris show the system print dialog and hand it a PDF or page images on each platform (Print portal, `PrintDlgEx`, `NSPrintOperation`), without owning how the pages are made? | Platform features |
| Accessibility | Own backends or AccessKit: what each costs to integrate, and whether screen readers read a test document | Accessibility |
| macOS | A native Cocoa, Metal and CoreText window, against SDL3 under the same interface | macOS |

### 7.4 A possible order

By dependency: later steps build on earlier ones. Probes can run in any order; this is the order gris would take in
their results.

1. **Foundations.** The explicit context object, stable addresses, the device and target split, multi-window waiting,
   the compile-time backend check, errors reaching the caller. Everything else builds on these.
2. **Text.** Fonts as CPU objects, the atlas keyed by scale, then HarfBuzz, SheenBidi and libunibreak with fallback by
   run. Then the text layout module above gris. This is the core of the word processor and its biggest risk.
3. **Rendering.** Images, exposed paths and scale, rounded window corners, shadows, offscreen targets.
4. **Platform features.** Pointer capture, multi-format clipboard, drag and drop, file dialogs and other portals,
   monitors and DPI, precise scrolling, window controls and regions, the print dialog.
5. **Verification.** Run X11 and Windows; CI on both.
6. **Accessibility.**
7. **macOS.** As late as the users allow.

## 8. Open questions

Most of these are for a probe to answer (see [probes](#73-probes)).

- **The loop: pull or handlers?** fugon-gris has both. `b9e9e9c`: `while (window.nextFrame()) |frame|`, the app owns
  the loop and gris never calls back. `e603914`: `gris.run(App, ...)` calls `input`, `update` and `draw`, which gives
  pacing, several windows and a test driver for free but makes gris a framework. Probe 01 compares them.
- **Scope: does gris hold widgets, the title bar and a text grid?** `b9e9e9c` and [section 3](#3-scope-and-layering-a-first-idea)
  say no (they go above gris); `e603914` puts them inside, checked by its tier rules. The choice decides whether `ui`
  exists as a separate module.
- **macOS: native backend or SDL3 underneath?** Native means Cocoa, Metal and CoreText (a renderer, a window backend and a
  rasterizer). SDL3 under gris's interface would cover macOS, and could replace the other backends too, at the cost of a
  larger dependency and less control over input methods, decorations and snap layouts. Decide once macOS is on a
  schedule.
- **D-Bus: `libdbus` or a minimal client written in Zig?** Portals and AT-SPI need only a small part of D-Bus.
- **Accessibility: own backends or AccessKit?** AccessKit covers all three platforms but adds a Rust toolchain to the
  build.
- **Vector paths: GPU or CPU?** Today paths are rasterized on the CPU. Enough for underlines and icons; a word processor
  with drawing tools would want them on the GPU.
- **Bundled fonts.** Shipping a default font family would make documents lay out the same on every machine and make text
  pixel tests possible, at the cost of size.
- **Where text layout lives:** in the new gris repository as a separate module, in the word processor, or in its own
  repository.
- **Whose layout is the truth for pages?** If PDF output comes from a third-party tool (a Typst compiler, for example),
  its line and page breaks will differ from gris's text layout. Whether the word processor shows exact pages or a
  reflowing view is its own decision, but it decides whether gris's text layout must ever match another engine's.

## 9. Decisions

Each decision comes from a probe's verdict in grisx (or, where no probe is needed, from a real call site), and names it.
A decision can be reopened by a later probe; the entry then says so rather than being deleted.

| # | Decision | From | Date |
|---|---|---|---|
| — | None yet | — | — |

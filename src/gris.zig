//! `gris`: a small toolkit for GPU-drawn desktop apps. Plain types and functions, not a framework: the app
//! owns the loop and the module keeps no hidden per-widget state.
//!
//! An app is a struct with handlers (`input`, `update`, `draw`; see `run`) and a `main` that calls `run`.
//! `update` gets the `Context` (the one object that can change things); `draw` gets a read-only `Frame`
//! and a `Canvas`.
//!
//! This file is the public surface: one import, flat names, plus one namespace that keeps its own name:
//! `grid` (cells of text). The implementation is one directory per tier; a
//! tier imports only the tiers below it, and `zig build check-layers` enforces it:
//!
//!     geom, input         rectangles and points; keys and pointer events
//!     model               state with no drawing: the widget models (`Menu`, `LineEdit`, `Drag`)
//!     platform            windows and the window system
//!     render              the GPU (`gpu`, `gl`, `metal`), then `font`, then `paint` (canvas, paths)
//!     app                 the loop, context, window frame, headless driver
//!     grid                the cell grid: geometry and runs, and the drawing that needs a `Canvas`
const builtin = @import("builtin");

const loop = @import("app/run.zig");
const ctx = @import("app/context.zig");

/// The window loop: create the window, surface and fonts, then drive the app's handlers until it quits.
pub const run = loop.run;
/// What `run` needs before it starts.
pub const Config = loop.Config;
/// One size of a window icon (`Config.icons`): RGBA pixels.
pub const Icon = @import("platform/icon.zig").Icon;
/// What an app asks of the window and the platform; handed to `input` and `update`.
pub const Context = ctx.Context;
/// What `draw` receives: data about the frame, no drawing methods and no way to change the window.
pub const Frame = ctx.Frame;
/// Identifies one window in a run.
pub const WindowId = ctx.WindowId;
/// What `Context.openWindow` asks for when it opens another window.
pub const WindowOptions = ctx.WindowOptions;
/// Whether closing a secondary window ends the run.
pub const ClosePolicy = ctx.ClosePolicy;
/// Draw timing and CPU use, from `Context.stats`.
pub const Stats = ctx.Stats;

// ---- geometry ----

/// The geometry module: `Rect`, `Point`, `Align` and `Halves` (also flat below).
pub const geom = @import("geom.zig");
/// A rectangle in logical pixels; the type every layout function and signature uses.
pub const Rect = geom.Rect;
/// A position in logical pixels.
pub const Point = geom.Point;
/// Start, centre or end alignment along one axis.
pub const Align = geom.Align;
/// The two halves and the gap of a rectangle split in two (`Rect.splitH`, `Rect.splitV`).
pub const Halves = geom.Halves;

// ---- models and views that keep their own names ----

/// Cells of one monospace font: geometry, styled runs, a cursor and a scrollable view.
pub const grid = @import("grid.zig");

// ---- paint ----

const canvas = @import("render/paint/canvas.zig");
/// An 8-bit-per-channel colour with straight alpha.
pub const Color = @import("render/paint/color.zig").Color;
/// The colour roles tools draw with, so a theme switch names no colour.
pub const Theme = @import("render/paint/theme.zig").Theme;
/// 2D drawing on a GPU surface: rectangles, lines, paths, clipping, transforms and text.
pub const Canvas = canvas.Canvas;
/// How `Canvas.rect` fills and strokes a rectangle.
pub const RectStyle = canvas.RectStyle;
/// Where text sits inside a rectangle, horizontally and vertically.
pub const TextPlace = canvas.TextPlace;
/// A loaded face: glyph cache, metrics and fallback chain.
pub const Font = canvas.Font;
/// A vector path that can be filled or stroked.
pub const Path = canvas.Path;
/// The sans and mono faces loaded for the run.
pub const Fonts = ctx.Fonts;
/// Which of the context's two faces to resize.
pub const FontRole = ctx.FontRole;
/// A font family and pixel size for `Config`.
pub const FontSpec = @import("app/config.zig").FontSpec;

// ---- input ----

const keys = @import("input/keys.zig");
const pointer = @import("input/pointer.zig");
/// A keyboard key, named by its US-QWERTY position.
pub const Key = keys.Key;
/// The modifier keys held during an event.
pub const Mods = keys.Mods;
/// What a key did: press, repeat or release.
pub const Action = keys.Action;
/// Which mouse button an event is about.
pub const MouseButton = keys.MouseButton;
/// A system cursor shape.
pub const Cursor = keys.Cursor;
/// What the user did: keys, buttons, the pointer, and the typed events an app's `input` handler receives.
pub const Input = pointer.Input;
/// A key event: the key, modifiers, action and the character it types.
pub const KeyEvent = pointer.KeyEvent;
/// The state of one mouse button in a frame.
pub const Button = pointer.Button;
/// Pointer position, button states, motion and click count for a frame.
pub const Pointer = pointer.Pointer;

// ---- tools ----

const drag = @import("model/widgets/drag.zig");
/// A left-button drag that carries a value of type `T`.
pub const Drag = drag.Drag;
/// What one frame of a `Drag` did: idle, held, dragging, dropped or cancelled.
pub const DragStep = drag.Step;

const menu = @import("model/widgets/menu.zig");
/// A popup menu as a model (items, selection, placement, hit-testing); the app draws it.
pub const Menu = menu.Menu;
/// One menu row: id, label, enabled flag, separator flag and shortcut hint.
pub const MenuItem = menu.Item;
/// The item and separator heights and the popup width a menu draws with.
pub const MenuMetrics = menu.Metrics;
/// What a click on a menu did: chose an item, stayed inside, or closed outside.
pub const MenuClick = menu.Click;

const line_edit = @import("model/widgets/line_edit.zig");
/// A one-line text field as a model (text, caret, selection); the app draws it.
pub const LineEdit = line_edit.LineEdit;

// ---- window ----

/// The window system a run is using.
pub const Platform = ctx.Platform;
/// Whether the system or the app draws the window frame.
pub const FrameMode = ctx.FrameMode;
/// What frame the app asks for when the run starts.
pub const FramePolicy = @import("app/config.zig").FramePolicy;
/// What the window system can do about the frame.
pub const FrameCaps = @import("app/config.zig").FrameCaps;
/// Which Linux window backend to use: X11, Wayland, or automatic.
pub const LinuxBackend = @import("app/config.zig").LinuxBackend;

/// The window frame when the app draws it (`Config.frame = .custom`): title bar, controls, border. Opt-in.
pub const chrome = @import("app/chrome.zig");

/// The only code that reads the environment or the command line. `run` applies the environment switches
/// itself; an app that wants `--frames N` calls `framesArg` in its own `main`.
pub const debug = struct {
    /// `--frames N` from the command line, or null.
    pub const framesArg = @import("app/debug.zig").framesArg;
};

/// For tests: the loop driven one step at a time against a headless window, with input injected through
/// the context.
pub const testing = struct {
    const helpers = @import("app/testing.zig");
    /// The loop as parts: `create`, `step` until it returns false, `destroy`.
    pub const Engine = helpers.Engine;
    /// An engine for one app with the user's actions as calls: `key`, `text`, `moveTo`, `press`,
    /// `release`, `click`, `pixel`.
    pub const Driver = helpers.Driver;
};

test {
    // a test in a file nothing names is never collected: name every file here
    _ = @import("geom.zig");
    _ = @import("platform/icon.zig");
    _ = @import("grid.zig");
    _ = @import("input/keys.zig");
    _ = @import("input/pointer.zig");
    _ = @import("render/paint/color.zig");
    _ = @import("render/paint/theme.zig");
    _ = @import("model/widgets/drag.zig");
    _ = @import("model/widgets/menu.zig");
    _ = @import("model/widgets/line_edit.zig");
    _ = @import("render/paint/canvas.zig");
    _ = @import("render/paint/raster.zig");
    _ = @import("render/paint/clip.zig");
    _ = @import("render/paint/memo.zig");
    _ = @import("render/paint/path.zig");
    _ = @import("render/paint/font.zig");
    _ = @import("render/gpu.zig");
    _ = @import("app/config.zig");
    _ = @import("app/debug.zig");
    _ = @import("app/context.zig");
    _ = @import("app/run.zig");
    _ = @import("app/chrome.zig");
    _ = @import("app/testing.zig");
    // The macOS placeholders are plain Zig: they compile everywhere, which keeps the Metal contract in
    // step with the GL one.
    _ = @import("render/metal/renderer.zig");
    _ = @import("render/metal/surface.zig");
    _ = @import("render/gl/api.zig");
    _ = @import("render/gl/egl.zig");
    _ = @import("render/gl/offscreen.zig");
    _ = @import("render/font/rasterizer.zig");
    _ = @import("render/font/packer.zig");
    _ = @import("render/font/pages.zig");
    _ = @import("render/font/atlas.zig");
    _ = @import("render/font/glyphs.zig");
    _ = @import("platform/window.zig");
    _ = @import("platform/event.zig");
    _ = @import("platform/hit.zig");
    _ = @import("platform/headless.zig");
    _ = @import("platform/time.zig");
    // POSIX-only (pipes, poll): the Windows backend has its own clipboard and wake
    if (builtin.os.tag != .windows) {
        _ = @import("platform/clipboard.zig");
        _ = @import("platform/wake.zig");
    }
}

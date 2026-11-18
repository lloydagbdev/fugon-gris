//! The application loop: `Core` (pure: events in, handlers run, tree rebuilt when something changed) and `App` (a gris window, a `Gpu` and fonts around it).
//!
//! EXPERIMENTAL (see docs/ui-design.md).
//!
//! ## The frame, in `Core.frame`
//! 1. Each event goes through `hit.State.handle` against the scene of the previous build. The pointer for a button event is the event's own
//!    position, for the others the frame's.
//! 2. Each resulting `Interaction` is dispatched to its target element's handler (`click` -> `handlers.click`, `press`, `drag`, `scroll`, `key`, `text`, `hover`).
//!    A `hover` interaction has two targets: the handler of `to` runs (it is the node hovered now) and so does that of `from` (it lost the hover).
//!    Before the user's `scroll` handler, a `scroll` interaction on an `Overflow.scroll` element with a key moves its offset in `ScrollState` by
//!    `delta * scroll_step` (clamped to the content) whether or not it has a handler.
//!    A handler having run means state may have changed: the tree is rebuilt. Handlers run before the rebuild, so they may mutate app state freely.
//! 3. The tree is rebuilt (`root.render`, then `Built.build`) when: it is the first frame, the bounds changed, a handler ran, a scroll offset moved, `focus`
//!    or `press`/`release` changed (looks may differ), a `hover` changed and the old or new target (or an ancestor of it) has a hover or active look or a
//!    hover handler, or any entity is dirty (`store.anyDirty()`; cleaned after the rebuild). Otherwise nothing is rebuilt and `rebuilt` is false.
//! 4. After a rebuild the interaction state forgets nodes that no longer exist (`sceneChanged`) and re-checks the pointer position (`pointerAt`) so
//!    hover follows a changed tree; those interactions are dispatched too (without triggering another rebuild).
//! 5. The frame arena is reset right before each rebuild, so element pointers stay valid until the next rebuild.
//! 6. `render` may call `cx.requestFrameAfter(seconds)` (animations, caret blink): the result reports the smallest request. A `close` event sets `quit`.
//! 7. `render` returning with `ctx.oom` set makes `frame` return `error.OutOfMemory`; the `Core` stays usable and the next frame retries.
//!
//! `App` owns the window and drives `Core` from `Window.nextFrame`, painting with `paint.paint` through a `GrisPainter` after every frame handed out (not only rebuilt ones: an expose needs pixels).
const std = @import("std");
const gris = @import("gris");
const element = @import("element.zig");
const entity = @import("entity.zig");
const hit = @import("hit.zig");
const paint_mod = @import("paint.zig");

pub const Rect = gris.Rect;
pub const Point = gris.Point;
pub const Color = gris.Color;

/// What a render function gets.
pub const Cx = struct {
    ui: *element.Ctx,
    store: *entity.Store,
    bounds: Rect,
    scale: f32,
    now_ms: u64,
    wake_after: ?f64 = null,
    /// The key of the element that has focus (as of the last build), set by `Core` before each render. Null when nothing
    /// has focus or the focused element has no key.
    focused_key: ?[]const u8 = null,
    /// The scroll offsets of the frame loop (set by `Core` before each render; null in a hand-made `Cx`).
    scroll: ?*const element.ScrollState = null,

    /// The current scroll offset of the scroll view keyed `key` ((0, 0) when unknown). A scroll that moves it rebuilds the tree,
    /// so a render can choose what to build from it (a virtualized list).
    pub fn scrollOffset(cx: *const Cx, key: []const u8) Point {
        const sc = cx.scroll orelse return .{ .x = 0, .y = 0 };
        return sc.get(key);
    }

    /// Whether the element keyed `key` has focus. Focus changes rebuild the tree, so a render can draw a focus ring or a caret.
    pub fn isFocused(cx: *const Cx, key: []const u8) bool {
        const k = cx.focused_key orelse return false;
        return std.mem.eql(u8, k, key);
    }

    pub fn div(cx: *Cx) *element.Element {
        return cx.ui.div();
    }
    pub fn text(cx: *Cx, s: []const u8) *element.Element {
        return cx.ui.text(s);
    }
    /// A text element with `std.fmt` formatting, allocated in the frame arena.
    pub fn print(cx: *Cx, comptime fmt: []const u8, args: anytype) *element.Element {
        const s = std.fmt.allocPrint(cx.ui.arena, fmt, args) catch {
            cx.ui.oom = true;
            return cx.ui.div();
        };
        return cx.ui.text(s);
    }
    /// Asks for another frame in about `seconds` even if nothing happens.
    pub fn requestFrameAfter(cx: *Cx, seconds: f64) void {
        cx.wake_after = if (cx.wake_after) |w| @min(w, seconds) else seconds;
    }
};

/// The function that builds the tree each frame.
pub const Root = struct {
    ctx: ?*anyopaque,
    render: *const fn (ctx: ?*anyopaque, cx: *Cx) *element.Element,

    pub fn of(comptime T: type, ptr: *T, comptime f: fn (*T, *Cx) *element.Element) Root {
        const Tramp = struct {
            fn call(ctx: ?*anyopaque, cx: *Cx) *element.Element {
                return f(@ptrCast(@alignCast(ctx.?)), cx);
            }
        };
        return .{ .ctx = ptr, .render = Tramp.call };
    }
};

pub const Options = struct {
    background: Color = .{ .r = 24, .g = 26, .b = 32 },
    /// Pixels of scroll offset per unit of wheel delta.
    scroll_step: f32 = 40,
};

pub const FrameResult = struct {
    rebuilt: bool = false,
    request_after: ?f64 = null,
    quit: bool = false,
};

pub const Core = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    text_spec: element.TextSpec,
    root: Root,
    opts: Options,
    store: entity.Store,
    built: element.Built,
    scroll: element.ScrollState,
    hit_state: hit.State = .{},
    interactions: std.ArrayList(hit.Interaction) = .empty,
    bounds: Rect = .{},
    has_built: bool = false,
    /// Device pixels per logical pixel, set by the host before `frame`; what `Cx.scale` shows.
    scale: f32 = 1,
    /// The element context of the current build. Elements point at it (`Element.ctx`) and painting reads it, so it must outlive
    /// `rebuild`; do not move the `Core` after the first frame.
    ctx: element.Ctx = undefined,

    pub fn init(gpa: std.mem.Allocator, text_spec: element.TextSpec, root: Root, opts: Options) Core {
        return .{
            .gpa = gpa,
            .arena = std.heap.ArenaAllocator.init(gpa),
            .text_spec = text_spec,
            .root = root,
            .opts = opts,
            .store = entity.Store.init(gpa),
            .built = element.Built.init(gpa),
            .scroll = element.ScrollState.init(gpa),
        };
    }

    pub fn deinit(c: *Core) void {
        c.interactions.deinit(c.gpa);
        c.scroll.deinit();
        c.store.deinit();
        c.built.deinit();
        c.arena.deinit();
        c.interactions = .empty;
    }

    /// One frame. `pointer` is null when it is outside the window.
    pub fn frame(c: *Core, events: []const gris.Event, bounds: Rect, pointer: ?Point, now_ms: u64) !FrameResult {
        var result: FrameResult = .{};
        for (events) |ev| {
            if (ev == .close) result.quit = true;
        }

        // What the events are about to change about looks, so the rebuild decision can see the change.
        const before: LookState = .{ .focused = c.hit_state.focused, .pressed = c.hit_state.pressed };

        // Steps 1 and 2. Handlers run before any rebuild, so they may change app state freely.
        c.interactions.clearRetainingCapacity();
        try c.feed(events, pointer, now_ms);
        var did: Dispatch = .{};
        for (c.interactions.items) |it| {
            const one = try c.dispatch(it);
            did.handler_ran = did.handler_ran or one.handler_ran;
            did.scrolled = did.scrolled or one.scrolled;
            if (it == .hover) {
                did.hover_look = did.hover_look or c.lookMayChange(it.hover.from) or c.lookMayChange(it.hover.to);
            }
        }

        // Step 3.
        if (!c.needsRebuild(bounds, before, did)) return result;

        // Steps 4 and 5: the tree is rebuilt (the arena reset is the rebuild's first act, so the element pointers
        // the steps above used are only now invalid), then the state forgets gone nodes and re-checks the pointer.
        c.interactions.clearRetainingCapacity();
        result.request_after = try c.rebuild(bounds, now_ms);
        result.rebuilt = true;
        c.hit_state.sceneChanged(c.built.count());
        try c.hit_state.pointerAt(c.gpa, &c.built.scene, pointer, &c.interactions);
        for (c.interactions.items) |it| _ = try c.dispatch(it);
        return result;
    }

    /// Step 1: feeds the frame's events through `hit.State` against the scene of the previous build.
    fn feed(c: *Core, events: []const gris.Event, pointer: ?Point, now_ms: u64) !void {
        if (events.len == 0) {
            // gris reports a pointer move as state, not as an event: with no event, the frame's pointer is the move.
            try c.hit_state.pointerAt(c.gpa, &c.built.scene, pointer, &c.interactions);
            return;
        }
        for (events) |ev| {
            // A button event happened where the button is; every other event works on the frame's pointer.
            const at: ?Point = switch (ev) {
                .button => |b| b.pos,
                else => pointer,
            };
            try c.hit_state.handle(c.gpa, &c.built.scene, ev, at, now_ms, &c.interactions);
        }
    }

    /// Step 2: one interaction. A scroll offset moves before the user's scroll handler runs.
    fn dispatch(c: *Core, it: hit.Interaction) !Dispatch {
        switch (it) {
            .hover => |h| {
                // Both sides hear about the change: the handler of `to` is the one that is hovered now, and the
                // handler of `from` is the one that lost it (it can tell by comparing with `it.hover.to`).
                const ran_to = c.runHandler(h.to, it);
                const ran_from = if (h.from != h.to) c.runHandler(h.from, it) else false;
                return .{ .handler_ran = ran_to or ran_from };
            },
            .scroll => |s| return .{
                .scrolled = try c.applyScroll(s.target, s.delta),
                .handler_ran = c.runHandler(s.target, it),
            },
            else => return .{ .handler_ran = c.runHandler(targetOf(it), it) },
        }
    }

    /// Runs the handler `it` names on the element of node `id`; false when the element has none.
    fn runHandler(c: *const Core, id: ?hit.Id, it: hit.Interaction) bool {
        const h = c.handlerOf(id, it) orelse return false;
        h.func(h.ctx, it);
        return true;
    }

    fn handlerOf(c: *const Core, id: ?hit.Id, it: hit.Interaction) ?element.Handler {
        const node = id orelse return null;
        const i: usize = @backingInt(node);
        const elements = c.built.elements.items;
        if (i >= elements.len) return null;
        return switch (it) {
            .click => elements[i].handlers.click,
            .press => elements[i].handlers.press,
            .drag => elements[i].handlers.drag,
            .scroll => elements[i].handlers.scroll,
            .key => elements[i].handlers.key,
            .text => elements[i].handlers.text,
            .hover => elements[i].handlers.hover,
            // Neither has a handler of its own: release and focus only change state (and so a look).
            .release, .focus => null,
        };
    }

    /// Moves the offset of the scroll view `target` names by `delta` times the wheel step, clamped to its content;
    /// true when the offset moved.
    fn applyScroll(c: *Core, target: hit.Id, delta: Point) !bool {
        const node: usize = @backingInt(target);
        const elements = c.built.elements.items;
        if (node >= elements.len) return false;
        const e = elements[node];
        if (e.overflow != .scroll) return false;
        // An unkeyed scroll view has no offset to remember (see `element.childScroll`).
        const key = e.key orelse return false;

        const before = c.scroll.get(key);
        const view = c.built.rect(node);
        try c.scroll.scrollBy(key, .{
            .x = scrollPixels(delta.x, c.opts.scroll_step),
            .y = scrollPixels(delta.y, c.opts.scroll_step),
        }, c.built.contentSize(node), .{ .w = view.w, .h = view.h });
        const after = c.scroll.get(key);
        return after.x != before.x or after.y != before.y;
    }

    /// Step 3: whether this frame owes a rebuild.
    fn needsRebuild(c: *const Core, bounds: Rect, before: LookState, did: Dispatch) bool {
        if (!c.has_built or !sameRect(c.bounds, bounds)) return true;
        if (did.handler_ran or did.scrolled or did.hover_look) return true;
        // Focus, and a press or a release, change looks (`Built.lookOf`).
        if (before.focused != c.hit_state.focused or before.pressed != c.hit_state.pressed) return true;
        return c.store.anyDirty();
    }

    /// Steps 4 and 5: resets the arena, runs `render`, lays the tree out. Returns `render`'s wake request.
    fn rebuild(c: *Core, bounds: Rect, now_ms: u64) !?f64 {
        // Focus holds a node of the build the events were routed against: read its key before the arena reset.
        const focused_key = c.focusedElementKey();
        _ = c.arena.reset(.retain_capacity);
        c.ctx = element.Ctx.init(c.arena.allocator(), c.text_spec);
        var cx = Cx{
            .ui = &c.ctx,
            .store = &c.store,
            .bounds = bounds,
            .scale = c.scale,
            .now_ms = now_ms,
            .focused_key = focused_key,
            .scroll = &c.scroll,
        };
        const root = c.root.render(c.root.ctx, &cx);
        c.built.build(root, .{ .w = bounds.w, .h = bounds.h }, &c.scroll) catch |err| {
            // A frame that failed is no frame: the next one starts over (`needsRebuild` asks `has_built`).
            c.has_built = false;
            return err;
        };
        c.bounds = bounds;
        c.has_built = true;
        c.store.cleanAll();
        return cx.wake_after;
    }

    /// The key of the element that holds focus in the current build, for the render about to replace it (null when nothing
    /// is focused, or the focused node is unknown or has no key).
    fn focusedElementKey(c: *const Core) ?[]const u8 {
        const id = c.hit_state.focused orelse return null;
        const node: usize = @backingInt(id);
        const elements = c.built.elements.items;
        if (node >= elements.len) return null;
        return elements[node].key;
    }

    /// Whether hover moving to or from `id` can change what is drawn: `id` or an ancestor of it has a hover or
    /// active look, or a hover handler.
    fn lookMayChange(c: *const Core, id: ?hit.Id) bool {
        const node = id orelse return false;
        if (@backingInt(node) >= c.built.elements.items.len) return false;
        for (c.built.elements.items, 0..) |e, n| {
            if (!hasStateLook(e)) continue;
            if (c.built.scene.isAncestorOrSelf(@fromBackingInt(@intCast(n)), node)) return true;
        }
        return false;
    }
};

/// The parts of `hit.State` a frame's events may change that can change a look.
const LookState = struct { focused: ?hit.Id, pressed: ?hit.Id };

/// What dispatching the frame's interactions did, for the rebuild decision.
const Dispatch = struct {
    handler_ran: bool = false,
    scrolled: bool = false,
    /// A pointer-only frame whose hover moved to or from an element a look depends on.
    hover_look: bool = false,
};

/// Whether hover or press state can change how `e` looks.
fn hasStateLook(e: *const element.Element) bool {
    return e.handlers.hover != null or
        !std.meta.eql(e.hover_look, element.LookOverride{}) or
        !std.meta.eql(e.active_look, element.LookOverride{});
}

/// The node an interaction is for; null for the ones that name none (`focus`).
fn targetOf(it: hit.Interaction) ?hit.Id {
    return switch (it) {
        .click => |x| x.target,
        .press => |x| x.target,
        .release => |x| x.target,
        .drag => |x| x.target,
        .scroll => |x| x.target,
        .key => |x| x.target,
        .text => |x| x.target,
        .hover => |x| x.to,
        .focus => null,
    };
}

/// One axis of a wheel delta in logical pixels: `delta` times `step`, with a non-finite delta or a step that is NaN
/// contributing nothing and the result bounded so a sum of offsets stays finite.
fn scrollPixels(delta: f32, step: f32) f32 {
    if (!std.math.isFinite(delta)) return 0;
    const px = delta * step;
    if (std.math.isNan(px)) return 0;
    return std.math.clamp(px, -max_offset, max_offset);
}

/// Largest distance one wheel event may move a scroll view, in logical pixels: `layout`'s bound, so an offset plus
/// every ancestor's stays a finite f32.
const max_offset: f32 = 1e7;

/// Bounds are equal when all four sides are; a NaN side compares unequal, which only costs a rebuild.
fn sameRect(a: Rect, b: Rect) bool {
    return a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h;
}

/// A window with a `Core` driving it.
pub const App = struct {
    pub const Config = struct {
        title: [:0]const u8 = "ui",
        size: gris.Size = .{ .w = 900, .h = 600 },
        font_family: []const u8 = "sans-serif",
        font_size: f32 = 15,
        options: Options = .{},
        /// No window system: for tests and screenshots (`gris.Window.Options.headless`).
        headless: bool = false,
    };

    /// Opens a window and runs until it is closed. `io` is for the monotonic clock.
    pub fn run(gpa: std.mem.Allocator, io: std.Io, config: Config, root: Root) !void {
        var window = try gris.Window.init(gpa, .{
            .title = config.title,
            .size = config.size,
            .headless = config.headless,
        });
        defer window.deinit();

        // A GL context needs a drawable, so the window comes first and the `Gpu` is destroyed before it. Fonts are
        // loaded from the `Fonts` that outlives the `Core` (its `TextSpec` points at one of them).
        var gpu = try gris.Gpu.init(gpa, &window);
        defer gpu.deinit();

        var fonts = try gris.Fonts.init(gpa);
        defer fonts.deinit();
        const font = try fonts.load(.{ .family = config.font_family, .size = config.font_size });

        var core = Core.init(gpa, element.TextSpec.fromFont(font), root, config.options);
        defer core.deinit();

        while (window.nextFrame()) |frame| {
            core.scale = frame.scale;
            const result = try core.frame(frame.events, frame.bounds, frame.pointer, monotonicMs(io));
            if (result.quit) window.close();
            if (result.request_after) |seconds| window.requestFrameAfter(seconds);

            // Every frame handed out is painted, rebuilt or not: an expose needs pixels.
            var canvas = gpu.begin(&window) orelse continue; // nothing to draw on (zero-sized)
            canvas.rect(frame.bounds, .{ .fill = config.options.background });
            var gp: paint_mod.GrisPainter = .{ .canvas = &canvas };
            paint_mod.paint(&core.built, &core.hit_state, gp.painter());
            canvas.end();
        }
    }
};

/// Milliseconds on the monotonic clock, which is what `Cx.now_ms` and multi-click timing expect.
fn monotonicMs(io: std.Io) u64 {
    const ms = std.Io.Timestamp.now(io, .awake).toMilliseconds();
    return @intCast(@max(ms, 0));
}

// `App.run` needs a window and a GPU, so no test can call it. Referencing it here makes `zig build test-ui` compile
// its body anyway, so a type error in the loop cannot wait for the first real run to show up.
comptime {
    _ = &App.run;
}

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification of `Core`. (`App` needs a window; see the headless smoke test at the end.)

const testing = std.testing;

fn fakeWidth(_: ?*anyopaque, s: []const u8) f32 {
    return @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(s) catch s.len)) * 10;
}
const fake_spec: element.TextSpec = .{ .measurer = .{ .width = fakeWidth }, .line_height = 20, .ascent = 15 };
const red: Color = .{ .r = 255, .g = 0, .b = 0 };
const green: Color = .{ .r = 0, .g = 255, .b = 0 };

const bounds_a: Rect = .{ .x = 0, .y = 0, .w = 200, .h = 200 };

/// A counter: a button (hover look), a text, a scroll list and a text input.
const Demo = struct {
    n: u32 = 0,
    keys: u32 = 0,
    texts: u32 = 0,
    scrolls: u32 = 0,
    renders: u32 = 0,
    wake: ?f64 = null,
    fail_render: bool = false,
    plain_hover: bool = false,

    fn inc(d: *Demo, _: hit.Interaction) void {
        d.n += 1;
    }
    fn onKey(d: *Demo, _: hit.Interaction) void {
        d.keys += 1;
    }
    fn onText(d: *Demo, _: hit.Interaction) void {
        d.texts += 1;
    }
    fn onScroll(d: *Demo, _: hit.Interaction) void {
        d.scrolls += 1;
    }
    fn render(d: *Demo, cx: *Cx) *element.Element {
        d.renders += 1;
        if (d.fail_render) cx.ui.oom = true;
        if (d.wake) |w| cx.requestFrameAfter(w);
        const list = cx.div().flexCol().w(100).h(60).scrollable().withKey("list").onScroll(Demo, d, onScroll);
        for (0..5) |_| _ = list.child(cx.div().h(50).noShrink());
        return cx.div().flexCol().w(200).h(200).itemsStart()
            .child(cx.div().size(100, 40).withKey("btn").bg(red).hover(.{ .bg = green }).onClick(Demo, d, inc))
            .child(cx.div().size(100, 20).withKey("plain").onClick(Demo, d, inc))
            .child(cx.print("count {d}", .{d.n}).withKey("label"))
            .child(list)
            .child(cx.div().size(100, 30).withKey("input").onKey(Demo, d, onKey).onText(Demo, d, onText));
    }
};

fn press(p: Point) gris.Event {
    return .{ .button = .{ .button = .left, .pressed = true, .pos = p, .mods = .{} } };
}
fn release(p: Point) gris.Event {
    return .{ .button = .{ .button = .left, .pressed = false, .pos = p, .mods = .{} } };
}
fn pt(x: f32, y: f32) Point {
    return .{ .x = x, .y = y };
}

const Fx = struct {
    demo: Demo = .{},
    core: Core = undefined,
    fn init(f: *Fx) void {
        f.core = Core.init(testing.allocator, fake_spec, Root.of(Demo, &f.demo, Demo.render), .{});
    }
    fn deinit(f: *Fx) void {
        f.core.deinit();
    }
    fn frame(f: *Fx, events: []const gris.Event, pointer: ?Point) !FrameResult {
        return f.core.frame(events, bounds_a, pointer, 0);
    }
    fn labelText(f: *Fx) []const u8 {
        return f.core.built.elements.items[f.core.built.nodeByKey("label").?].kind.text.content;
    }
};

test "the first frame builds; a quiet second frame does not" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    const r1 = try f.frame(&.{}, null);
    try testing.expect(r1.rebuilt and !r1.quit);
    try testing.expectEqual(@as(u32, 1), f.demo.renders);
    const r2 = try f.frame(&.{}, null);
    try testing.expect(!r2.rebuilt);
    try testing.expectEqual(@as(u32, 1), f.demo.renders);
}

test "elements point at the Core's context, which outlives the rebuild (painting reads it)" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    try testing.expect(f.core.built.elements.items[0].ctx == &f.core.ctx);
}

test "a click runs the handler once and the tree shows the new state" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    try testing.expectEqualStrings("count 0", f.labelText());
    const r = try f.frame(&.{ press(pt(10, 10)), release(pt(10, 10)) }, pt(10, 10));
    try testing.expectEqual(@as(u32, 1), f.demo.n);
    try testing.expect(r.rebuilt);
    try testing.expectEqualStrings("count 1", f.labelText());
}

test "release outside the pressed element runs no click handler" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    _ = try f.frame(&.{ press(pt(10, 10)), release(pt(150, 150)) }, pt(150, 150));
    try testing.expectEqual(@as(u32, 0), f.demo.n);
}

test "hover rebuilds only when a look can change" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    const enter = try f.frame(&.{}, pt(10, 10)); // button has a hover look
    try testing.expect(enter.rebuilt);
    const inside = try f.frame(&.{}, pt(20, 20));
    try testing.expect(!inside.rebuilt);
    const to_plain = try f.frame(&.{}, pt(10, 50)); // leaves the button: its look changes
    try testing.expect(to_plain.rebuilt);
    const plain_inside = try f.frame(&.{}, pt(12, 52)); // plain has no hover look
    try testing.expect(!plain_inside.rebuilt);
    const out = try f.frame(&.{}, null);
    try testing.expect(!out.rebuilt);
}

test "a dirty entity forces a rebuild and is cleaned after" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    const e = try f.core.store.create(u32, 7);
    f.core.store.notify(e);
    const r = try f.frame(&.{}, null);
    try testing.expect(r.rebuilt);
    try testing.expect(!f.core.store.anyDirty());
    const r2 = try f.frame(&.{}, null);
    try testing.expect(!r2.rebuilt);
}

test "new bounds rebuild at the new size" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.core.frame(&.{}, bounds_a, null, 0);
    const bigger: Rect = .{ .x = 0, .y = 0, .w = 400, .h = 300 };
    const r = try f.core.frame(&.{}, bigger, null, 1);
    try testing.expect(r.rebuilt);
    try testing.expectEqual(bigger.w, f.core.bounds.w);
}

test "the wheel scrolls a keyed scroll view by delta times the step, clamped, and still calls the handler" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    // the list is below the button (40), plain (20) and label (20): y 80..140
    const over = pt(10, 100);
    const r = try f.frame(&.{.{ .scroll = .{ .delta = pt(0, 1), .mods = .{} } }}, over);
    try testing.expect(r.rebuilt);
    try testing.expectEqual(@as(f32, 40), f.core.scroll.get("list").y);
    try testing.expectEqual(@as(u32, 1), f.demo.scrolls);
    for (0..10) |_| _ = try f.frame(&.{.{ .scroll = .{ .delta = pt(0, 1), .mods = .{} } }}, over);
    try testing.expectEqual(@as(f32, 190), f.core.scroll.get("list").y); // content 250 - viewport 60
    _ = try f.frame(&.{.{ .scroll = .{ .delta = pt(0, -100), .mods = .{} } }}, over);
    try testing.expectEqual(@as(f32, 0), f.core.scroll.get("list").y);
}

test "a wheel over nothing scrollable does nothing" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    const r = try f.frame(&.{.{ .scroll = .{ .delta = pt(0, 1), .mods = .{} } }}, pt(10, 50)); // over "plain": no hover look
    try testing.expect(!r.rebuilt);
    try testing.expectEqual(@as(u32, 0), f.demo.scrolls);
}

test "key and text events reach the focused element's handlers" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    // nothing focused yet
    _ = try f.frame(&.{.{ .text = 'a' }}, null);
    try testing.expectEqual(@as(u32, 0), f.demo.texts);
    // the input is at y 140..170
    _ = try f.frame(&.{ press(pt(10, 150)), release(pt(10, 150)) }, pt(10, 150));
    _ = try f.frame(&.{ .{ .text = 'a' }, .{ .key = .{ .key = .a, .mods = .{}, .action = .press } } }, pt(10, 150));
    try testing.expectEqual(@as(u32, 1), f.demo.texts);
    try testing.expectEqual(@as(u32, 1), f.demo.keys);
}

test "a click on an element with no handler of its own goes to the nearest ancestor with one" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    // the label (y 60..80) has no handler and is not hittable: the point falls through to whatever is below it (the root: nothing)
    _ = try f.frame(&.{ press(pt(10, 70)), release(pt(10, 70)) }, pt(10, 70));
    try testing.expectEqual(@as(u32, 0), f.demo.n);
    _ = try f.frame(&.{ press(pt(10, 50)), release(pt(10, 50)) }, pt(10, 50)); // "plain" y 40..60
    try testing.expectEqual(@as(u32, 1), f.demo.n);
}

test "a close event quits" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    const r = try f.frame(&.{.close}, null);
    try testing.expect(r.quit);
}

test "requestFrameAfter is reported once per rebuild, the smallest wins" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    f.demo.wake = 0.5;
    const r1 = try f.frame(&.{}, null);
    try testing.expectEqual(@as(?f64, 0.5), r1.request_after);
    const r2 = try f.frame(&.{}, null);
    try testing.expect(r2.request_after == null);
}

test "a render that runs out of memory is an error, and the next frame recovers" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    f.demo.fail_render = true;
    try testing.expectError(error.OutOfMemory, f.frame(&.{}, null));
    f.demo.fail_render = false;
    const r = try f.frame(&.{}, null);
    try testing.expect(r.rebuilt);
}

test "interaction state forgets nodes that disappear" {
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    _ = try f.frame(&.{}, null);
    _ = try f.frame(&.{ press(pt(10, 150)), release(pt(10, 150)) }, pt(10, 150)); // focus the input (last node)
    try testing.expect(f.core.hit_state.focused != null);
    const Small = struct {
        fn render(_: *@This(), cx: *Cx) *element.Element {
            return cx.div();
        }
    };
    var small: Small = .{};
    f.core.root = Root.of(Small, &small, Small.render);
    _ = try f.frame(&.{.{ .focus = true }}, null); // nothing changed, no rebuild yet
    f.core.store.notify(try f.core.store.create(u8, 0));
    _ = try f.frame(&.{}, null);
    try testing.expect(f.core.hit_state.focused == null);
}

test "random events never panic and never leak (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("app fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    var f: Fx = .{};
    f.init();
    defer f.deinit();
    var t: u64 = 0;
    for (0..300) |_| {
        t += rnd.uintLessThan(u64, 200);
        const p: ?Point = if (rnd.uintLessThan(u8, 8) == 0) null else pt(rnd.float(f32) * 260 - 30, rnd.float(f32) * 260 - 30);
        const pos = p orelse pt(0, 0);
        const e: gris.Event = switch (rnd.uintLessThan(u8, 7)) {
            0 => press(pos),
            1 => release(pos),
            2 => .{ .scroll = .{ .delta = pt(rnd.float(f32) * 4 - 2, rnd.float(f32) * 4 - 2), .mods = .{} } },
            3 => .{ .text = 'x' },
            4 => .{ .key = .{ .key = .tab, .mods = .{}, .action = .press } },
            5 => .{ .focus = rnd.boolean() },
            else => .{ .text = 0x1F600 },
        };
        const b: Rect = if (rnd.uintLessThan(u8, 20) == 0) .{ .x = 0, .y = 0, .w = rnd.float(f32) * 500, .h = rnd.float(f32) * 500 } else f.core.bounds;
        _ = try f.core.frame(&.{e}, if (b.w == 0 and b.h == 0) bounds_a else b, p, t);
    }
}

test "headless smoke: a frame paints a background pixel (skipped without a headless GPU)" {
    const Plain = struct {
        fn render(_: *@This(), cx: *Cx) *element.Element {
            return cx.div().bg(red);
        }
    };
    var plain: Plain = .{};
    var window = gris.Window.init(testing.allocator, .{ .headless = true, .size = .{ .w = 64, .h = 48 } }) catch return error.SkipZigTest;
    defer window.deinit();
    var gpu = gris.Gpu.init(testing.allocator, &window) catch return error.SkipZigTest;
    defer gpu.deinit();
    var core = Core.init(testing.allocator, fake_spec, Root.of(Plain, &plain, Plain.render), .{});
    defer core.deinit();
    const fr = window.nextFrame().?;
    _ = try core.frame(fr.events, fr.bounds, fr.pointer, 0);
    var canvas = gpu.begin(&window) orelse return error.SkipZigTest;
    var gp: paint_mod.GrisPainter = .{ .canvas = &canvas };
    paint_mod.paint(&core.built, &core.hit_state, gp.painter());
    canvas.end();
    var px: [64 * 48 * 4]u8 = undefined;
    try gpu.readPixels(&window, &px);
    try testing.expect(px[(24 * 64 + 32) * 4] > 200 and px[(24 * 64 + 32) * 4 + 1] < 50);
}

test "headless: text drawn with a real font reaches the pixels, the whole demo-style tree paints (skipped without a headless GPU)" {
    const Page = struct {
        field: *@import("widgets.zig").TextField,
        fn render(p: *@This(), cx: *Cx) *element.Element {
            const widgets = @import("widgets.zig");
            return cx.div().flexCol().wFull().hFull().bg(.{ .r = 0, .g = 0, .b = 0 }).p(4).gap(4)
                .child(cx.text("Hello ui").textColor(.{ .r = 255, .g = 255, .b = 255 }))
                .child(widgets.input(cx, p.field, "in"))
                .child(widgets.checkbox(cx, "opt", &checked));
        }
        var checked: bool = true;
    };
    var window = gris.Window.init(testing.allocator, .{ .headless = true, .size = .{ .w = 200, .h = 100 } }) catch return error.SkipZigTest;
    defer window.deinit();
    var gpu = gris.Gpu.init(testing.allocator, &window) catch return error.SkipZigTest;
    defer gpu.deinit();
    var fonts = try gris.Fonts.init(testing.allocator);
    defer fonts.deinit();
    const font = fonts.load(.{ .family = "monospace", .size = 16 }) catch return error.SkipZigTest;
    var field = @import("widgets.zig").TextField.init(testing.allocator);
    defer field.deinit();
    try field.setText("typed");
    var page: Page = .{ .field = &field };
    var core = Core.init(testing.allocator, element.TextSpec.fromFont(font), Root.of(Page, &page, Page.render), .{});
    defer core.deinit();
    const fr = window.nextFrame().?;
    _ = try core.frame(fr.events, fr.bounds, fr.pointer, 0);
    var canvas = gpu.begin(&window) orelse return error.SkipZigTest;
    var gp: paint_mod.GrisPainter = .{ .canvas = &canvas };
    paint_mod.paint(&core.built, &core.hit_state, gp.painter());
    canvas.end();
    const w: usize = @intFromFloat(fr.bounds.w * fr.scale);
    const h: usize = @intFromFloat(fr.bounds.h * fr.scale);
    const px = try testing.allocator.alloc(u8, w * h * 4);
    defer testing.allocator.free(px);
    try gpu.readPixels(&window, px);
    // Bright pixels (white text) in the first line's band, and the input's surface colour somewhere below it.
    var bright: usize = 0;
    var surface: usize = 0;
    for (0..h) |y| for (0..w) |x| {
        const i = (y * w + x) * 4;
        if (px[i] > 180 and px[i + 1] > 180 and px[i + 2] > 180 and y < h / 3) bright += 1;
        if (px[i] == 36 and px[i + 1] == 39 and px[i + 2] == 48) surface += 1;
    };
    try testing.expect(bright > 20);
    try testing.expect(surface > 200);
}

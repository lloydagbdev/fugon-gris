//! Elements: the per-frame tree an app builds with chained calls, and `Built`, the result of laying it out.
//!
//! EXPERIMENTAL (see docs/ui-design.md).
//!
//!     var ctx = element.Ctx.init(frame_arena, text_spec);
//!     const root = ctx.div().flexCol().wFull().p(12).gap(8)
//!         .child(ctx.text("Hello").textColor(white))
//!         .child(ctx.div().h(30).bg(blue).rounded(6).hover(.{ .bg = lighter }).onClick(Counter, &state, Counter.inc));
//!     try built.build(root, .{ .w = 800, .h = 600 }, &scroll);
//!
//! ## Rules
//! - Everything an element points at (children, strings, closures' contexts) lives in the frame arena the `Ctx` was made with: the
//!   caller resets it each frame. The tree is rebuilt every frame; nothing diffs.
//! - Builders return the element so calls chain. An allocation failure in the arena sets `ctx.oom` and hands back a shared dummy
//!   element that ignores everything; `Built.build` then returns `error.OutOfMemory`. No builder panics.
//! - Styling and text colour inherit like CSS only for `text_color`: a text element uses its own `text_color`, else the nearest ancestor's, else `default_text_color`.
//! - `Built` keeps `layout.Tree` and `hit.Scene` in step: node `i` of one is node `i` of the other, in tree (pre-)order, and `display = .none`
//!   elements are in neither (their `NodeId` is null).
const std = @import("std");
const gris = @import("gris");
const style_mod = @import("style.zig");
const layout = @import("layout.zig");
const text_mod = @import("text.zig");
const hit = @import("hit.zig");

pub const Color = gris.Color;
pub const Rect = gris.Rect;
pub const Point = gris.Point;
pub const Style = style_mod.Style;

/// How to measure and draw one kind of text. `font` is only needed by the real painter; tests leave it null.
pub const TextSpec = struct {
    measurer: text_mod.Measurer,
    line_height: f32,
    /// Distance from the top of a line to its baseline.
    ascent: f32,
    font: ?gris.Font = null,

    /// The spec for a gris font (its metrics, its measure).
    pub fn fromFont(font: gris.Font) TextSpec {
        const m = font.metrics();
        return .{ .measurer = .{ .ctx = font.entry, .width = fontWidth }, .line_height = m.line_height, .ascent = m.ascent, .font = font };
    }
    fn fontWidth(ctx: ?*anyopaque, s: []const u8) f32 {
        const entry: @TypeOf(@as(gris.Font, undefined).entry) = @ptrCast(@alignCast(ctx.?));
        return (gris.Font{ .entry = entry }).measure(s);
    }
};

/// What an element looks like. Null/zero means: nothing drawn for that part.
pub const Look = struct {
    bg: ?Color = null,
    border_color: ?Color = null,
    radius: f32 = 0,
    text_color: ?Color = null,
};

/// Fields a state (hover, active) replaces; null keeps the base look's value.
pub const LookOverride = struct {
    bg: ?Color = null,
    border_color: ?Color = null,
    radius: ?f32 = null,
    text_color: ?Color = null,

    pub fn applyTo(o: LookOverride, base: Look) Look {
        return .{
            .bg = o.bg orelse base.bg,
            .border_color = o.border_color orelse base.border_color,
            .radius = o.radius orelse base.radius,
            .text_color = o.text_color orelse base.text_color,
        };
    }
};

pub const Overflow = enum {
    visible,
    /// Children are clipped to the element's padding box.
    hidden,
    /// As `hidden`, plus the element is scrollable: wheel events reach it and `ScrollState` keeps its offset (needs a `key`).
    scroll,
};

/// A callback and what it needs, without closures: `ctx` is whatever the caller registered (arena or app state).
pub const Handler = struct {
    ctx: ?*anyopaque,
    func: *const fn (ctx: ?*anyopaque, ev: hit.Interaction) void,
};

pub const Handlers = struct {
    click: ?Handler = null,
    press: ?Handler = null,
    drag: ?Handler = null,
    scroll: ?Handler = null,
    key: ?Handler = null,
    text: ?Handler = null,
    hover: ?Handler = null,
};

pub const Kind = union(enum) {
    div,
    text: struct { content: []const u8, spec: ?TextSpec = null },
};

var oom_dummy: Element = undefined;

pub const Element = struct {
    ctx: *Ctx,
    kind: Kind = .div,
    style: Style = .{},
    look: Look = .{},
    hover_look: LookOverride = .{},
    active_look: LookOverride = .{},
    overflow: Overflow = .visible,
    /// Stable identity across frames (scroll offsets, `Built.nodeByKey`). Not required to be unique; the first in tree order wins.
    key: ?[]const u8 = null,
    focusable: bool = false,
    /// Stops pointer events reaching what is under it (a popup or modal backdrop).
    block: bool = false,
    handlers: Handlers = .{},
    children: std.ArrayList(*Element) = .empty,

    // ---- structure
    pub fn child(e: *Element, c: *Element) *Element {
        if (e.ctx.oom) return e;
        e.children.append(e.ctx.arena, c) catch {
            e.ctx.oom = true;
        };
        return e;
    }
    pub fn childrenOf(e: *Element, cs: []const *Element) *Element {
        for (cs) |c| _ = e.child(c);
        return e;
    }
    pub fn withKey(e: *Element, k: []const u8) *Element {
        e.key = k;
        return e;
    }

    // ---- size
    pub fn w(e: *Element, v: f32) *Element {
        e.style.width = .{ .px = v };
        return e;
    }
    pub fn h(e: *Element, v: f32) *Element {
        e.style.height = .{ .px = v };
        return e;
    }
    pub fn size(e: *Element, wv: f32, hv: f32) *Element {
        return e.w(wv).h(hv);
    }
    pub fn wFull(e: *Element) *Element {
        e.style.width = .{ .frac = 1 };
        return e;
    }
    pub fn hFull(e: *Element) *Element {
        e.style.height = .{ .frac = 1 };
        return e;
    }
    pub fn minW(e: *Element, v: f32) *Element {
        e.style.min_width = v;
        return e;
    }
    pub fn minH(e: *Element, v: f32) *Element {
        e.style.min_height = v;
        return e;
    }
    pub fn maxW(e: *Element, v: f32) *Element {
        e.style.max_width = v;
        return e;
    }
    pub fn maxH(e: *Element, v: f32) *Element {
        e.style.max_height = v;
        return e;
    }

    // ---- spacing
    pub fn p(e: *Element, v: f32) *Element {
        e.style.padding = .all(v);
        return e;
    }
    pub fn px(e: *Element, v: f32) *Element {
        e.style.padding.left = v;
        e.style.padding.right = v;
        return e;
    }
    pub fn py(e: *Element, v: f32) *Element {
        e.style.padding.top = v;
        e.style.padding.bottom = v;
        return e;
    }
    pub fn m(e: *Element, v: f32) *Element {
        e.style.margin = .all(v);
        return e;
    }
    pub fn gap(e: *Element, v: f32) *Element {
        e.style.gap_x = v;
        e.style.gap_y = v;
        return e;
    }

    // ---- flex
    pub fn flexRow(e: *Element) *Element {
        e.style.direction = .row;
        return e;
    }
    pub fn flexCol(e: *Element) *Element {
        e.style.direction = .column;
        return e;
    }
    pub fn wrap(e: *Element) *Element {
        e.style.wrap = true;
        return e;
    }
    pub fn grow(e: *Element, v: f32) *Element {
        e.style.grow = v;
        return e;
    }
    pub fn noShrink(e: *Element) *Element {
        e.style.shrink = 0;
        return e;
    }
    pub fn itemsStart(e: *Element) *Element {
        e.style.align_items = .start;
        return e;
    }
    pub fn itemsCenter(e: *Element) *Element {
        e.style.align_items = .center;
        return e;
    }
    pub fn itemsEnd(e: *Element) *Element {
        e.style.align_items = .end;
        return e;
    }
    pub fn justify(e: *Element, j: style_mod.Justify) *Element {
        e.style.justify = j;
        return e;
    }
    pub fn hidden(e: *Element) *Element {
        e.style.display = .none;
        return e;
    }
    /// Out of the flow; place it with `inset`.
    pub fn absolute(e: *Element, inset: style_mod.Inset) *Element {
        e.style.position = .absolute;
        e.style.inset = inset;
        return e;
    }

    // ---- look
    pub fn bg(e: *Element, c: Color) *Element {
        e.look.bg = c;
        return e;
    }
    pub fn border(e: *Element, width: f32, c: Color) *Element {
        e.style.border = .all(width);
        e.look.border_color = c;
        return e;
    }
    pub fn rounded(e: *Element, r: f32) *Element {
        e.look.radius = r;
        return e;
    }
    pub fn textColor(e: *Element, c: Color) *Element {
        e.look.text_color = c;
        return e;
    }
    pub fn hover(e: *Element, o: LookOverride) *Element {
        e.hover_look = o;
        return e;
    }
    /// While the pointer is pressed on it.
    pub fn active(e: *Element, o: LookOverride) *Element {
        e.active_look = o;
        return e;
    }
    pub fn clip(e: *Element) *Element {
        e.overflow = .hidden;
        return e;
    }
    /// Needs a `key`.
    pub fn scrollable(e: *Element) *Element {
        e.overflow = .scroll;
        return e;
    }
    pub fn focus(e: *Element) *Element {
        e.focusable = true;
        return e;
    }
    pub fn blockPointer(e: *Element) *Element {
        e.block = true;
        return e;
    }

    // ---- handlers: `f(ptr, interaction)`; the trampoline is generated, nothing is allocated.
    pub fn onClick(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.click = handlerFor(T, ptr, f);
        return e;
    }
    pub fn onPress(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.press = handlerFor(T, ptr, f);
        return e;
    }
    pub fn onDrag(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.drag = handlerFor(T, ptr, f);
        return e;
    }
    pub fn onScroll(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.scroll = handlerFor(T, ptr, f);
        return e;
    }
    pub fn onKey(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.key = handlerFor(T, ptr, f);
        e.focusable = true;
        return e;
    }
    pub fn onText(e: *Element, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
        e.handlers.text = handlerFor(T, ptr, f);
        e.focusable = true;
        return e;
    }
};

fn handlerFor(comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) Handler {
    const Tramp = struct {
        fn call(ctx: ?*anyopaque, ev: hit.Interaction) void {
            f(@ptrCast(@alignCast(ctx.?)), ev);
        }
    };
    return .{ .ctx = ptr, .func = Tramp.call };
}

/// Makes elements in the frame arena.
pub const Ctx = struct {
    arena: std.mem.Allocator,
    default_text: TextSpec,
    default_text_color: Color = .{ .r = 230, .g = 230, .b = 230 },
    oom: bool = false,

    pub fn init(arena: std.mem.Allocator, default_text: TextSpec) Ctx {
        return .{ .arena = arena, .default_text = default_text };
    }

    pub fn div(c: *Ctx) *Element {
        return c.make(.div);
    }

    /// The string is copied into the arena.
    pub fn text(c: *Ctx, s: []const u8) *Element {
        const copy = c.arena.dupe(u8, s) catch {
            c.oom = true;
            return c.dummy();
        };
        return c.make(.{ .text = .{ .content = copy } });
    }

    /// A text element with its own spec (another font or size).
    pub fn textWith(c: *Ctx, spec: TextSpec, s: []const u8) *Element {
        const e = c.text(s);
        if (!c.oom) e.kind.text.spec = spec;
        return e;
    }

    fn make(c: *Ctx, kind: Kind) *Element {
        const e = c.arena.create(Element) catch {
            c.oom = true;
            return c.dummy();
        };
        e.* = .{ .ctx = c, .kind = kind };
        return e;
    }

    fn dummy(c: *Ctx) *Element {
        oom_dummy = .{ .ctx = c };
        return &oom_dummy;
    }
};

/// Scroll offsets by element key, kept by the app between frames.
pub const ScrollState = struct {
    gpa: std.mem.Allocator,
    offsets: std.StringHashMapUnmanaged(Point) = .empty,

    pub fn init(gpa: std.mem.Allocator) ScrollState {
        return .{ .gpa = gpa };
    }
    pub fn deinit(s: *ScrollState) void {
        // Every stored key is a copy this map owns; the values are plain points.
        var it = s.offsets.keyIterator();
        while (it.next()) |key| s.gpa.free(key.*);
        s.offsets.deinit(s.gpa);
        s.offsets = .empty;
    }
    /// (0, 0) for an unknown key.
    pub fn get(s: *const ScrollState, key: []const u8) Point {
        return s.offsets.get(key) orelse .{ .x = 0, .y = 0 };
    }
    /// Stores a copy of the key.
    pub fn set(s: *ScrollState, key: []const u8, offset: Point) !void {
        // An existing key keeps its copy: only the value changes.
        if (s.offsets.getPtr(key)) |p| {
            p.* = offset;
            return;
        }
        const copy = try s.gpa.dupe(u8, key);
        errdefer s.gpa.free(copy);
        try s.offsets.put(s.gpa, copy, offset);
    }
    /// Adds `delta` to the stored offset and clamps it to `0..max(0, content - viewport)` on each axis (NaN counts as 0).
    pub fn scrollBy(s: *ScrollState, key: []const u8, delta: Point, content: layout.Size, viewport: layout.Size) !void {
        const cur = s.get(key);
        try s.set(key, .{
            .x = clampScroll(finiteOr0(cur.x) + finiteOr0(delta.x), scrollExtent(content.w, viewport.w)),
            .y = clampScroll(finiteOr0(cur.y) + finiteOr0(delta.y), scrollExtent(content.h, viewport.h)),
        });
    }
};

/// How far one axis of a scroll view can move: the content past the viewport, never negative. Non-finite
/// sizes count as 0, as everywhere in `layout`.
fn scrollExtent(content: f32, viewport: f32) f32 {
    const c = if (std.math.isFinite(content)) @max(content, 0) else 0;
    const v = if (std.math.isFinite(viewport)) @max(viewport, 0) else 0;
    return @max(c - v, 0);
}

/// A scroll offset is a distance in logical pixels: NaN and infinities become 0, and it is clamped to
/// `max_scroll` so that sums over a deep tree stay finite.
fn clampScroll(v: f32, max: f32) f32 {
    if (!std.math.isFinite(v)) return 0;
    return std.math.clamp(v, 0, @max(max, 0));
}

fn finiteOr0(v: f32) f32 {
    return if (std.math.isFinite(v)) v else 0;
}

/// Largest logical size or offset the ui does arithmetic with, in pixels. It is `layout`'s own bound; keeping
/// scroll offsets inside it means a rectangle plus every ancestor's offset is still a finite f32.
const max_scroll: f32 = 1e7;

/// Where an element ended up. Node ids are indexes in tree order and equal in `tree` and `scene`.
pub const Built = struct {
    gpa: std.mem.Allocator,
    tree: layout.Tree,
    scene: hit.Scene,
    /// The element of each node, in node order. Valid as long as the frame arena is.
    elements: std.ArrayList(*Element) = .empty,
    /// The lines of each text node (empty for others), indexed by node.
    lines: std.ArrayList(std.ArrayList(text_mod.Line)) = .empty,
    /// The scroll offset applied to each node's children, indexed by node.
    scroll: std.ArrayList(Point) = .empty,
    /// Inherited text colour of each node, indexed by node.
    text_colors: std.ArrayList(Color) = .empty,

    pub fn init(gpa: std.mem.Allocator) Built {
        return .{ .gpa = gpa, .tree = layout.Tree.init(gpa), .scene = hit.Scene.init(gpa) };
    }
    pub fn deinit(b: *Built) void {
        b.clear();
        b.lines.deinit(b.gpa);
        b.elements.deinit(b.gpa);
        b.scroll.deinit(b.gpa);
        b.text_colors.deinit(b.gpa);
        b.lines = .empty;
        b.elements = .empty;
        b.scroll = .empty;
        b.text_colors = .empty;
        b.tree.deinit();
        b.scene.deinit();
        // `layout.Tree.deinit` leaves its node list undefined; start both over so a `Built` that is deinited
        // twice (or deinited and reused) never touches freed memory.
        b.tree = layout.Tree.init(b.gpa);
        b.scene = hit.Scene.init(b.gpa);
    }

    /// Forgets every node and frees what the lists own (the wrapped-line lists), keeping the outer buffers.
    /// No allocation, so it is safe on the failure path of `build`.
    fn clear(b: *Built) void {
        for (b.lines.items) |*lines| lines.deinit(b.gpa);
        b.lines.clearRetainingCapacity();
        b.elements.clearRetainingCapacity();
        b.scroll.clearRetainingCapacity();
        b.text_colors.clearRetainingCapacity();
        b.tree.clear();
        b.scene.clear();
    }

    /// Lays out `root` in `available`, filling the tree, the scene (rectangles shifted by each ancestor's scroll offset from `scroll`,
    /// flags from the elements: clickable when it has a click or press handler, scrollable for `.scroll`, focusable, clip for `.hidden`/`.scroll`,
    /// block), the wrapped lines and the inherited text colours. Stored scroll offsets are clamped to the new content, so a view
    /// whose content shrank is not left scrolled past its end. Replaces what the previous call built. `ctx.oom` makes it fail
    /// with `error.OutOfMemory`.
    pub fn build(b: *Built, root: *Element, available: layout.Size, scroll: *ScrollState) !void {
        b.clear();
        // Any failure leaves the `Built` empty rather than half built; `clear` never allocates.
        errdefer b.clear();
        if (root.ctx.oom) return error.OutOfMemory;
        // `display = .none` is in neither structure, so a hidden root is an empty frame.
        if (root.style.display == .none) return;

        try b.addTree(root, null, root.ctx.default_text_color, scroll);

        // Layout first: node ids equal the indexes the passes above and below use.
        try b.tree.compute(@fromBackingInt(0), available);

        // The content sizes (and so how far each scroll view may scroll) are only known now.
        try b.clampScroll(scroll);

        var next: usize = 0;
        try b.addScene(root, &next, null, .{ .x = 0, .y = 0 });

        next = 0;
        try b.rewrap(root, &next, null);
    }

    /// Clamps every stored scroll offset to what its view can show at the size just laid out (`contentSize - viewport`, never
    /// negative) and refreshes the offset each scroll view shifts its children by. Only offsets that were already stored are
    /// touched (so nothing is allocated); an unscrolled view stays out of `ScrollState`.
    fn clampScroll(b: *Built, scroll: *ScrollState) !void {
        for (b.elements.items, 0..) |e, node| {
            if (e.overflow != .scroll) continue;
            const key = e.key orelse continue;
            if (scroll.offsets.getPtr(key) == null) continue;
            const view = b.rect(node);
            try scroll.scrollBy(key, .{ .x = 0, .y = 0 }, b.contentSize(node), .{ .w = view.w, .h = view.h });
            b.scroll.items[node] = childScroll(e, scroll);
        }
    }

    /// Pre-order pass 1: one layout node and one entry per list for `e`, then its children.
    fn addTree(b: *Built, e: *Element, parent: ?usize, inherited: Color, scroll: *const ScrollState) !void {
        const node = b.elements.items.len;
        const parent_id: ?layout.NodeId = if (parent) |p| @fromBackingInt(@intCast(p)) else null;
        _ = try b.tree.add(parent_id, e.style);
        try b.elements.append(b.gpa, e);

        const color = e.look.text_color orelse inherited;
        try b.text_colors.append(b.gpa, color);
        try b.scroll.append(b.gpa, childScroll(e, scroll));
        try b.lines.append(b.gpa, .empty);

        if (e.kind == .text) b.tree.setMeasure(@fromBackingInt(@intCast(node)), e, measureText);

        for (e.children.items) |c| {
            if (c.style.display == .none) continue;
            try b.addTree(c, node, color, scroll);
        }
    }

    /// Pre-order pass 2: one scene node per layout node, its rectangle shifted by the parent's scroll offset.
    fn addScene(b: *Built, e: *Element, next: *usize, parent: ?hit.Id, shift: Point) !void {
        const node = next.*;
        next.* = node + 1;
        const r = b.tree.rect(@fromBackingInt(@intCast(node)));
        const id = try b.scene.add(parent, .{ .x = r.x - shift.x, .y = r.y - shift.y, .w = r.w, .h = r.h }, flagsOf(e));

        const child_shift = b.scroll.items[node];
        for (e.children.items) |c| {
            if (c.style.display == .none) continue;
            try b.addScene(c, next, id, child_shift);
        }
    }

    /// Pre-order pass 3: the lines of each text node at the width it is drawn in. A text node wraps at its own
    /// content width, but never wider than the content box of the element it sits in: an item whose max-content
    /// width overflows its container still draws inside that container (see the paint tests).
    fn rewrap(b: *Built, e: *Element, next: *usize, parent_width: ?f32) !void {
        const node = next.*;
        next.* = node + 1;
        const own = contentWidth(e, b.tree.rect(@fromBackingInt(@intCast(node))));
        if (e.kind == .text) {
            const t = e.kind.text;
            const spec = t.spec orelse e.ctx.default_text;
            const width = if (parent_width) |p| @min(own, p) else own;
            try text_mod.wrap(b.gpa, spec.measurer, t.content, width, &b.lines.items[node]);
        }
        for (e.children.items) |c| {
            if (c.style.display == .none) continue;
            try b.rewrap(c, next, own);
        }
    }

    pub fn count(b: *const Built) usize {
        return b.elements.items.len;
    }

    /// Border box relative to the parent, from layout (not scrolled).
    pub fn rect(b: *const Built, node: usize) Rect {
        return b.tree.rect(@fromBackingInt(@intCast(node)));
    }

    /// Border box in root coordinates, from layout, with every ancestor's scroll offset applied.
    pub fn absoluteRect(b: *const Built, node: usize) Rect {
        if (node >= b.elements.items.len) return .{};
        // Scene rectangles are the layout rectangles already shifted by the parent's scroll offset, so their
        // absolute form is the scrolled position.
        return b.scene.absolute(@fromBackingInt(@intCast(node)));
    }

    /// The first node (tree order) whose element has `key`.
    pub fn nodeByKey(b: *const Built, key: []const u8) ?usize {
        for (b.elements.items, 0..) |e, node| {
            const k = e.key orelse continue;
            if (std.mem.eql(u8, k, key)) return node;
        }
        return null;
    }

    /// The look of `node` now: base, then the hover override when the node is hovered, then the active override when it is the pressed
    /// node (`hit.State.pressed`) or contains it.
    pub fn lookOf(b: *const Built, node: usize, st: *const hit.State) Look {
        if (node >= b.elements.items.len) return .{};
        const e = b.elements.items[node];
        const id: hit.Id = @fromBackingInt(@intCast(node));
        var look = e.look;
        if (st.isHovered(&b.scene, id)) look = e.hover_look.applyTo(look);
        if (st.pressed) |pressed| {
            if (b.scene.isAncestorOrSelf(id, pressed)) look = e.active_look.applyTo(look);
        }
        return look;
    }

    /// The content size of a scroll view, for `ScrollState.scrollBy`.
    pub fn contentSize(b: *const Built, node: usize) layout.Size {
        return b.tree.contentSize(@fromBackingInt(@intCast(node)));
    }
};

/// The offset `e` shifts its children by: its stored scroll position for a `.scroll` element with a key,
/// nothing for anything else (an unkeyed scroll view cannot remember an offset).
fn childScroll(e: *const Element, scroll: *const ScrollState) Point {
    if (e.overflow != .scroll) return .{ .x = 0, .y = 0 };
    const key = e.key orelse return .{ .x = 0, .y = 0 };
    const got = scroll.get(key);
    return .{ .x = finiteOffset(got.x), .y = finiteOffset(got.y) };
}

/// A stored offset used for drawing: non-finite values become 0 and the magnitude is capped, so a rectangle
/// plus every ancestor's offset stays a finite f32. The sign is kept (a caller may set an overscroll position).
fn finiteOffset(v: f32) f32 {
    if (!std.math.isFinite(v)) return 0;
    return std.math.clamp(v, -max_scroll, max_scroll);
}

/// Hit-test flags derived from what the element can do.
fn flagsOf(e: *const Element) hit.Flags {
    return .{
        .clickable = e.handlers.click != null or e.handlers.press != null,
        .scrollable = e.overflow == .scroll,
        .focusable = e.focusable,
        .clip = e.overflow != .visible,
        .block = e.block,
    };
}

/// The width of `e`'s content box in `r`: the border box minus padding and border, never negative.
fn contentWidth(e: *const Element, r: Rect) f32 {
    const pad = edgesExtent(e.style.padding.horizontal()) + edgesExtent(e.style.border.horizontal());
    const w = r.w - pad;
    if (!std.math.isFinite(w) or w <= 0) return 0;
    return w;
}

/// One side sum of padding or border: NaN, negative and infinite values are 0 or clamped, as in `layout`.
fn edgesExtent(v: f32) f32 {
    if (!(v > 0)) return 0;
    return @min(v, max_scroll);
}

/// The measure callback of a text leaf: `text.wrap` with the leaf's own spec (or the context default), at the
/// width layout asks about. The temporary line list lives in the frame arena the element was made in.
fn measureText(ctx: ?*anyopaque, max_width: ?f32) layout.Size {
    const e: *const Element = @ptrCast(@alignCast(ctx orelse return .{}));
    const t = e.kind.text;
    const spec = t.spec orelse e.ctx.default_text;
    var lines: std.ArrayList(text_mod.Line) = .empty;
    defer lines.deinit(e.ctx.arena);
    text_mod.wrap(e.ctx.arena, spec.measurer, t.content, max_width, &lines) catch return .{};
    const ext = text_mod.extent(lines.items, spec.line_height);
    return .{ .w = ext.w, .h = ext.h };
}

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;
const eps = 0.01;

/// 10 wide per codepoint, 20 tall, ascent 15.
fn fakeWidth(_: ?*anyopaque, s: []const u8) f32 {
    return @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(s) catch s.len)) * 10;
}
const fake_spec: TextSpec = .{ .measurer = .{ .width = fakeWidth }, .line_height = 20, .ascent = 15 };

const Fx = struct {
    arena: std.heap.ArenaAllocator,
    ctx: Ctx,
    built: Built,
    scroll: ScrollState,

    fn init() !*Fx {
        const f = try testing.allocator.create(Fx);
        f.arena = std.heap.ArenaAllocator.init(testing.allocator);
        f.ctx = Ctx.init(f.arena.allocator(), fake_spec);
        f.built = Built.init(testing.allocator);
        f.scroll = ScrollState.init(testing.allocator);
        return f;
    }
    fn deinit(f: *Fx) void {
        f.scroll.deinit();
        f.built.deinit();
        f.arena.deinit();
        testing.allocator.destroy(f);
    }
    fn build(f: *Fx, root: *Element, w_: f32, h_: f32) !void {
        try f.built.build(root, .{ .w = w_, .h = h_ }, &f.scroll);
    }
};

fn expectRect(wx: f32, wy: f32, ww: f32, wh: f32, got: Rect) !void {
    try testing.expectApproxEqAbs(wx, got.x, eps);
    try testing.expectApproxEqAbs(wy, got.y, eps);
    try testing.expectApproxEqAbs(ww, got.w, eps);
    try testing.expectApproxEqAbs(wh, got.h, eps);
}

const red: Color = .{ .r = 255, .g = 0, .b = 0 };
const blue: Color = .{ .r = 0, .g = 0, .b = 255 };
const green: Color = .{ .r = 0, .g = 255, .b = 0 };

test "builder setters fill the style" {
    var f = try Fx.init();
    defer f.deinit();
    const e = f.ctx.div().w(10).h(20).p(3).px(5).py(6).m(2).gap(4).flexCol().grow(2).itemsCenter().justify(.space_between).wrap().noShrink();
    try testing.expectEqual(@as(f32, 10), e.style.width.px);
    try testing.expectEqual(@as(f32, 20), e.style.height.px);
    try testing.expectEqual(@as(f32, 5), e.style.padding.left);
    try testing.expectEqual(@as(f32, 6), e.style.padding.top);
    try testing.expectEqual(@as(f32, 2), e.style.margin.right);
    try testing.expectEqual(@as(f32, 4), e.style.gap_y);
    try testing.expectEqual(style_mod.Direction.column, e.style.direction);
    try testing.expectEqual(@as(f32, 2), e.style.grow);
    try testing.expectEqual(@as(f32, 0), e.style.shrink);
    try testing.expect(e.style.wrap and e.style.align_items == .center and e.style.justify == .space_between);
    try testing.expect(!f.ctx.oom);
}

test "a tree builds into layout rectangles" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol().p(10).gap(5)
        .child(f.ctx.div().h(30))
        .child(f.ctx.div().grow(1));
    try f.build(root, 200, 100);
    try testing.expectEqual(@as(usize, 3), f.built.count());
    try expectRect(0, 0, 200, 100, f.built.rect(0));
    try expectRect(10, 10, 180, 30, f.built.rect(1));
    try expectRect(10, 45, 180, 45, f.built.rect(2));
    try expectRect(10, 45, 180, 45, f.built.absoluteRect(2));
}

test "text sizes itself from the measurer and wraps at the width it gets" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol().w(100).itemsStart()
        .child(f.ctx.text("hello"))
        .child(f.ctx.div().w(100).child(f.ctx.text("aaa bbb ccc ddd")));
    try f.build(root, 300, 300);
    try expectRect(0, 0, 50, 20, f.built.rect(1));
    try expectRect(0, 20, 100, 40, f.built.rect(2));
    try testing.expectEqual(@as(usize, 1), f.built.lines.items[1].items.len);
    try testing.expectEqual(@as(usize, 2), f.built.lines.items[3].items.len);
}

test "two long texts side by side in a row share the width and wrap at word boundaries" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().w(200).itemsStart()
        .child(f.ctx.text("aaa bbb ccc ddd"))
        .child(f.ctx.text("eee fff ggg hhh"));
    try f.build(root, 300, 300);
    try expectRect(0, 0, 100, 40, f.built.rect(1));
    try expectRect(100, 0, 100, 40, f.built.rect(2));
    try testing.expectEqual(@as(usize, 2), f.built.lines.items[1].items.len);
    try testing.expectEqual(@as(usize, 2), f.built.lines.items[2].items.len);
}

test "textWith uses its own spec" {
    var f = try Fx.init();
    defer f.deinit();
    var big = fake_spec;
    big.line_height = 40;
    const root = f.ctx.div().flexCol().itemsStart().child(f.ctx.textWith(big, "hi"));
    try f.build(root, 300, 300);
    try expectRect(0, 0, 20, 40, f.built.rect(1));
}

test "handlers make nodes hittable in the scene" {
    var f = try Fx.init();
    defer f.deinit();
    const Counter = struct {
        n: u32 = 0,
        fn inc(c: *@This(), _: hit.Interaction) void {
            c.n += 1;
        }
    };
    var c: Counter = .{};
    const root = f.ctx.div().flexCol()
        .child(f.ctx.div().h(50).withKey("button").onClick(Counter, &c, Counter.inc))
        .child(f.ctx.div().h(50).withKey("plain"));
    try f.build(root, 100, 100);
    const button = f.built.nodeByKey("button").?;
    const plain = f.built.nodeByKey("plain").?;
    try testing.expectEqual(@as(?hit.Id, @fromBackingInt(@intCast(button))), f.built.scene.hitTest(.{ .x = 5, .y = 5 }));
    try testing.expect(f.built.scene.hitTest(.{ .x = 5, .y = 75 }) == null);
    try testing.expect(plain != button);
    const h = f.built.elements.items[button].handlers.click.?;
    h.func(h.ctx, .{ .click = .{ .target = @fromBackingInt(@intCast(button)), .button = .left, .pos = .{ .x = 0, .y = 0 }, .count = 1 } });
    try testing.expectEqual(@as(u32, 1), c.n);
}

test "nodeByKey finds the first match and null for none" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().child(f.ctx.div().withKey("a")).child(f.ctx.div().withKey("a")).child(f.ctx.div().withKey("b"));
    try f.build(root, 100, 100);
    try testing.expectEqual(@as(usize, 1), f.built.nodeByKey("a").?);
    try testing.expectEqual(@as(usize, 3), f.built.nodeByKey("b").?);
    try testing.expect(f.built.nodeByKey("zzz") == null);
}

test "display none: no space, never hit" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().itemsStart()
        .child(f.ctx.div().size(50, 50).hidden().focus())
        .child(f.ctx.div().size(30, 30).focus());
    try f.build(root, 100, 100);
    try expectRect(0, 0, 30, 30, f.built.absoluteRect(f.built.count() - 1));
    var order: std.ArrayList(hit.Id) = .empty;
    defer order.deinit(testing.allocator);
    try f.built.scene.focusOrder(&order);
    try testing.expectEqual(@as(usize, 1), order.items.len);
}

test "lookOf: base, then hover, then active" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol()
        .child(f.ctx.div().h(50).bg(red).rounded(4).hover(.{ .bg = green }).active(.{ .bg = blue }).onClick(u8, @constCast(&@as(u8, 0)), noop));
    try f.build(root, 100, 100);
    var st: hit.State = .{};
    try testing.expect(std.meta.eql(f.built.lookOf(1, &st).bg.?, red));
    var out: std.ArrayList(hit.Interaction) = .empty;
    defer out.deinit(testing.allocator);
    try st.pointerAt(testing.allocator, &f.built.scene, .{ .x = 5, .y = 5 }, &out);
    const hovered = f.built.lookOf(1, &st);
    try testing.expect(std.meta.eql(hovered.bg.?, green));
    try testing.expectEqual(@as(f32, 4), hovered.radius);
    st.pressed = @fromBackingInt(@intCast(1));
    try testing.expect(std.meta.eql(f.built.lookOf(1, &st).bg.?, blue));
    try testing.expect(std.meta.eql(f.built.lookOf(0, &st).bg == null, true));
}

fn noop(_: *u8, _: hit.Interaction) void {}

test "text colour inherits from the nearest ancestor, then the default" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol().itemsStart().textColor(red)
        .child(f.ctx.text("a"))
        .child(f.ctx.div().textColor(green).child(f.ctx.text("b")))
        .child(f.ctx.text("c").textColor(blue));
    try f.build(root, 100, 100);
    try testing.expect(std.meta.eql(f.built.text_colors.items[1], red));
    try testing.expect(std.meta.eql(f.built.text_colors.items[3], green));
    try testing.expect(std.meta.eql(f.built.text_colors.items[4], blue));
    var f2 = try Fx.init();
    defer f2.deinit();
    try f2.build(f2.ctx.div().child(f2.ctx.text("x")), 100, 100);
    try testing.expect(std.meta.eql(f2.built.text_colors.items[1], f2.ctx.default_text_color));
}

test "scroll: the offset shifts children in the scene, not in layout; clamping" {
    var f = try Fx.init();
    defer f.deinit();
    try f.scroll.set("list", .{ .x = 0, .y = 30 });
    const list = f.ctx.div().flexCol().h(100).scrollable().withKey("list");
    for (0..5) |_| _ = list.child(f.ctx.div().h(50).noShrink().focus());
    try f.build(f.ctx.div().flexCol().child(list), 100, 300);
    const first = f.built.nodeByKey("list").? + 1;
    try expectRect(0, 0, 100, 50, f.built.rect(first));
    try expectRect(0, -30, 100, 50, f.built.absoluteRect(first));
    try testing.expect(f.built.scene.hitTest(.{ .x = 5, .y = 5 }) != null);
    try testing.expectEqual(@as(f32, 250), f.built.contentSize(f.built.nodeByKey("list").?).h);
    try f.scroll.scrollBy("list", .{ .x = 0, .y = 1000 }, f.built.contentSize(f.built.nodeByKey("list").?), .{ .w = 100, .h = 100 });
    try testing.expectEqual(@as(f32, 150), f.scroll.get("list").y);
    try f.scroll.scrollBy("list", .{ .x = 0, .y = -1000 }, .{ .w = 100, .h = 250 }, .{ .w = 100, .h = 100 });
    try testing.expectEqual(@as(f32, 0), f.scroll.get("list").y);
    try f.scroll.scrollBy("list", .{ .x = 50, .y = 5 }, .{ .w = 100, .h = 50 }, .{ .w = 100, .h = 100 });
    try testing.expectEqual(@as(f32, 0), f.scroll.get("list").y);
    try testing.expectEqual(@as(f32, 0), f.scroll.get("never set").x);
}

test "a scroll view is scrollable and clips in the scene; clip alone only clips" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol()
        .child(f.ctx.div().flexCol().h(40).scrollable().withKey("s").child(f.ctx.div().h(200).noShrink().focus()))
        .child(f.ctx.div().flexCol().h(40).clip().withKey("c").child(f.ctx.div().h(200).noShrink().focus()));
    try f.build(root, 100, 200);
    // below the clipped views' own rectangles nothing is hit, though the children overflow
    try testing.expect(f.built.scene.hitTest(.{ .x = 5, .y = 100 }) == null);
    const s = f.built.nodeByKey("s").?;
    try testing.expectEqual(@as(?hit.Id, @fromBackingInt(@intCast(s + 1))), f.built.scene.hitTest(.{ .x = 5, .y = 5 }));
}

test "absolute elements are out of the flow" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().itemsStart().w(200).h(200)
        .child(f.ctx.div().size(20, 20))
        .child(f.ctx.div().size(30, 30).absolute(.{ .right = 10, .bottom = 10 }));
    try f.build(root, 300, 300);
    try expectRect(0, 0, 20, 20, f.built.rect(1));
    try expectRect(160, 160, 30, 30, f.built.rect(2));
}

test "build twice reuses the Built and does not leak" {
    var f = try Fx.init();
    defer f.deinit();
    for (0..3) |_| {
        _ = f.arena.reset(.retain_capacity);
        f.ctx.oom = false;
        const root = f.ctx.div().flexCol().child(f.ctx.text("one")).child(f.ctx.text("two words here"));
        try f.build(root, 80, 200);
        try testing.expectEqual(@as(usize, 3), f.built.count());
    }
}

test "an arena that runs out reports OutOfMemory instead of crashing" {
    // The context's arena is the caller's to free: it backs the failing allocator so that the elements the
    // builders made before the failure are released when this test ends (and are not reported as leaks).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 3 });
    var ctx = Ctx.init(failing.allocator(), fake_spec);
    var built = Built.init(testing.allocator);
    defer built.deinit();
    var scroll = ScrollState.init(testing.allocator);
    defer scroll.deinit();
    const root = ctx.div().child(ctx.div()).child(ctx.div()).child(ctx.text("hello")).child(ctx.div());
    try testing.expect(ctx.oom);
    try testing.expectError(error.OutOfMemory, built.build(root, .{ .w = 10, .h = 10 }, &scroll));
}

test "build under allocation failure frees what it took" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol().child(f.ctx.text("one two three")).child(f.ctx.div().h(10).focus());
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = i });
        var built = Built.init(failing.allocator());
        defer built.deinit();
        built.build(root, .{ .w = 50, .h = 50 }, &f.scroll) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            continue;
        };
    }
}

test "any tree: finite rectangles, no panic (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("element fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..100) |_| {
        var f = try Fx.init();
        defer f.deinit();
        var nodes: [20]*Element = undefined;
        nodes[0] = f.ctx.div();
        for (1..nodes.len) |i| {
            const e = if (rnd.boolean()) f.ctx.div() else f.ctx.text("some words to wrap around\nok");
            _ = e.w(rnd.float(f32) * 100).p(rnd.float(f32) * 5).grow(rnd.float(f32));
            if (rnd.boolean()) _ = e.flexCol();
            if (rnd.uintLessThan(u8, 8) == 0) _ = e.hidden();
            if (rnd.uintLessThan(u8, 5) == 0) _ = e.scrollable().withKey("k");
            if (rnd.boolean()) _ = e.focus();
            if (e.kind == .div) nodes[i] = e;
            _ = nodes[rnd.uintLessThan(usize, i)].child(e);
            if (e.kind != .div) nodes[i] = nodes[0];
        }
        try f.build(nodes[0], rnd.float(f32) * 400, rnd.float(f32) * 400);
        for (0..f.built.count()) |n| {
            const r = f.built.absoluteRect(n);
            for ([_]f32{ r.x, r.y, r.w, r.h }) |v| try testing.expect(std.math.isFinite(v));
        }
    }
}

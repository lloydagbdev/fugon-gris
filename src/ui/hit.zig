//! Hit-testing and pointer/focus state, pure: a `Scene` of rectangles (the app copies layout results into it each
//! frame) and a `State` that turns gris events into semantic `Interaction`s for scene nodes.
//!
//! EXPERIMENTAL (see docs/ui-design.md).
//!
//! ## Rules
//! - Node rectangles are relative to the parent's origin (same as `layout.Tree.rect`). Later siblings are on top of earlier ones.
//! - A node is *hittable* when any of `clickable`, `scrollable`, `focusable`, `block` is set. `hitTest(p)` returns the topmost
//!   hittable node containing `p`, searching children before the node itself, last child first. Non-hittable nodes are transparent.
//!   `block` makes a node hittable only to stop the point reaching what is under it (a popup, a modal backdrop).
//! - `clip` on a node: its descendants are only hit where they intersect the node's own rectangle.
//! - A rectangle contains a point on its left/top edge and not on its right/bottom edge.
//! - Targets of an interaction: `press`/`release`/`click` go to the nearest `clickable` ancestor-or-self of the hit node; `scroll` to the nearest
//!   `scrollable`; focus to the nearest `focusable`; `hover` is the hit node itself (the app asks `isHovered(id)`, which is true for the node
//!   and all its ancestors).
//! - `click` needs the press and the release on the same clickable target. Multi-click: a press within `multi_click_ms` and
//!   `multi_click_slop` pixels of the previous press on the same target has `count` one higher, up to `max_click_count`; otherwise 1.
//! - While a button is held, pointer moves emit `drag` to the pressed target (even outside it): pointer capture without the platform.
//! - A press moves focus to the nearest focusable ancestor-or-self of the hit node, or clears focus when there is none (`focus` interaction when it changes).
//! - `key` and `text` events are delivered to the focused node (`target` null when nothing is focused).
//! - A `focus = false` window event clears hover and the pressed state (emitting `hover` to null) but keeps the focused node.
const std = @import("std");
const gris = @import("gris");

pub const Rect = gris.Rect;
pub const Point = gris.Point;

pub const Id = enum(u32) { _ };

pub const Flags = struct {
    clickable: bool = false,
    scrollable: bool = false,
    focusable: bool = false,
    clip: bool = false,
    block: bool = false,

    pub fn hittable(f: Flags) bool {
        return f.clickable or f.scrollable or f.focusable or f.block;
    }
};

/// A press this soon (and this close) after the previous one on the same target continues the click count.
pub const multi_click_ms: u64 = 400;
/// How far the pointer may be from the previous press and still continue the click count, in logical pixels.
pub const multi_click_slop: f32 = 4;
/// Triple click is the deepest the count goes; later presses keep counting 3 rather than starting over.
pub const max_click_count: u8 = 3;

/// One node: its rectangle relative to the parent, its flags, and the links that make the tree and the root list
/// walkable without allocating. Children are a doubly-linked list in paint order (later siblings on top); roots are a
/// doubly-linked list too, so hit testing can start at the topmost node and walk down without recursion.
const Node = struct {
    rect: Rect,
    flags: Flags,
    parent: ?Id = null,
    first_child: ?Id = null,
    last_child: ?Id = null,
    prev: ?Id = null,
    next: ?Id = null,
    prev_root: ?Id = null,
    next_root: ?Id = null,
};

/// The largest index an `Id` (`u32`) can name. A scene may grow one past that before `add` refuses, which keeps the
/// `@intCast` below in range; memory runs out long before this is reachable on any real target.
const max_nodes: usize = std.math.maxInt(u32);

pub const Scene = struct {
    gpa: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    first_root: ?Id = null,
    last_root: ?Id = null,

    pub fn init(gpa: std.mem.Allocator) Scene {
        return .{ .gpa = gpa };
    }
    pub fn deinit(s: *Scene) void {
        s.nodes.deinit(s.gpa);
        s.nodes = .empty;
        s.first_root = null;
        s.last_root = null;
    }
    /// Forgets every node, keeping memory, for rebuilding each frame.
    pub fn clear(s: *Scene) void {
        s.nodes.clearRetainingCapacity();
        s.first_root = null;
        s.last_root = null;
    }
    /// Adds a node as the last (topmost) child of `parent`, or a new root when null. `rect` is relative to the parent.
    pub fn add(s: *Scene, parent: ?Id, rect: Rect, flags: Flags) !Id {
        if (parent) |p| {
            // A bad parent is a caller bug, but not a panic: report it before anything is linked.
            if (s.node(p) == null) return error.InvalidParent;
        }
        if (s.nodes.items.len > max_nodes) return error.OutOfMemory;
        const id: Id = @fromBackingInt(@intCast(s.nodes.items.len));
        try s.nodes.append(s.gpa, .{ .rect = rect, .flags = flags, .parent = parent });
        if (parent) |p| {
            const pn = &s.nodes.items[@backingInt(p)];
            if (pn.last_child) |last| {
                s.nodes.items[@backingInt(last)].next = id;
                s.nodes.items[@backingInt(id)].prev = last;
            } else {
                pn.first_child = id;
            }
            pn.last_child = id;
        } else {
            if (s.last_root) |last| {
                s.nodes.items[@backingInt(last)].next_root = id;
                s.nodes.items[@backingInt(id)].prev_root = last;
            } else {
                s.first_root = id;
            }
            s.last_root = id;
        }
        return id;
    }
    /// The rectangle in root coordinates.
    pub fn absolute(s: *const Scene, id: Id) Rect {
        const self = s.node(id) orelse return .{};
        var out = self.rect;
        var parent = self.parent;
        while (parent) |pid| {
            const pn = s.node(pid) orelse break;
            out.x += pn.rect.x;
            out.y += pn.rect.y;
            parent = pn.parent;
        }
        return out;
    }
    pub fn hitTest(s: *const Scene, p: Point) ?Id {
        // Reverse paint order: the last-painted node first, then its subtree from the top, then its earlier siblings,
        // then its parent. The first hittable node that contains `p` wins; transparent ones are skipped.
        var cur = s.topmost();
        while (cur) |id| {
            const n = s.node(id) orelse return null;
            if (n.flags.hittable() and s.containsWithClip(id, p)) return id;
            cur = s.nextTopmost(id);
        }
        return null;
    }
    /// True when `ancestor` is `id` or one of its ancestors.
    pub fn isAncestorOrSelf(s: *const Scene, ancestor: Id, id: Id) bool {
        if (s.node(ancestor) == null) return false;
        var cur: ?Id = id;
        while (cur) |c| {
            if (c == ancestor) return true;
            const n = s.node(c) orelse return false;
            cur = n.parent;
        }
        return false;
    }
    /// Focusable nodes in tree (pre-)order, appended to `out`. Appends allocate with the scene's allocator, so `out`
    /// must be freed with the same one.
    pub fn focusOrder(s: *const Scene, out: *std.ArrayList(Id)) !void {
        try s.collectFocus(s.gpa, out);
    }

    /// Focusable nodes in tree (pre-)order, appended to `out` with `gpa` (so a caller with its own scratch
    /// allocator can free the list with it even when an append fails half way).
    fn collectFocus(s: *const Scene, gpa: std.mem.Allocator, out: *std.ArrayList(Id)) !void {
        var cur = s.first_root;
        while (cur) |id| {
            const n = s.node(id) orelse return;
            if (n.flags.focusable) try out.append(gpa, id);
            cur = s.nextPre(id);
        }
    }

    fn node(s: *const Scene, id: Id) ?*const Node {
        const i: usize = @backingInt(id);
        if (i >= s.nodes.items.len) return null;
        return &s.nodes.items[i];
    }

    /// The last-painted node of all: the deepest last child of the last root.
    fn topmost(s: *const Scene) ?Id {
        const root = s.last_root orelse return null;
        return s.deepestLast(root);
    }

    /// The deepest node that follows `id`'s last-child chain (or `id` when it has no children).
    fn deepestLast(s: *const Scene, id: Id) Id {
        var cur = id;
        while (s.node(cur)) |n| {
            cur = n.last_child orelse break;
        }
        return cur;
    }

    /// The next node in reverse paint order after `id` (whose subtree has been visited): the start of the previous
    /// sibling's subtree, else the parent, else the previous root's subtree.
    fn nextTopmost(s: *const Scene, id: Id) ?Id {
        const n = s.node(id) orelse return null;
        if (n.prev) |prev| return s.deepestLast(prev);
        if (n.parent) |parent| return parent;
        if (n.prev_root) |root| return s.deepestLast(root);
        return null;
    }

    /// The next node in pre-order: the first child, else the next sibling of the nearest ancestor that has one, else
    /// the next root.
    fn nextPre(s: *const Scene, id: Id) ?Id {
        const n = s.node(id) orelse return null;
        if (n.first_child) |child| return child;
        var cur = id;
        while (true) {
            const c = s.node(cur) orelse return null;
            if (c.next) |sib| return sib;
            cur = c.parent orelse return c.next_root;
        }
    }

    /// Whether `p` is inside `id` in root coordinates and inside every ancestor that clips. A rectangle with a NaN
    /// or negative size contains no point, so such a node (or clip) never matches.
    fn containsWithClip(s: *const Scene, id: Id, p: Point) bool {
        const n = s.node(id) orelse return false;
        if (!s.absolute(id).contains(p.x, p.y)) return false;
        var parent = n.parent;
        while (parent) |pid| {
            const pn = s.node(pid) orelse return false;
            if (pn.flags.clip and !s.absolute(pid).contains(p.x, p.y)) return false;
            parent = pn.parent;
        }
        return true;
    }
};

pub const Interaction = union(enum) {
    hover: struct { from: ?Id, to: ?Id },
    press: struct { target: Id, button: gris.MouseButton, pos: Point, count: u8 },
    release: struct { target: Id, button: gris.MouseButton, pos: Point },
    click: struct { target: Id, button: gris.MouseButton, pos: Point, count: u8 },
    drag: struct { target: Id, pos: Point, delta: Point },
    scroll: struct { target: Id, delta: Point, mods: gris.Mods },
    focus: struct { from: ?Id, to: ?Id },
    key: struct { target: ?Id, key: gris.Key, mods: gris.Mods, action: gris.Action, char: u21 },
    text: struct { target: ?Id, codepoint: u21 },
};

pub const State = struct {
    hovered: ?Id = null,
    pressed: ?Id = null,
    pressed_button: gris.MouseButton = .left,
    focused: ?Id = null,
    last_press: ?struct { target: Id, pos: Point, time_ms: u64, count: u8 } = null,
    last_pos: ?Point = null,

    /// Feeds one gris event. `pointer` is the pointer position after the event (null when it left the window); a change of
    /// it since the last call is a move. `now_ms` is any monotonic clock, used for multi-clicks. Interactions are appended to `out`.
    pub fn handle(st: *State, gpa: std.mem.Allocator, scene: *const Scene, event: gris.Event, pointer: ?Point, now_ms: u64, out: *std.ArrayList(Interaction)) !void {
        const moved = !samePointer(st.last_pos, pointer);
        // Hover follows the pointer on every event, so a scene that was rebuilt under a still pointer is picked up.
        try st.updateHover(gpa, scene, pointer, out);
        // A button event reports its own position (the drag, if any, already happened in the moves before it); every
        // other kind of event carrying a new pointer position is a move.
        if (moved and event != .button) try st.emitDrag(gpa, pointer, out);

        switch (event) {
            .button => |b| {
                if (b.pressed) {
                    try st.pressEvent(gpa, scene, b, now_ms, out);
                } else {
                    try st.releaseEvent(gpa, scene, b, out);
                }
            },
            .scroll => |sc| {
                if (st.scrollTarget(scene, pointer)) |target| {
                    try out.append(gpa, .{ .scroll = .{ .target = target, .delta = sc.delta, .mods = sc.mods } });
                }
            },
            .key => |k| try out.append(gpa, .{ .key = .{
                .target = st.focused,
                .key = k.key,
                .mods = k.mods,
                .action = k.action,
                .char = k.char,
            } }),
            .text => |codepoint| try out.append(gpa, .{ .text = .{ .target = st.focused, .codepoint = codepoint } }),
            .focus => |has_focus| {
                if (!has_focus) {
                    // The window lost focus: nothing is hovered or pressed any more, but the focused node stays.
                    try st.setHovered(gpa, null, out);
                    st.pressed = null;
                    st.last_pos = null;
                }
            },
            .close, .preedit => {},
        }

        st.last_pos = pointer;
    }

    /// A pointer position without an event (a frame where only the pointer moved or the scene changed under it).
    pub fn pointerAt(st: *State, gpa: std.mem.Allocator, scene: *const Scene, pointer: ?Point, out: *std.ArrayList(Interaction)) !void {
        const moved = !samePointer(st.last_pos, pointer);
        try st.updateHover(gpa, scene, pointer, out);
        if (moved) try st.emitDrag(gpa, pointer, out);
        st.last_pos = pointer;
    }

    pub fn isHovered(st: *const State, scene: *const Scene, id: Id) bool {
        const hovered = st.hovered orelse return false;
        return scene.isAncestorOrSelf(id, hovered);
    }

    /// Moves focus to the next (or previous) focusable node in tree order, wrapping; emits `focus`. Without a focused node it picks the first (last).
    pub fn focusNext(st: *State, gpa: std.mem.Allocator, scene: *const Scene, reverse: bool, out: *std.ArrayList(Interaction)) !void {
        var order: std.ArrayList(Id) = .empty;
        defer order.deinit(gpa); // also frees a partly filled list when an append below fails
        try scene.collectFocus(gpa, &order);
        const n = order.items.len;
        if (n == 0) return;

        var index: usize = if (reverse) n - 1 else 0;
        if (st.focused) |focused| {
            for (order.items, 0..) |id, i| {
                if (id == focused) {
                    index = if (reverse) (i + n - 1) % n else (i + 1) % n;
                    break;
                }
            }
        }

        const to = order.items[index];
        const from = st.focused;
        if (from == null or from.? != to) {
            try out.append(gpa, .{ .focus = .{ .from = from, .to = to } });
            st.focused = to;
        }
    }

    /// Forgets state about nodes that no longer exist (the scene was rebuilt smaller): ids >= `node_count` are dropped without events.
    pub fn sceneChanged(st: *State, node_count: usize) void {
        if (st.hovered) |id| {
            if (!live(id, node_count)) st.hovered = null;
        }
        if (st.pressed) |id| {
            if (!live(id, node_count)) st.pressed = null;
        }
        if (st.focused) |id| {
            if (!live(id, node_count)) st.focused = null;
        }
        if (st.last_press) |press| {
            if (!live(press.target, node_count)) st.last_press = null;
        }
    }

    fn updateHover(st: *State, gpa: std.mem.Allocator, scene: *const Scene, pointer: ?Point, out: *std.ArrayList(Interaction)) !void {
        const to: ?Id = if (pointer) |p| scene.hitTest(p) else null;
        try st.setHovered(gpa, to, out);
    }

    /// Records the new hovered node, emitting `hover` only when it changes.
    fn setHovered(st: *State, gpa: std.mem.Allocator, to: ?Id, out: *std.ArrayList(Interaction)) !void {
        if (to == st.hovered) return;
        const from = st.hovered;
        try out.append(gpa, .{ .hover = .{ .from = from, .to = to } });
        st.hovered = to;
    }

    /// A moved pointer with a button held drags the pressed target, wherever the pointer is now.
    fn emitDrag(st: *State, gpa: std.mem.Allocator, pointer: ?Point, out: *std.ArrayList(Interaction)) !void {
        const target = st.pressed orelse return;
        const pos = pointer orelse return;
        const prev = st.last_pos orelse pos;
        try out.append(gpa, .{ .drag = .{ .target = target, .pos = pos, .delta = .{ .x = pos.x - prev.x, .y = pos.y - prev.y } } });
    }

    fn pressEvent(st: *State, gpa: std.mem.Allocator, scene: *const Scene, b: ButtonEvent, now_ms: u64, out: *std.ArrayList(Interaction)) !void {
        const hit = scene.hitTest(b.pos);

        // Focus moves first, even when the press lands on nothing clickable (that is how focus is cleared).
        const focus_from = st.focused;
        const focus_to = nearest(scene, hit, .focusable);
        if (focus_from != focus_to) {
            try out.append(gpa, .{ .focus = .{ .from = focus_from, .to = focus_to } });
            st.focused = focus_to;
        }

        const target = nearest(scene, hit, .clickable) orelse return;
        const count = st.nextClickCount(target, b.pos, now_ms);
        try out.append(gpa, .{ .press = .{ .target = target, .button = b.button, .pos = b.pos, .count = count } });
        st.pressed = target;
        st.pressed_button = b.button;
    }

    fn releaseEvent(st: *State, gpa: std.mem.Allocator, scene: *const Scene, b: ButtonEvent, out: *std.ArrayList(Interaction)) !void {
        const under = nearest(scene, scene.hitTest(b.pos), .clickable);
        if (st.pressed) |target| {
            // Another button's release neither ends this capture nor clicks it.
            if (b.button != st.pressed_button) return;
            try out.append(gpa, .{ .release = .{ .target = target, .button = b.button, .pos = b.pos } });
            const same_target = if (under) |u| u == target else false;
            if (same_target) {
                const count = if (st.last_press) |last| (if (last.target == target) last.count else 1) else 1;
                try out.append(gpa, .{ .click = .{ .target = target, .button = b.button, .pos = b.pos, .count = count } });
            }
            st.pressed = null;
            return;
        }
        if (under) |target| try out.append(gpa, .{ .release = .{ .target = target, .button = b.button, .pos = b.pos } });
    }

    /// The count this press gets: one higher than the previous one on the same target when it is close enough in
    /// time and space, otherwise 1. Records the press for the next one (and for the click).
    fn nextClickCount(st: *State, target: Id, pos: Point, now_ms: u64) u8 {
        const count: u8 = if (st.last_press) |last| blk: {
            const near_enough = last.target == target and now_ms -| last.time_ms <= multi_click_ms and withinSlop(last.pos, pos);
            break :blk if (near_enough) @min(last.count +| 1, max_click_count) else 1;
        } else 1;
        st.last_press = .{ .target = target, .pos = pos, .time_ms = now_ms, .count = count };
        return count;
    }

    fn scrollTarget(st: *State, scene: *const Scene, pointer: ?Point) ?Id {
        const pos = pointer orelse st.last_pos orelse return null;
        return nearest(scene, scene.hitTest(pos), .scrollable);
    }
};

/// The nearest ancestor-or-self of `from` that has `want` set; null when there is none.
fn nearest(scene: *const Scene, from: ?Id, want: Want) ?Id {
    var cur = from;
    while (cur) |id| {
        const n = scene.node(id) orelse return null;
        const found = switch (want) {
            .clickable => n.flags.clickable,
            .scrollable => n.flags.scrollable,
            .focusable => n.flags.focusable,
        };
        if (found) return id;
        cur = n.parent;
    }
    return null;
}

const ButtonEvent = @FieldType(gris.Event, "button");
const Want = enum { clickable, scrollable, focusable };

fn live(id: Id, node_count: usize) bool {
    return @as(usize, @backingInt(id)) < node_count;
}

fn samePointer(a: ?Point, b: ?Point) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?.x == b.?.x and a.?.y == b.?.y;
}

fn withinSlop(a: Point, b: Point) bool {
    const dx = a.x - b.x;
    const dy = a.y - b.y;
    return dx * dx + dy * dy <= multi_click_slop * multi_click_slop;
}

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;

fn rc(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}
fn pt(x: f32, y: f32) Point {
    return .{ .x = x, .y = y };
}

const Fixture = struct {
    scene: Scene,
    st: State = .{},
    out: std.ArrayList(Interaction) = .empty,

    fn init() Fixture {
        return .{ .scene = Scene.init(testing.allocator) };
    }
    fn deinit(f: *Fixture) void {
        f.scene.deinit();
        f.out.deinit(testing.allocator);
    }
    fn send(f: *Fixture, e: gris.Event, p: ?Point, t: u64) !void {
        try f.st.handle(testing.allocator, &f.scene, e, p, t, &f.out);
    }
    fn press(f: *Fixture, p: Point, t: u64) !void {
        try f.send(.{ .button = .{ .button = .left, .pressed = true, .pos = p, .mods = .{} } }, p, t);
    }
    fn release(f: *Fixture, p: Point, t: u64) !void {
        try f.send(.{ .button = .{ .button = .left, .pressed = false, .pos = p, .mods = .{} } }, p, t);
    }
    fn take(f: *Fixture) []const Interaction {
        return f.out.items;
    }
};

test "hitTest: topmost hittable node, later siblings on top, transparent nodes are skipped" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    const root = try s.add(null, rc(0, 0, 200, 200), .{});
    const under = try s.add(root, rc(10, 10, 100, 100), .{ .clickable = true });
    const over = try s.add(root, rc(50, 50, 100, 100), .{ .clickable = true });
    _ = try s.add(root, rc(0, 0, 200, 20), .{}); // transparent strip on top
    try testing.expectEqual(under, s.hitTest(pt(20, 15)).?);
    try testing.expectEqual(over, s.hitTest(pt(60, 60)).?);
    try testing.expectEqual(over, s.hitTest(pt(100, 100)).?);
    try testing.expect(s.hitTest(pt(180, 180)) == null);
    try testing.expect(s.hitTest(pt(-1, 5)) == null);
}

test "hitTest: children before their parent, coordinates relative to the parent, edges half-open" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    const root = try s.add(null, rc(0, 0, 300, 300), .{});
    const panel = try s.add(root, rc(100, 100, 100, 100), .{ .clickable = true });
    const button = try s.add(panel, rc(10, 10, 20, 20), .{ .clickable = true });
    try testing.expectEqual(button, s.hitTest(pt(115, 115)).?);
    try testing.expectEqual(panel, s.hitTest(pt(105, 105)).?);
    try testing.expectEqual(button, s.hitTest(pt(110, 110)).?);
    try testing.expectEqual(panel, s.hitTest(pt(130, 130)).?);
    try testing.expect(s.hitTest(pt(200, 150)) == null);
    try testing.expectEqual(@as(f32, 110), s.absolute(button).x);
}

test "hitTest: clip stops children outside the parent's rectangle; without clip they are hit" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    const root = try s.add(null, rc(0, 0, 300, 300), .{});
    const clipped = try s.add(root, rc(0, 0, 50, 50), .{ .clip = true });
    const spill = try s.add(clipped, rc(40, 40, 50, 50), .{ .clickable = true });
    const open = try s.add(root, rc(100, 0, 50, 50), .{});
    const spill2 = try s.add(open, rc(40, 40, 50, 50), .{ .clickable = true });
    try testing.expectEqual(spill, s.hitTest(pt(45, 45)).?);
    try testing.expect(s.hitTest(pt(60, 60)) == null);
    try testing.expectEqual(spill2, s.hitTest(pt(160, 60)).?);
}

test "hitTest: block stops the point reaching what is below" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    const root = try s.add(null, rc(0, 0, 100, 100), .{});
    _ = try s.add(root, rc(0, 0, 100, 100), .{ .clickable = true });
    const modal = try s.add(root, rc(0, 0, 100, 100), .{ .block = true });
    try testing.expectEqual(modal, s.hitTest(pt(50, 50)).?);
}

test "isAncestorOrSelf and focusOrder" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    const root = try s.add(null, rc(0, 0, 100, 100), .{});
    const a = try s.add(root, rc(0, 0, 50, 50), .{ .focusable = true });
    const a1 = try s.add(a, rc(0, 0, 10, 10), .{ .focusable = true });
    const b = try s.add(root, rc(50, 0, 50, 50), .{ .focusable = true });
    _ = try s.add(root, rc(0, 50, 50, 50), .{ .clickable = true });
    try testing.expect(s.isAncestorOrSelf(root, a1) and s.isAncestorOrSelf(a, a1) and s.isAncestorOrSelf(a1, a1));
    try testing.expect(!s.isAncestorOrSelf(b, a1));
    var order: std.ArrayList(Id) = .empty;
    defer order.deinit(testing.allocator);
    try s.focusOrder(&order);
    try testing.expectEqualSlices(Id, &.{ a, a1, b }, order.items);
}

test "clear rebuilds a scene" {
    var s = Scene.init(testing.allocator);
    defer s.deinit();
    for (0..2) |_| {
        s.clear();
        const root = try s.add(null, rc(0, 0, 10, 10), .{ .clickable = true });
        try testing.expectEqual(root, s.hitTest(pt(5, 5)).?);
    }
}

test "hover is reported when the hit node changes, and ancestors are hovered too" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 200, 100), .{});
    const a = try f.scene.add(root, rc(0, 0, 100, 100), .{ .clickable = true });
    const a1 = try f.scene.add(a, rc(10, 10, 20, 20), .{ .clickable = true });
    try f.st.pointerAt(testing.allocator, &f.scene, pt(15, 15), &f.out);
    try testing.expectEqual(@as(usize, 1), f.take().len);
    try testing.expectEqual(a1, f.take()[0].hover.to.?);
    try testing.expect(f.take()[0].hover.from == null);
    try testing.expect(f.st.isHovered(&f.scene, a1) and f.st.isHovered(&f.scene, a) and f.st.isHovered(&f.scene, root));
    f.out.clearRetainingCapacity();
    try f.st.pointerAt(testing.allocator, &f.scene, pt(16, 16), &f.out); // same node: nothing
    try testing.expectEqual(@as(usize, 0), f.take().len);
    try f.st.pointerAt(testing.allocator, &f.scene, pt(60, 60), &f.out);
    try testing.expectEqual(a, f.take()[0].hover.to.?);
    try testing.expectEqual(a1, f.take()[0].hover.from.?);
    try testing.expect(!f.st.isHovered(&f.scene, a1));
    f.out.clearRetainingCapacity();
    try f.st.pointerAt(testing.allocator, &f.scene, null, &f.out);
    try testing.expect(f.take()[0].hover.to == null);
}

test "press then release on the same target is a click" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const b = try f.scene.add(root, rc(10, 10, 50, 50), .{ .clickable = true });
    try f.press(pt(20, 20), 0);
    try f.release(pt(25, 25), 50);
    var kinds: [8]std.meta.Tag(Interaction) = undefined;
    for (f.take(), 0..) |i, n| kinds[n] = i;
    const want = [_]std.meta.Tag(Interaction){ .hover, .press, .release, .click };
    try testing.expectEqualSlices(std.meta.Tag(Interaction), &want, kinds[0..f.take().len]);
    const click = f.take()[3].click;
    try testing.expectEqual(b, click.target);
    try testing.expectEqual(@as(u8, 1), click.count);
}

test "release on another target is not a click, but still a release for the pressed one" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const a = try f.scene.add(root, rc(0, 0, 40, 40), .{ .clickable = true });
    _ = try f.scene.add(root, rc(60, 0, 40, 40), .{ .clickable = true });
    try f.press(pt(10, 10), 0);
    f.out.clearRetainingCapacity();
    try f.release(pt(70, 10), 50);
    for (f.take()) |i| try testing.expect(i != .click);
    var saw_release = false;
    for (f.take()) |i| if (i == .release) {
        saw_release = true;
        try testing.expectEqual(a, i.release.target);
    };
    try testing.expect(saw_release);
}

test "press and click go to the nearest clickable ancestor of the hit node" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const card = try f.scene.add(root, rc(0, 0, 100, 100), .{ .clickable = true });
    _ = try f.scene.add(card, rc(10, 10, 30, 30), .{ .focusable = true }); // hit node, not clickable
    try f.press(pt(20, 20), 0);
    try f.release(pt(20, 20), 10);
    var clicks: usize = 0;
    for (f.take()) |i| if (i == .click) {
        clicks += 1;
        try testing.expectEqual(card, i.click.target);
    };
    try testing.expectEqual(@as(usize, 1), clicks);
}

test "multi-click counts within time and slop, and resets otherwise" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    _ = try f.scene.add(root, rc(0, 0, 100, 100), .{ .clickable = true });
    const counts = [_]u8{ 1, 2, 3, 3 };
    for (counts, 0..) |want, n| {
        f.out.clearRetainingCapacity();
        try f.press(pt(10, 10), @as(u64, n) * 100);
        try f.release(pt(10, 10), @as(u64, n) * 100 + 10);
        var got: u8 = 0;
        for (f.take()) |i| if (i == .click) {
            got = i.click.count;
        };
        try testing.expectEqual(want, got);
    }
    f.out.clearRetainingCapacity();
    try f.press(pt(10, 10), 5000); // too late
    try f.release(pt(10, 10), 5010);
    for (f.take()) |i| if (i == .click) try testing.expectEqual(@as(u8, 1), i.click.count);
    f.out.clearRetainingCapacity();
    try f.press(pt(80, 80), 5100); // too far
    try f.release(pt(80, 80), 5110);
    for (f.take()) |i| if (i == .click) try testing.expectEqual(@as(u8, 1), i.click.count);
}

test "drag goes to the pressed target while the button is held, even outside it" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 200, 100), .{});
    const knob = try f.scene.add(root, rc(0, 0, 20, 20), .{ .clickable = true });
    try f.press(pt(10, 10), 0);
    f.out.clearRetainingCapacity();
    try f.send(.{ .focus = true }, pt(100, 50), 10); // an event carrying a new pointer position is a move
    var drags: usize = 0;
    for (f.take()) |i| if (i == .drag) {
        drags += 1;
        try testing.expectEqual(knob, i.drag.target);
        try testing.expectApproxEqAbs(@as(f32, 90), i.drag.delta.x, 0.01);
        try testing.expectApproxEqAbs(@as(f32, 40), i.drag.delta.y, 0.01);
    };
    try testing.expectEqual(@as(usize, 1), drags);
    f.out.clearRetainingCapacity();
    try f.release(pt(100, 50), 20);
    for (f.take()) |i| try testing.expect(i != .drag);
    try f.st.pointerAt(testing.allocator, &f.scene, pt(110, 60), &f.out);
    for (f.take()) |i| try testing.expect(i != .drag);
}

test "scroll goes to the nearest scrollable ancestor under the pointer" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const list = try f.scene.add(root, rc(0, 0, 100, 100), .{ .scrollable = true });
    _ = try f.scene.add(list, rc(0, 0, 50, 50), .{ .clickable = true });
    try f.send(.{ .scroll = .{ .delta = pt(0, -3), .mods = .{} } }, pt(10, 10), 0);
    var n: usize = 0;
    for (f.take()) |i| if (i == .scroll) {
        n += 1;
        try testing.expectEqual(list, i.scroll.target);
        try testing.expectEqual(@as(f32, -3), i.scroll.delta.y);
    };
    try testing.expectEqual(@as(usize, 1), n);
    f.out.clearRetainingCapacity();
    try f.send(.{ .scroll = .{ .delta = pt(0, -3), .mods = .{} } }, pt(500, 500), 1);
    for (f.take()) |i| try testing.expect(i != .scroll);
}

test "a press focuses the nearest focusable, or clears focus" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 200, 100), .{});
    const input = try f.scene.add(root, rc(0, 0, 100, 100), .{ .focusable = true });
    _ = try f.scene.add(root, rc(100, 0, 100, 100), .{ .clickable = true });
    try f.press(pt(10, 10), 0);
    try testing.expectEqual(input, f.st.focused.?);
    var saw = false;
    for (f.take()) |i| if (i == .focus) {
        saw = true;
        try testing.expectEqual(input, i.focus.to.?);
        try testing.expect(i.focus.from == null);
    };
    try testing.expect(saw);
    try f.release(pt(10, 10), 5);
    f.out.clearRetainingCapacity();
    try f.press(pt(150, 10), 1000);
    try testing.expect(f.st.focused == null);
    var cleared = false;
    for (f.take()) |i| if (i == .focus) {
        cleared = true;
        try testing.expectEqual(input, i.focus.from.?);
        try testing.expect(i.focus.to == null);
    };
    try testing.expect(cleared);
}

test "key and text go to the focused node" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const input = try f.scene.add(root, rc(0, 0, 100, 100), .{ .focusable = true });
    try f.send(.{ .text = 'x' }, null, 0);
    try testing.expect(f.take()[f.take().len - 1].text.target == null);
    f.out.clearRetainingCapacity();
    try f.press(pt(5, 5), 1);
    f.out.clearRetainingCapacity();
    try f.send(.{ .text = 'x' }, pt(5, 5), 2);
    try f.send(.{ .key = .{ .key = .a, .mods = .{}, .action = .press } }, pt(5, 5), 3);
    try testing.expectEqual(input, f.take()[0].text.target.?);
    try testing.expectEqual(@as(u21, 'x'), f.take()[0].text.codepoint);
    try testing.expectEqual(input, f.take()[1].key.target.?);
}

test "focusNext cycles in tree order and wraps, in both directions" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const a = try f.scene.add(root, rc(0, 0, 10, 10), .{ .focusable = true });
    const b = try f.scene.add(root, rc(10, 0, 10, 10), .{ .focusable = true });
    const c = try f.scene.add(root, rc(20, 0, 10, 10), .{ .focusable = true });
    try f.st.focusNext(testing.allocator, &f.scene, false, &f.out);
    try testing.expectEqual(a, f.st.focused.?);
    try f.st.focusNext(testing.allocator, &f.scene, false, &f.out);
    try f.st.focusNext(testing.allocator, &f.scene, false, &f.out);
    try testing.expectEqual(c, f.st.focused.?);
    try f.st.focusNext(testing.allocator, &f.scene, false, &f.out);
    try testing.expectEqual(a, f.st.focused.?);
    try f.st.focusNext(testing.allocator, &f.scene, true, &f.out);
    try testing.expectEqual(c, f.st.focused.?);
    try f.st.focusNext(testing.allocator, &f.scene, true, &f.out);
    try testing.expectEqual(b, f.st.focused.?);
}

test "focusNext with nothing focusable does nothing" {
    var f = Fixture.init();
    defer f.deinit();
    _ = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    try f.st.focusNext(testing.allocator, &f.scene, false, &f.out);
    try testing.expect(f.st.focused == null);
    try testing.expectEqual(@as(usize, 0), f.take().len);
}

test "the window losing focus clears hover and pressed but keeps the focused node" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    const input = try f.scene.add(root, rc(0, 0, 100, 100), .{ .focusable = true, .clickable = true });
    try f.press(pt(5, 5), 0);
    f.out.clearRetainingCapacity();
    try f.send(.{ .focus = false }, null, 1);
    try testing.expect(f.st.hovered == null and f.st.pressed == null);
    try testing.expectEqual(input, f.st.focused.?);
    var cleared = false;
    for (f.take()) |i| if (i == .hover and i.hover.to == null) {
        cleared = true;
    };
    try testing.expect(cleared);
}

test "sceneChanged drops state about nodes that are gone" {
    var f = Fixture.init();
    defer f.deinit();
    const root = try f.scene.add(null, rc(0, 0, 100, 100), .{});
    _ = try f.scene.add(root, rc(0, 0, 100, 100), .{ .focusable = true });
    try f.press(pt(5, 5), 0);
    try testing.expect(f.st.focused != null and f.st.hovered != null);
    f.st.sceneChanged(1);
    try testing.expect(f.st.focused == null and f.st.hovered == null and f.st.pressed == null and f.st.last_press == null);
}

test "any events on any scene: no panic (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("hit fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..100) |_| {
        var f = Fixture.init();
        defer f.deinit();
        var ids: [12]Id = undefined;
        ids[0] = try f.scene.add(null, rc(0, 0, 200, 200), .{});
        for (1..ids.len) |i| {
            const flags: Flags = .{ .clickable = rnd.boolean(), .scrollable = rnd.boolean(), .focusable = rnd.boolean(), .clip = rnd.boolean(), .block = rnd.uintLessThan(u8, 8) == 0 };
            ids[i] = try f.scene.add(ids[rnd.uintLessThan(usize, i)], rc(rnd.float(f32) * 100 - 20, rnd.float(f32) * 100 - 20, rnd.float(f32) * 150, rnd.float(f32) * 150), flags);
        }
        var t: u64 = 0;
        for (0..60) |_| {
            t += rnd.uintLessThan(u64, 300);
            const p: ?Point = if (rnd.uintLessThan(u8, 10) == 0) null else pt(rnd.float(f32) * 240 - 20, rnd.float(f32) * 240 - 20);
            const pos = p orelse pt(0, 0);
            const e: gris.Event = switch (rnd.uintLessThan(u8, 6)) {
                0 => .{ .button = .{ .button = .left, .pressed = true, .pos = pos, .mods = .{} } },
                1 => .{ .button = .{ .button = .left, .pressed = false, .pos = pos, .mods = .{} } },
                2 => .{ .scroll = .{ .delta = pt(0, 1), .mods = .{} } },
                3 => .{ .text = 'a' },
                4 => .{ .focus = rnd.boolean() },
                else => .{ .key = .{ .key = .tab, .mods = .{}, .action = .press } },
            };
            try f.send(e, p, t);
            if (rnd.uintLessThan(u8, 8) == 0) try f.st.focusNext(testing.allocator, &f.scene, rnd.boolean(), &f.out);
            f.out.clearRetainingCapacity();
        }
    }
}

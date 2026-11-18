//! Flexbox layout over a tree of nodes. A pure function of the tree: no window, no GPU, no fonts (text is measured
//! through a callback the caller sets on a leaf).
//!
//! EXPERIMENTAL (see docs/ui-design.md).
//!
//! ## Semantics (CSS flexbox, `box-sizing: border-box`, logical pixels, y down)
//!
//! - `rect(id)` is the border box relative to the parent's border-box origin. `absolute(id)` is relative to the root's
//!   origin (the sum along the path).
//! - The root's `.auto` width/height is the `available` size passed to `compute`; an explicit size is used as is.
//! - Children are placed inside the parent's content box (border box minus border and padding).
//! - Main axis: each in-flow child starts from its flex basis (`basis`, else `width`/`height` on that axis, else its
//!   content size), then free space is distributed by `grow` (if positive) or negative free space by `shrink` scaled by
//!   the basis (if negative), honouring `min_*`/`max_*` by freezing violators and redistributing, as in CSS.
//! - Content size of a leaf is `measure(null)` for max-content width, `measure(w)` for its height at width `w`.
//!   Of a container: along its main axis the sum of its children's outer sizes plus gaps; across, the largest;
//!   plus padding and border. A leaf without a measure has content size 0.
//! - Cross axis: `align_items` (or the child's `align_self`); `.stretch` only applies to children whose cross size is
//!   `.auto`. A line of a single-line container has the container's inner cross size when that is definite.
//! - `wrap`: children fill a line until the next one would not fit (its outer basis plus gap), then start a new line.
//!   A child larger than the line sits alone on one. Lines are packed from the start; there is no `align-content`.
//! - `justify` distributes free space on each line after growing (so it only matters when nothing grew).
//! - `.frac` lengths resolve against the parent's content box on that axis; they are `.auto` when the parent's size on
//!   that axis is itself content-sized (indefinite).
//! - `position = .absolute` children are out of the flow. Against the parent's padding box: `left`+`right` set and
//!   width `.auto` gives width = box - left - right; `right` without `left` anchors to the right edge; same for
//!   `bottom`. With nothing set the child is at the padding-box origin. Size otherwise from `width`/`height` or content.
//! - `display = .none` nodes (and their subtrees) get a zero rect and take no space.
//!
//! Not implemented (on purpose, for now): auto margins, `align-content`, `order`, reverse directions, baseline
//! alignment, aspect ratio, grid. Any input must produce finite results and never panic: NaN or negative sizes are
//! treated as 0, and no size is ever negative.
const std = @import("std");
const gris = @import("gris");
const style_mod = @import("style.zig");

pub const Rect = gris.Rect;
pub const Style = style_mod.Style;

pub const NodeId = enum(u32) { _ };

pub const Size = struct { w: f32 = 0, h: f32 = 0 };

/// Measures a leaf. `max_width` null asks for the max-content size (one line); a number asks for the size when
/// the content may be at most that wide (wrapped text). `ctx` is whatever the caller registered.
pub const MeasureFn = *const fn (ctx: ?*anyopaque, max_width: ?f32) Size;

const Node = struct {
    style: Style,
    parent: ?NodeId = null,
    first_child: ?NodeId = null,
    last_child: ?NodeId = null,
    next: ?NodeId = null,
    measure: ?MeasureFn = null,
    measure_ctx: ?*anyopaque = null,
    /// Border box relative to the parent. Written by `compute`.
    rect: Rect = .{},
    /// Extent of the content (see `contentSize`). Written by `compute`.
    content: Size = .{},
};

pub const Tree = struct {
    gpa: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,

    pub fn init(gpa: std.mem.Allocator) Tree {
        return .{ .gpa = gpa };
    }

    pub fn deinit(t: *Tree) void {
        t.nodes.deinit(t.gpa);
    }

    /// Forgets every node and keeps the memory, for rebuilding the tree each frame.
    pub fn clear(t: *Tree) void {
        t.nodes.clearRetainingCapacity();
    }

    /// Adds a node as the last child of `parent`, or as a new root when null.
    pub fn add(t: *Tree, parent: ?NodeId, style: Style) !NodeId {
        const id: NodeId = @fromBackingInt(@intCast(t.nodes.items.len));
        try t.nodes.append(t.gpa, .{ .style = style, .parent = parent });
        if (parent) |p| {
            const pn = &t.nodes.items[@backingInt(p)];
            if (pn.last_child) |last| t.nodes.items[@backingInt(last)].next = id else pn.first_child = id;
            pn.last_child = id;
        }
        return id;
    }

    /// Makes `id` a leaf whose content size comes from `f`.
    pub fn setMeasure(t: *Tree, id: NodeId, ctx: ?*anyopaque, f: MeasureFn) void {
        const n = &t.nodes.items[@backingInt(id)];
        n.measure = f;
        n.measure_ctx = ctx;
    }

    pub fn setStyle(t: *Tree, id: NodeId, style: Style) void {
        t.nodes.items[@backingInt(id)].style = style;
    }

    /// Lays out the tree under `root` in `available` (the root's `.auto` size). Allocation is only for scratch.
    pub fn compute(t: *Tree, root: NodeId, available: Size) !void {
        _ = t;
        _ = root;
        _ = available;
        @panic("TODO");
    }

    /// Border box relative to the parent. Valid after `compute`.
    pub fn rect(t: *const Tree, id: NodeId) Rect {
        return t.nodes.items[@backingInt(id)].rect;
    }

    /// Border box relative to the origin of the root. Valid after `compute`.
    pub fn absolute(t: *const Tree, id: NodeId) Rect {
        var out = t.rect(id);
        var p = t.nodes.items[@backingInt(id)].parent;
        while (p) |pid| : (p = t.nodes.items[@backingInt(pid)].parent) {
            const pr = t.rect(pid);
            out.x += pr.x;
            out.y += pr.y;
        }
        return out;
    }

    /// How big the content of `id` is, in its own coordinates from its border-box origin: the far edge of the
    /// farthest in-flow child's outer box (margin included) plus the node's padding and border on that side. For a
    /// node whose children fit it is not less than the node's own size... except it is never clamped up: a node
    /// 100 wide with a 40 wide child and no padding has a content width of 40. A scroll view compares it to `rect`.
    pub fn contentSize(t: *const Tree, id: NodeId) Size {
        return t.nodes.items[@backingInt(id)].content;
    }
};

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification. A test here is wrong only if the semantics above say so; fix the code, not the test.

const testing = std.testing;
const eps = 0.01;

fn expectRect(want: Rect, got: Rect) !void {
    try testing.expectApproxEqAbs(want.x, got.x, eps);
    try testing.expectApproxEqAbs(want.y, got.y, eps);
    try testing.expectApproxEqAbs(want.w, got.w, eps);
    try testing.expectApproxEqAbs(want.h, got.h, eps);
}

fn r(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn fixed(w: f32, h: f32) Style {
    return .{ .width = .{ .px = w }, .height = .{ .px = h } };
}

/// A text leaf of `chars` characters, each 10 wide and 20 tall, wrapping at whole characters.
const FakeText = struct {
    chars: u32,

    fn measure(ctx: ?*anyopaque, max_width: ?f32) Size {
        const self: *const FakeText = @ptrCast(@alignCast(ctx.?));
        const n: f32 = @floatFromInt(self.chars);
        const per_line: f32 = if (max_width) |m| @max(1, @floor(m / 10)) else n;
        const lines = @ceil(n / per_line);
        return .{ .w = @min(n, per_line) * 10, .h = lines * 20 };
    }
};

fn textLeaf(t: *Tree, parent: NodeId, ft: *FakeText, style: Style) !NodeId {
    const id = try t.add(parent, style);
    t.setMeasure(id, ft, FakeText.measure);
    return id;
}

test "the root's auto size is the available size" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{});
    try t.compute(root, .{ .w = 800, .h = 600 });
    try expectRect(r(0, 0, 800, 600), t.rect(root));
}

test "an explicit root size is used as is" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, fixed(100, 50));
    try t.compute(root, .{ .w = 800, .h = 600 });
    try expectRect(r(0, 0, 100, 50), t.rect(root));
}

test "row: children follow each other on the main axis" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .align_items = .start });
    const a = try t.add(root, fixed(100, 50));
    const b = try t.add(root, fixed(60, 30));
    try t.compute(root, .{ .w = 400, .h = 200 });
    try expectRect(r(0, 0, 100, 50), t.rect(a));
    try expectRect(r(100, 0, 60, 30), t.rect(b));
}

test "row: stretch fills the cross axis only for an auto cross size" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, fixed(400, 100));
    const a = try t.add(root, .{ .width = .{ .px = 100 } });
    const b = try t.add(root, fixed(50, 30));
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 100), t.rect(a));
    try expectRect(r(100, 0, 50, 30), t.rect(b));
}

test "row: align_items center and end, and align_self wins" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 100 }, .align_items = .center });
    const a = try t.add(root, fixed(50, 40));
    var end_style = fixed(50, 40);
    end_style.align_self = .end;
    const b = try t.add(root, end_style);
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 30, 50, 40), t.rect(a));
    try expectRect(r(50, 60, 50, 40), t.rect(b));
}

test "column: children stack, auto width stretches" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .direction = .column, .width = .{ .px = 200 }, .height = .{ .px = 300 } });
    const a = try t.add(root, .{ .height = .{ .px = 50 } });
    const b = try t.add(root, .{ .height = .{ .px = 50 } });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 200, 50), t.rect(a));
    try expectRect(r(0, 50, 200, 50), t.rect(b));
}

test "gap_x separates items on the main axis" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 100 }, .gap_x = 10, .align_items = .start });
    const a = try t.add(root, fixed(50, 10));
    const b = try t.add(root, fixed(50, 10));
    const c = try t.add(root, fixed(50, 10));
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 50, 10), t.rect(a));
    try expectRect(r(60, 0, 50, 10), t.rect(b));
    try expectRect(r(120, 0, 50, 10), t.rect(c));
}

test "padding and border shrink the content box; width includes them" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 100 }, .padding = .all(10), .border = .all(2) });
    const a = try t.add(root, .{ .width = .{ .px = 50 } });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 400, 100), t.rect(root));
    try expectRect(r(12, 12, 50, 76), t.rect(a));
}

test "margins take space around an item" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 100 }, .align_items = .start });
    var sa = fixed(50, 20);
    sa.margin = .{ .left = 5, .right = 7, .top = 3 };
    const a = try t.add(root, sa);
    const b = try t.add(root, fixed(50, 20));
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(5, 3, 50, 20), t.rect(a));
    try expectRect(r(62, 0, 50, 20), t.rect(b));
}

test "grow shares free space in proportion" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 300 }, .height = .{ .px = 100 } });
    var sa = fixed(50, 10);
    sa.grow = 1;
    var sb = fixed(100, 10);
    sb.grow = 2;
    const a = try t.add(root, sa);
    const b = try t.add(root, sb);
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 10), t.rect(a));
    try expectRect(r(100, 0, 200, 10), t.rect(b));
}

test "grow from a zero basis splits equally" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 300 }, .height = .{ .px = 100 } });
    const a = try t.add(root, .{ .grow = 1, .basis = .{ .px = 0 } });
    const b = try t.add(root, .{ .grow = 1, .basis = .{ .px = 0 } });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 150, 100), t.rect(a));
    try expectRect(r(150, 0, 150, 100), t.rect(b));
}

test "a grow item stops at max_width and the others take the rest" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 300 }, .height = .{ .px = 100 } });
    const a = try t.add(root, .{ .grow = 1, .max_width = 80 });
    const b = try t.add(root, .{ .grow = 1 });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 80, 100), t.rect(a));
    try expectRect(r(80, 0, 220, 100), t.rect(b));
}

test "shrink takes the overflow in proportion to the basis" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 200 }, .height = .{ .px = 100 } });
    const a = try t.add(root, fixed(150, 10));
    const b = try t.add(root, fixed(150, 10));
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 10), t.rect(a));
    try expectRect(r(100, 0, 100, 10), t.rect(b));
}

test "shrink respects min_width and the other item takes the rest" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 200 }, .height = .{ .px = 100 } });
    var sa = fixed(150, 10);
    sa.min_width = 140;
    const a = try t.add(root, sa);
    const b = try t.add(root, fixed(150, 10));
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 140, 10), t.rect(a));
    try expectRect(r(140, 0, 60, 10), t.rect(b));
}

test "shrink 0 lets items overflow" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 100 } });
    var s = fixed(80, 10);
    s.shrink = 0;
    const a = try t.add(root, s);
    const b = try t.add(root, s);
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 80, 10), t.rect(a));
    try expectRect(r(80, 0, 80, 10), t.rect(b));
}

test "justify distributes the free space" {
    const Case = struct { j: style_mod.Justify, xa: f32, xb: f32 };
    const cases = [_]Case{
        .{ .j = .start, .xa = 0, .xb = 50 },
        .{ .j = .center, .xa = 100, .xb = 150 },
        .{ .j = .end, .xa = 200, .xb = 250 },
        .{ .j = .space_between, .xa = 0, .xb = 250 },
        .{ .j = .space_around, .xa = 50, .xb = 200 },
        .{ .j = .space_evenly, .xa = 200.0 / 3.0, .xb = 50 + 400.0 / 3.0 },
    };
    for (cases) |c| {
        var t = Tree.init(testing.allocator);
        defer t.deinit();
        const root = try t.add(null, .{ .width = .{ .px = 300 }, .height = .{ .px = 100 }, .justify = c.j, .align_items = .start });
        const a = try t.add(root, fixed(50, 10));
        const b = try t.add(root, fixed(50, 10));
        try t.compute(root, .{ .w = 999, .h = 999 });
        try testing.expectApproxEqAbs(c.xa, t.rect(a).x, eps);
        try testing.expectApproxEqAbs(c.xb, t.rect(b).x, eps);
    }
}

test "wrap starts a new line when the next item does not fit" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 200 }, .wrap = true, .gap_x = 10, .gap_y = 5, .align_items = .start });
    var s = fixed(40, 30);
    s.shrink = 0;
    const a = try t.add(root, s);
    const b = try t.add(root, s);
    const c = try t.add(root, s);
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 40, 30), t.rect(a));
    try expectRect(r(50, 0, 40, 30), t.rect(b));
    try expectRect(r(0, 35, 40, 30), t.rect(c));
}

test "fractions resolve against the parent's content box" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 200 }, .align_items = .start });
    const a = try t.add(root, .{ .width = .{ .frac = 0.5 }, .height = .{ .frac = 0.25 } });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 200, 50), t.rect(a));
}

test "column: a grow item takes the remaining height" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .direction = .column, .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    const a = try t.add(root, .{ .height = .{ .px = 50 } });
    const b = try t.add(root, .{ .grow = 1 });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 50), t.rect(a));
    try expectRect(r(0, 50, 100, 250), t.rect(b));
}

test "absolute children are out of the flow and sit in the padding box" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .width = .{ .px = 400 }, .height = .{ .px = 300 }, .padding = .all(10), .align_items = .start });
    const flow = try t.add(root, fixed(20, 20));
    var sa = fixed(50, 60);
    sa.position = .absolute;
    sa.inset = .{ .left = 20, .top = 30 };
    const a = try t.add(root, sa);
    var sb = fixed(40, 40);
    sb.position = .absolute;
    sb.inset = .{ .right = 5, .bottom = 5 };
    const b = try t.add(root, sb);
    var sc: Style = .{ .position = .absolute, .inset = .{ .left = 10, .right = 10, .top = 0 }, .height = .{ .px = 8 } };
    sc.width = .auto;
    const c = try t.add(root, sc);
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(10, 10, 20, 20), t.rect(flow));
    try expectRect(r(20, 30, 50, 60), t.rect(a));
    try expectRect(r(355, 255, 40, 40), t.rect(b));
    try expectRect(r(10, 0, 380, 8), t.rect(c));
}

test "display none takes no space and has a zero rect" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .align_items = .start });
    var hidden = fixed(100, 100);
    hidden.display = .none;
    const h = try t.add(root, hidden);
    const a = try t.add(root, fixed(30, 30));
    try t.compute(root, .{ .w = 400, .h = 200 });
    try expectRect(r(0, 0, 0, 0), t.rect(h));
    try expectRect(r(0, 0, 30, 30), t.rect(a));
}

test "an auto container hugs its children" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .align_items = .start });
    const box = try t.add(root, .{ .padding = .all(5), .gap_x = 4, .align_items = .start });
    const a = try t.add(box, fixed(30, 20));
    const b = try t.add(box, fixed(30, 20));
    try t.compute(root, .{ .w = 500, .h = 500 });
    try expectRect(r(0, 0, 74, 30), t.rect(box));
    try expectRect(r(5, 5, 30, 20), t.rect(a));
    try expectRect(r(39, 5, 30, 20), t.rect(b));
}

test "a measured leaf has its content size" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var ft: FakeText = .{ .chars = 5 };
    const root = try t.add(null, .{ .width = .{ .px = 300 }, .height = .{ .px = 100 }, .align_items = .start });
    const a = try textLeaf(&t, root, &ft, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 50, 20), t.rect(a));
}

test "wrapping text: the height follows the width it is given" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var ft: FakeText = .{ .chars = 25 };
    const root = try t.add(null, .{ .direction = .column, .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    const a = try textLeaf(&t, root, &ft, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 60), t.rect(a));
}

test "min and max clamp an explicit size" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .align_items = .start });
    var sa = fixed(500, 10);
    sa.max_width = 300;
    sa.shrink = 0;
    var sb = fixed(5, 10);
    sb.min_width = 40;
    sb.shrink = 0;
    const a = try t.add(root, sa);
    const b = try t.add(root, sb);
    try t.compute(root, .{ .w = 999, .h = 100 });
    try testing.expectApproxEqAbs(@as(f32, 300), t.rect(a).w, eps);
    try testing.expectApproxEqAbs(@as(f32, 40), t.rect(b).w, eps);
}

test "absolute() adds up the parents" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .padding = .all(10), .align_items = .start });
    const mid = try t.add(root, .{ .padding = .all(5), .align_items = .start });
    const leaf = try t.add(mid, fixed(10, 10));
    try t.compute(root, .{ .w = 200, .h = 200 });
    try expectRect(r(10, 10, 20, 20), t.absolute(mid));
    try expectRect(r(15, 15, 10, 10), t.absolute(leaf));
}

test "contentSize reports what overflows, for scroll views" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const root = try t.add(null, .{ .direction = .column, .width = .{ .px = 100 }, .height = .{ .px = 100 }, .padding = .all(10) });
    var s: Style = .{ .height = .{ .px = 50 }, .shrink = 0 };
    s.shrink = 0;
    for (0..5) |_| _ = try t.add(root, s);
    try t.compute(root, .{ .w = 999, .h = 999 });
    const cs = t.contentSize(root);
    try testing.expectApproxEqAbs(@as(f32, 270), cs.h, eps);
    try testing.expectApproxEqAbs(@as(f32, 100), cs.w, eps);
}

test "clear and rebuild gives the same layout" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    for (0..2) |_| {
        t.clear();
        const root = try t.add(null, .{ .align_items = .start });
        const a = try t.add(root, fixed(30, 30));
        try t.compute(root, .{ .w = 100, .h = 100 });
        try expectRect(r(0, 0, 30, 30), t.rect(a));
    }
}

test "any input: finite, never negative, no panic (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("layout fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..200) |_| {
        var t = Tree.init(testing.allocator);
        defer t.deinit();
        const ft: FakeText = .{ .chars = rnd.uintLessThan(u32, 40) };
        const root = try t.add(null, randomStyle(rnd));
        var ids: [24]NodeId = undefined;
        ids[0] = root;
        for (1..ids.len) |i| {
            const parent = ids[rnd.uintLessThan(usize, i)];
            ids[i] = try t.add(parent, randomStyle(rnd));
            if (rnd.boolean()) t.setMeasure(ids[i], @constCast(&ft), FakeText.measure);
        }
        try t.compute(root, .{ .w = rnd.float(f32) * 1000 - 50, .h = rnd.float(f32) * 1000 - 50 });
        for (ids) |id| {
            const rc = t.rect(id);
            for ([_]f32{ rc.x, rc.y, rc.w, rc.h }) |v| try testing.expect(std.math.isFinite(v));
            try testing.expect(rc.w >= 0 and rc.h >= 0);
        }
    }
}

fn randomLength(rnd: std.Random) style_mod.Length {
    return switch (rnd.uintLessThan(u8, 4)) {
        0 => .auto,
        1 => .{ .px = rnd.float(f32) * 300 - 20 },
        2 => .{ .frac = rnd.float(f32) * 2 },
        else => .{ .px = std.math.floatMax(f32) },
    };
}

fn randomStyle(rnd: std.Random) Style {
    return .{
        .display = if (rnd.uintLessThan(u8, 10) == 0) .none else .flex,
        .position = if (rnd.uintLessThan(u8, 6) == 0) .absolute else .relative,
        .inset = .{ .left = if (rnd.boolean()) rnd.float(f32) * 50 else null, .right = if (rnd.boolean()) rnd.float(f32) * 50 else null },
        .direction = if (rnd.boolean()) .row else .column,
        .wrap = rnd.boolean(),
        .justify = rnd.enumValue(style_mod.Justify),
        .align_items = rnd.enumValue(style_mod.AlignItems),
        .gap_x = rnd.float(f32) * 20,
        .gap_y = rnd.float(f32) * 20,
        .grow = rnd.float(f32) * 3,
        .shrink = rnd.float(f32) * 3,
        .width = randomLength(rnd),
        .height = randomLength(rnd),
        .min_width = if (rnd.boolean()) rnd.float(f32) * 100 else null,
        .max_width = if (rnd.boolean()) rnd.float(f32) * 300 else null,
        .margin = .all(rnd.float(f32) * 10 - 3),
        .padding = .all(rnd.float(f32) * 10),
        .border = .all(rnd.float(f32) * 3),
    };
}

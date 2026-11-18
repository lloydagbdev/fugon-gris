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
//! - Fit-content: an `.auto` width is the content width clamped to the width available in the containing content box
//!   (`min(max-content, available)`), so text wraps at the space it is given instead of overflowing on one line. A
//!   wrapped height is measured at the width the item finally gets, so it matches what the content is drawn at.
//! - Min-content: an `.auto`-width, `.auto`-min row item does not shrink below its min-content width (a leaf's
//!   `measure(ctx, 0).w`, the longest unbreakable run; containers add or take the largest of their children).
//! - Cross axis: `align_items` (or the child's `align_self`); `.stretch` only applies to children whose cross size is
//!   `.auto`. An `.auto` cross width that is not stretched is fit-content; the cross height is the content height at
//!   the item's final width. A line of a single-line container has the container's inner cross size when that is
//!   definite.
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
/// the content may be at most that wide (wrapped text). `max_width` 0 asks for the min-content size: the width of the
/// widest unbreakable run (a word). `ctx` is whatever the caller registered.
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
        var arena = std.heap.ArenaAllocator.init(t.gpa);
        defer arena.deinit();

        const n = nodeAt(t, root);
        if (n.style.display == .none) {
            zeroSubtree(t, root);
            return;
        }

        const avail_w = sane(available.w);
        const avail_h = sane(available.h);
        const wanted_w = resolveLength(n.style.width, avail_w, true) orelse avail_w;
        const wanted_h = resolveLength(n.style.height, avail_h, true) orelse avail_h;
        const w = clampExtent(wanted_w, n.style.min_width, n.style.max_width);
        const h = clampExtent(wanted_h, n.style.min_height, n.style.max_height);
        try layoutNode(t, arena.allocator(), root, w, h, 0, 0);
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
    /// The narrowest the node can be without breaking an unbreakable run (CSS min-content), border box. An explicit
    /// width is its own min-content; a leaf asks its measure for `max_width` 0; a row adds its in-flow children (outer
    /// sizes, plus gaps; the largest when it wraps), a column takes the largest; padding and border are added.
    pub fn minContentWidth(t: *const Tree, id: NodeId) f32 {
        return minContent(t, id);
    }

    pub fn contentSize(t: *const Tree, id: NodeId) Size {
        return t.nodes.items[@backingInt(id)].content;
    }
};

// ---------------------------------------------------------------------------------------------------------------------
// Implementation
//
// Sizing runs twice over some subtrees: once to answer "how big would this be with this width" (`autoWidth`,
// `autoHeightAtWidth`) and once to place everything for real. That keeps the two questions separate: sizes only
// depend on the tree, positions only on the sizes.

/// Upper bound on any resolved size, in logical pixels. Inputs may be `floatMax`; without a bound, adding a few of
/// them overflows f32 to infinity, and the subtractions that follow then turn into NaN.
const max_size: f32 = 1e7;

/// Slack when deciding whether the next item fits on a line. Sums of f32 sizes of very different magnitudes carry
/// rounding error, and an exact comparison would wrap a line for a fraction of a pixel.
const fit_epsilon: f32 = 1e-4;

const Axis = enum { x, y };

/// One in-flow child while its line is solved.
const Item = struct {
    id: NodeId,
    style: Style,
    /// The flex base size: the main-axis border-box size before growing or shrinking.
    basis: f32,
    /// The final main-axis border-box size.
    main: f32,
    min_main: f32,
    max_main: f32,
    margin_main: f32,
    margin_cross: f32,
    frozen: bool = false,
};

/// A half-open range of items on one line.
const Line = struct { start: usize, end: usize };

const Arrangement = struct {
    items: []Item,
    lines: []Line,
};

fn nodeAt(t: *const Tree, id: NodeId) *Node {
    return &t.nodes.items[@backingInt(id)];
}

/// Zero, or the input clamped to `max_size`. NaN, negative and infinite inputs are all safe.
fn sane(v: f32) f32 {
    if (!(v > 0)) return 0; // also NaN
    return @min(v, max_size);
}

/// `sane`, then the CSS min/max clamps. A min above its max wins, as in CSS.
fn clampExtent(v: f32, min: ?f32, max: ?f32) f32 {
    var out = sane(v);
    if (max) |m| out = @min(out, sane(m));
    if (min) |m| out = @max(out, sane(m));
    return out;
}

fn mainAxis(dir: style_mod.Direction) Axis {
    return switch (dir) {
        .row => .x,
        .column => .y,
    };
}

fn otherAxis(a: Axis) Axis {
    return if (a == .x) .y else .x;
}

fn lengthOn(s: Style, a: Axis) style_mod.Length {
    return switch (a) {
        .x => s.width,
        .y => s.height,
    };
}

fn minOn(s: Style, a: Axis) ?f32 {
    return switch (a) {
        .x => s.min_width,
        .y => s.min_height,
    };
}

fn maxOn(s: Style, a: Axis) ?f32 {
    return switch (a) {
        .x => s.max_width,
        .y => s.max_height,
    };
}

fn edgesOn(e: style_mod.Edges, a: Axis) f32 {
    return switch (a) {
        .x => e.horizontal(),
        .y => e.vertical(),
    };
}

fn marginStart(s: Style, a: Axis) f32 {
    return sane(switch (a) {
        .x => s.margin.left,
        .y => s.margin.top,
    });
}

fn marginEnd(s: Style, a: Axis) f32 {
    return sane(switch (a) {
        .x => s.margin.right,
        .y => s.margin.bottom,
    });
}

fn marginOn(s: Style, a: Axis) f32 {
    return marginStart(s, a) + marginEnd(s, a);
}

fn paddingBorderOn(s: Style, a: Axis) f32 {
    return edgesOn(s.padding, a) + edgesOn(s.border, a);
}

/// Gap between items along the main axis (a row's columns, a column's rows).
fn mainGapFor(s: Style, main: Axis) f32 {
    return sane(if (main == .x) s.gap_x else s.gap_y);
}

/// Gap between lines, which runs along the cross axis.
fn crossGapFor(s: Style, main: Axis) f32 {
    return sane(if (main == .x) s.gap_y else s.gap_x);
}

/// A decided length, or null when it must come from the content (`auto`, or a fraction without a definite parent).
fn resolveLength(len: style_mod.Length, parent_extent: f32, definite: bool) ?f32 {
    switch (len) {
        .auto => return null,
        .px => |v| return sane(v),
        .frac => |f| return if (definite) sane(sane(f) * sane(parent_extent)) else null,
    }
}

fn isInFlow(s: Style) bool {
    return s.display != .none and s.position != .absolute;
}

fn hasInFlowChild(t: *const Tree, id: NodeId) bool {
    const n = nodeAt(t, id);
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) {
        if (isInFlow(nodeAt(t, cid).style)) return true;
    }
    return false;
}

fn zeroSubtree(t: *Tree, id: NodeId) void {
    const n = nodeAt(t, id);
    n.rect = .{};
    n.content = .{};
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) zeroSubtree(t, cid);
}

fn minContent(t: *const Tree, id: NodeId) f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.width, 0, false)) |w| return clampExtent(w, n.style.min_width, n.style.max_width);
    const pad = paddingBorderOn(n.style, .x);
    if (!hasInFlowChild(t, id)) {
        var content: f32 = 0;
        if (n.measure) |measure| content = sane(measure(n.measure_ctx, 0).w);
        return clampExtent(content + pad, n.style.min_width, n.style.max_width);
    }
    const row_sum = n.style.direction == .row and !n.style.wrap;
    var content: f32 = 0;
    var first = true;
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) {
        const cs = nodeAt(t, cid).style;
        if (!isInFlow(cs)) continue;
        const outer = minContent(t, cid) + marginOn(cs, .x);
        if (row_sum) {
            if (!first) content += mainGapFor(n.style, .x);
            content += outer;
        } else content = @max(content, outer);
        first = false;
    }
    return clampExtent(content + pad, n.style.min_width, n.style.max_width);
}

/// The border-box width the node wants when its width is `auto`: its content, measured without a width limit.
fn autoWidth(t: *const Tree, id: NodeId) std.mem.Allocator.Error!f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.width, 0, false)) |w| return clampExtent(w, n.style.min_width, n.style.max_width);

    const pad = paddingBorderOn(n.style, .x);
    if (!hasInFlowChild(t, id)) {
        var content: f32 = 0;
        if (n.measure) |measure| content = sane(measure(n.measure_ctx, null).w);
        return clampExtent(content + pad, n.style.min_width, n.style.max_width);
    }

    var content: f32 = 0;
    if (n.style.direction == .row) {
        // Max-content: one line, so the outer bases of all children plus the gaps between them.
        var first = true;
        var child = n.first_child;
        while (child) |cid| : (child = nodeAt(t, cid).next) {
            const cs = nodeAt(t, cid).style;
            if (!isInFlow(cs)) continue;
            if (!first) content += mainGapFor(n.style, .x);
            content += try baseWidth(t, cid) + marginOn(cs, .x);
            first = false;
        }
    } else {
        var child = n.first_child;
        while (child) |cid| : (child = nodeAt(t, cid).next) {
            const cs = nodeAt(t, cid).style;
            if (!isInFlow(cs)) continue;
            content = @max(content, try hypotheticalWidth(t, cid) + marginOn(cs, .x));
        }
    }
    return clampExtent(content + pad, n.style.min_width, n.style.max_width);
}

/// The border-box width of an `.auto` width that is not stretched: fit-content, the content width clamped to
/// `avail` (the containing content box's width), so a wrapped item takes the space it is given. `avail` null asks
/// for max-content.
fn fitWidth(t: *const Tree, id: NodeId, avail: ?f32) std.mem.Allocator.Error!f32 {
    const w = try autoWidth(t, id);
    const a = avail orelse return w;
    const n = nodeAt(t, id);
    return clampExtent(@min(w, sane(a)), n.style.min_width, n.style.max_width);
}

/// Flex base width from a decided width/basis, else from the content.
fn baseWidth(t: *const Tree, id: NodeId) std.mem.Allocator.Error!f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.basis, 0, false)) |v| return clampExtent(v, n.style.min_width, n.style.max_width);
    if (resolveLength(n.style.width, 0, false)) |v| return clampExtent(v, n.style.min_width, n.style.max_width);
    return autoWidth(t, id);
}

/// A child's width when it is not the main axis: only a decided width wins over the content.
fn hypotheticalWidth(t: *const Tree, id: NodeId) std.mem.Allocator.Error!f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.width, 0, false)) |v| return clampExtent(v, n.style.min_width, n.style.max_width);
    return autoWidth(t, id);
}

/// The border-box height the node wants at `outer_w`, with its height `auto`. Text wraps at that width; row
/// containers stack their lines, column containers stack their children.
fn autoHeightAtWidth(scratch: std.mem.Allocator, t: *const Tree, id: NodeId, outer_w: f32) std.mem.Allocator.Error!f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.height, 0, false)) |h| return clampExtent(h, n.style.min_height, n.style.max_height);

    const pad = paddingBorderOn(n.style, .y);
    const content_w = sane(outer_w - paddingBorderOn(n.style, .x));
    if (!hasInFlowChild(t, id)) {
        var content: f32 = 0;
        if (n.measure) |measure| content = sane(measure(n.measure_ctx, content_w).h);
        return clampExtent(content + pad, n.style.min_height, n.style.max_height);
    }

    if (n.style.direction == .row) {
        const arr = try arrange(scratch, t, id, content_w, null);
        var content: f32 = 0;
        var first = true;
        for (arr.lines) |line| {
            if (!first) content += crossGapFor(n.style, .x);
            content += try lineCrossSize(scratch, t, n, arr.items[line.start..line.end], .x, null);
            first = false;
        }
        return clampExtent(content + pad, n.style.min_height, n.style.max_height);
    }

    // Column: with no definite height there is nothing to wrap against, so one vertical stack of bases.
    const arr = try arrange(scratch, t, id, content_w, null);
    var content: f32 = 0;
    var first = true;
    for (arr.items) |it| {
        if (!first) content += mainGapFor(n.style, .y);
        content += it.main + it.margin_main;
        first = false;
    }
    return clampExtent(content + pad, n.style.min_height, n.style.max_height);
}

/// The cross-axis border-box size of a child, given its final main-axis size, when its cross length is `auto`.
/// `cross_avail` is the containing content box on the cross axis, which a cross `.auto` width is clamped to.
fn crossAuto(
    scratch: std.mem.Allocator,
    t: *const Tree,
    id: NodeId,
    main_size: f32,
    main_ax: Axis,
    cross_avail: ?f32,
) std.mem.Allocator.Error!f32 {
    return if (main_ax == .x)
        autoHeightAtWidth(scratch, t, id, main_size)
    else
        fitWidth(t, id, cross_avail);
}

/// The cross-axis extent of one line. A single-line container (`wrap == false`) with a definite cross content
/// size gives its line that size; otherwise a line is as tall (or wide) as its biggest item. `content_cross` is
/// null while a container's own cross size is being measured from the content.
fn lineCrossSize(
    scratch: std.mem.Allocator,
    t: *const Tree,
    node: *const Node,
    items: []const Item,
    main_ax: Axis,
    content_cross: ?f32,
) std.mem.Allocator.Error!f32 {
    if (!node.style.wrap and content_cross != null) return content_cross.?;

    const cross_ax = otherAxis(main_ax);
    var out: f32 = 0;
    for (items) |it| {
        const c = nodeAt(t, it.id);
        const decided = if (content_cross) |extent|
            resolveLength(lengthOn(c.style, cross_ax), extent, true)
        else
            resolveLength(lengthOn(c.style, cross_ax), 0, false);
        const cross_size = if (decided) |v|
            clampExtent(v, minOn(c.style, cross_ax), maxOn(c.style, cross_ax))
        else
            try crossAuto(scratch, t, it.id, it.main, main_ax, content_cross);
        out = @max(out, cross_size + it.margin_cross);
    }
    return out;
}

/// The flex base size on `main_ax`: `basis`, then the size on that axis, then the content. The content width of a
/// row item is fit-content, clamped to `parent_extent`. `cross_hint` is the border-box size the child's cross axis
/// will get, which a column's content height needs to wrap text correctly; `cross_avail` is the containing content
/// box across, the width a column's child is clamped to when nothing decides its width before its height.
fn flexBasis(
    scratch: std.mem.Allocator,
    t: *const Tree,
    id: NodeId,
    main_ax: Axis,
    parent_extent: f32,
    definite: bool,
    cross_hint: ?f32,
    cross_avail: ?f32,
) std.mem.Allocator.Error!f32 {
    const n = nodeAt(t, id);
    if (resolveLength(n.style.basis, parent_extent, definite)) |v| {
        return clampExtent(v, minOn(n.style, main_ax), maxOn(n.style, main_ax));
    }
    if (resolveLength(lengthOn(n.style, main_ax), parent_extent, definite)) |v| {
        return clampExtent(v, minOn(n.style, main_ax), maxOn(n.style, main_ax));
    }
    const content = switch (main_ax) {
        .x => try fitWidth(t, id, parent_extent),
        .y => try autoHeightAtWidth(scratch, t, id, cross_hint orelse try fitWidth(t, id, cross_avail)),
    };
    return clampExtent(content, minOn(n.style, main_ax), maxOn(n.style, main_ax));
}

/// The cross size a child will get from `.stretch` or an explicit length, when that is already decided before the
/// flex main sizes are solved. Null when it has to be measured from the content.
fn crossHint(child: Style, parent: Style, cross_extent: ?f32) ?f32 {
    const main_ax = mainAxis(parent.direction);
    const cross_ax = otherAxis(main_ax);
    const extent = cross_extent orelse return null;
    if (resolveLength(lengthOn(child, cross_ax), extent, true)) |v| {
        return clampExtent(v, minOn(child, cross_ax), maxOn(child, cross_ax));
    }
    const alignment = child.align_self orelse parent.align_items;
    if (alignment == .stretch and !parent.wrap) {
        return clampExtent(sane(extent - marginOn(child, cross_ax)), minOn(child, cross_ax), maxOn(child, cross_ax));
    }
    return null;
}

fn scaledShrink(it: Item) f32 {
    return sane(sane(it.style.shrink) * it.basis);
}

/// Distributes positive free space by `grow`, freezing items that hit a min or max as in CSS.
fn growItems(items: []Item, free: f32) void {
    var remaining = free;
    for (items) |*it| it.frozen = !(sane(it.style.grow) > 0);

    var pass: usize = 0;
    while (pass <= items.len) : (pass += 1) {
        var sum_grow: f32 = 0;
        for (items) |it| {
            if (!it.frozen) sum_grow += sane(it.style.grow);
        }
        if (!(sum_grow > 0)) break;
        const per = remaining / sum_grow;
        var violated = false;
        for (items) |*it| {
            if (it.frozen) continue;
            const target = sane(it.main + per * sane(it.style.grow));
            const clamped = clampExtent(target, it.min_main, it.max_main);
            if (clamped != target) {
                remaining -= clamped - it.main;
                it.main = clamped;
                it.frozen = true;
                violated = true;
            }
        }
        if (!violated) {
            for (items) |*it| {
                if (it.frozen) continue;
                it.main = clampExtent(it.main + per * sane(it.style.grow), it.min_main, it.max_main);
            }
            break;
        }
    }
}

/// Distributes overflow by `shrink * basis`, freezing items that hit a min or max as in CSS.
fn shrinkItems(items: []Item, overflow: f32) void {
    var remaining = overflow;
    for (items) |*it| it.frozen = !(scaledShrink(it.*) > 0);

    var pass: usize = 0;
    while (pass <= items.len) : (pass += 1) {
        var sum_scaled: f32 = 0;
        for (items) |it| {
            if (!it.frozen) sum_scaled += scaledShrink(it);
        }
        if (!(sum_scaled > 0)) break;
        const per = remaining / sum_scaled;
        var violated = false;
        for (items) |*it| {
            if (it.frozen) continue;
            const target = sane(it.main - per * scaledShrink(it.*));
            const clamped = clampExtent(target, it.min_main, it.max_main);
            if (clamped != target) {
                remaining -= it.main - clamped;
                it.main = clamped;
                it.frozen = true;
                violated = true;
            }
        }
        if (!violated) {
            for (items) |*it| {
                if (it.frozen) continue;
                it.main = clampExtent(it.main - per * scaledShrink(it.*), it.min_main, it.max_main);
            }
            break;
        }
    }
}

fn distribute(items: []Item, content_main: f32, gap: f32) void {
    var used: f32 = 0;
    for (items, 0..) |it, i| {
        used += it.basis + it.margin_main;
        if (i > 0) used += gap;
    }
    const free = content_main - used;
    if (free > 0) growItems(items, free) else if (free < 0) shrinkItems(items, -free);
    for (items) |*it| it.main = clampExtent(it.main, it.min_main, it.max_main);
}

/// The automatic minimum width of a row item (CSS's content-based minimum): an `.auto` width whose content fits
/// the space the parent gives it (`avail`) does not shrink below its min-content (the longest unbreakable run).
/// 0 for a decided width/basis, for heights, and for content wider than the space (those shrink as usual).
fn autoMinMain(t: *const Tree, id: NodeId, main_ax: Axis, avail: f32) std.mem.Allocator.Error!f32 {
    if (main_ax != .x) return 0;
    const n = nodeAt(t, id);
    if (resolveLength(n.style.basis, avail, true) != null) return 0;
    if (resolveLength(n.style.width, avail, true) != null) return 0;
    const content = try autoWidth(t, id);
    const floor = minContent(t, id);
    const max = maxOn(n.style, .x) orelse max_size;
    return @min(@min(floor, content), sane(max));
}

/// Solves the main axis: bases, line breaks, then grow/shrink per line. When `content_h` is null a column's main
/// axis is content-sized, so there is no free space to distribute and nothing to wrap against.
fn arrange(
    scratch: std.mem.Allocator,
    t: *const Tree,
    id: NodeId,
    content_w: f32,
    content_h: ?f32,
) std.mem.Allocator.Error!Arrangement {
    const n = nodeAt(t, id);
    const main_ax = mainAxis(n.style.direction);
    const cross_ax = otherAxis(main_ax);
    const content_main = if (main_ax == .x) content_w else (content_h orelse 0);
    const main_definite = main_ax == .x or content_h != null;
    const cross_extent: ?f32 = if (cross_ax == .x) content_w else content_h;

    var items: std.ArrayList(Item) = .empty;
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) {
        const cs = nodeAt(t, cid).style;
        if (!isInFlow(cs)) continue;
        const hint = crossHint(cs, n.style, cross_extent);
        const basis = try flexBasis(scratch, t, cid, main_ax, content_main, main_definite, hint, cross_extent);
        try items.append(scratch, .{
            .id = cid,
            .style = cs,
            .basis = basis,
            .main = basis,
            .min_main = if (minOn(cs, main_ax)) |v| sane(v) else try autoMinMain(t, cid, main_ax, content_main),
            .max_main = if (maxOn(cs, main_ax)) |v| sane(v) else max_size,
            .margin_main = marginOn(cs, main_ax),
            .margin_cross = marginOn(cs, cross_ax),
        });
    }

    var lines: std.ArrayList(Line) = .empty;
    if (items.items.len == 0 or !main_definite) {
        if (items.items.len > 0) try lines.append(scratch, .{ .start = 0, .end = items.items.len });
    } else if (!n.style.wrap) {
        try lines.append(scratch, .{ .start = 0, .end = items.items.len });
    } else {
        const gap = mainGapFor(n.style, main_ax);
        var start: usize = 0;
        var used: f32 = 0;
        for (items.items, 0..) |it, i| {
            const outer = it.basis + it.margin_main;
            if (i == start) {
                used = outer;
                continue;
            }
            const needed = used + gap + outer;
            if (needed > content_main + fit_epsilon) {
                try lines.append(scratch, .{ .start = start, .end = i });
                start = i;
                used = outer;
            } else {
                used = needed;
            }
        }
        if (start < items.items.len) try lines.append(scratch, .{ .start = start, .end = items.items.len });
    }

    if (main_definite) {
        for (lines.items) |line| {
            distribute(items.items[line.start..line.end], content_main, mainGapFor(n.style, main_ax));
        }
    }
    return .{ .items = items.items, .lines = lines.items };
}

/// The space the items on one line take, margins and gaps included.
fn usedMain(items: []const Item, gap: f32) f32 {
    var used: f32 = 0;
    for (items, 0..) |it, i| {
        if (i > 0) used += gap;
        used += it.main + it.margin_main;
    }
    return used;
}

const Justify = struct { offset: f32, spacing: f32 };

/// The start offset and the between-item spacing `justify` asks for given the free space on a line. Packed at
/// the start when there is none.
fn justifyFor(kind: style_mod.Justify, free: f32, count: usize, gap: f32) Justify {
    var out = Justify{ .offset = 0, .spacing = gap };
    if (!(free > 0) or count == 0) return out;
    switch (kind) {
        .start => {},
        .center => out.offset = free / 2,
        .end => out.offset = free,
        .space_between => if (count > 1) {
            out.spacing = gap + free / @as(f32, @floatFromInt(count - 1));
        },
        .space_around => {
            const n: f32 = @floatFromInt(count);
            out.spacing = gap + free / n;
            out.offset = free / (2 * n);
        },
        .space_evenly => {
            const n: f32 = @floatFromInt(count + 1);
            out.spacing = gap + free / n;
            out.offset = free / n;
        },
    }
    return out;
}

/// Lays out the children of `id` inside its content box, then its absolutely positioned children against its
/// padding box.
fn layoutChildren(
    t: *Tree,
    scratch: std.mem.Allocator,
    id: NodeId,
    content_w: f32,
    content_h: f32,
) std.mem.Allocator.Error!void {
    const n = nodeAt(t, id);
    const arr = try arrange(scratch, t, id, content_w, content_h);
    const main_ax = mainAxis(n.style.direction);
    const cross_ax = otherAxis(main_ax);
    const content_main = if (main_ax == .x) content_w else content_h;
    const content_cross = if (cross_ax == .x) content_w else content_h;
    const main_gap = mainGapFor(n.style, main_ax);
    const cross_gap = crossGapFor(n.style, main_ax);
    const origin_x = sane(n.style.border.left) + sane(n.style.padding.left);
    const origin_y = sane(n.style.border.top) + sane(n.style.padding.top);

    var line_offset: f32 = 0;
    for (arr.lines, 0..) |line, line_index| {
        const line_items = arr.items[line.start..line.end];
        if (line_index > 0) line_offset += cross_gap;

        const line_cross = try lineCrossSize(scratch, t, n, line_items, main_ax, content_cross);
        const free = content_main - usedMain(line_items, main_gap);
        const justify = justifyFor(n.style.justify, free, line_items.len, main_gap);

        var cursor = justify.offset;
        for (line_items, 0..) |it, i| {
            if (i > 0) cursor += justify.spacing;
            const c = nodeAt(t, it.id);
            const alignment = c.style.align_self orelse n.style.align_items;

            var cross_size: f32 = undefined;
            if (resolveLength(lengthOn(c.style, cross_ax), content_cross, true)) |v| {
                cross_size = clampExtent(v, minOn(c.style, cross_ax), maxOn(c.style, cross_ax));
            } else if (alignment == .stretch) {
                cross_size = clampExtent(sane(line_cross - it.margin_cross), minOn(c.style, cross_ax), maxOn(c.style, cross_ax));
            } else {
                cross_size = try crossAuto(scratch, t, it.id, it.main, main_ax, content_cross);
            }

            const outer_cross = cross_size + it.margin_cross;
            const cross_start: f32 = switch (alignment) {
                .start, .stretch => 0,
                .center => (line_cross - outer_cross) / 2,
                .end => line_cross - outer_cross,
            };
            const cross_pos = line_offset + cross_start + marginStart(c.style, cross_ax);
            const main_pos = cursor + marginStart(c.style, main_ax);

            const w = if (main_ax == .x) it.main else cross_size;
            const h = if (main_ax == .y) it.main else cross_size;
            const x = origin_x + if (main_ax == .x) main_pos else cross_pos;
            const y = origin_y + if (main_ax == .y) main_pos else cross_pos;
            try layoutNode(t, scratch, it.id, w, h, x, y);

            cursor += it.margin_main + it.main;
        }
        line_offset += line_cross;
    }

    // Absolute children are out of the flow; place them against the padding box.
    const padding_box_w = sane(n.rect.w - edgesOn(n.style.border, .x));
    const padding_box_h = sane(n.rect.h - edgesOn(n.style.border, .y));
    const padding_box_x = sane(n.style.border.left);
    const padding_box_y = sane(n.style.border.top);
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) {
        const cs = nodeAt(t, cid).style;
        if (cs.display == .none) {
            zeroSubtree(t, cid);
        } else if (cs.position == .absolute) {
            try layoutAbsolute(t, scratch, cid, content_w, content_h, padding_box_w, padding_box_h, padding_box_x, padding_box_y);
        }
    }
}

/// Places one absolutely positioned child in the parent's padding box.
fn layoutAbsolute(
    t: *Tree,
    scratch: std.mem.Allocator,
    id: NodeId,
    parent_content_w: f32,
    parent_content_h: f32,
    padding_box_w: f32,
    padding_box_h: f32,
    padding_box_x: f32,
    padding_box_y: f32,
) std.mem.Allocator.Error!void {
    const n = nodeAt(t, id);
    const inset = n.style.inset;
    const left: ?f32 = if (inset.left) |v| sane(v) else null;
    const right: ?f32 = if (inset.right) |v| sane(v) else null;
    const top: ?f32 = if (inset.top) |v| sane(v) else null;
    const bottom: ?f32 = if (inset.bottom) |v| sane(v) else null;

    var w: f32 = undefined;
    if (resolveLength(n.style.width, parent_content_w, true)) |v| {
        w = clampExtent(v, n.style.min_width, n.style.max_width);
    } else if (left != null and right != null) {
        w = clampExtent(sane(padding_box_w - left.? - right.?), n.style.min_width, n.style.max_width);
    } else {
        w = clampExtent(try autoWidth(t, id), n.style.min_width, n.style.max_width);
    }

    var h: f32 = undefined;
    if (resolveLength(n.style.height, parent_content_h, true)) |v| {
        h = clampExtent(v, n.style.min_height, n.style.max_height);
    } else if (top != null and bottom != null) {
        h = clampExtent(sane(padding_box_h - top.? - bottom.?), n.style.min_height, n.style.max_height);
    } else {
        h = clampExtent(try autoHeightAtWidth(scratch, t, id, w), n.style.min_height, n.style.max_height);
    }

    const x = padding_box_x + if (left) |v| v else if (right) |v| padding_box_w - v - w else 0;
    const y = padding_box_y + if (top) |v| v else if (bottom) |v| padding_box_h - v - h else 0;
    try layoutNode(t, scratch, id, w, h, x, y);
}

/// Sets the border box of `id` and lays out its subtree. `w`/`h` are already final and finite.
fn layoutNode(t: *Tree, scratch: std.mem.Allocator, id: NodeId, w: f32, h: f32, x: f32, y: f32) std.mem.Allocator.Error!void {
    const n = nodeAt(t, id);
    if (n.style.display == .none) {
        zeroSubtree(t, id);
        return;
    }
    const bw = sane(w);
    const bh = sane(h);
    n.rect = .{ .x = x, .y = y, .w = bw, .h = bh };

    const content_w = sane(bw - paddingBorderOn(n.style, .x));
    const content_h = sane(bh - paddingBorderOn(n.style, .y));
    try layoutChildren(t, scratch, id, content_w, content_h);
    n.content = contentExtent(t, id, content_w);
}

/// How far the in-flow children reach from the border-box origin, plus this node's padding and border on the far
/// side. A leaf reports what its measure says; a node without children reports nothing.
fn contentExtent(t: *const Tree, id: NodeId, content_w: f32) Size {
    const n = nodeAt(t, id);
    if (!hasInFlowChild(t, id)) {
        if (n.measure) |measure| {
            // The module doc: max-content width, and the height that width of box asks for.
            const max = measure(n.measure_ctx, null);
            const fit = measure(n.measure_ctx, content_w);
            return .{ .w = sane(max.w), .h = sane(fit.h) };
        }
        return .{};
    }

    var w: f32 = 0;
    var h: f32 = 0;
    var child = n.first_child;
    while (child) |cid| : (child = nodeAt(t, cid).next) {
        const cn = nodeAt(t, cid);
        if (!isInFlow(cn.style)) continue;
        w = @max(w, sane(cn.rect.x + cn.rect.w) + marginEnd(cn.style, .x));
        h = @max(h, sane(cn.rect.y + cn.rect.h) + marginEnd(cn.style, .y));
    }
    return .{
        .w = sane(w + sane(n.style.padding.right) + sane(n.style.border.right)),
        .h = sane(h + sane(n.style.padding.bottom) + sane(n.style.border.bottom)),
    };
}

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
/// `word` is the longest unbreakable run in characters (the min-content width); lines never get narrower than it.
const FakeText = struct {
    chars: u32,
    word: u32 = 1,

    fn measure(ctx: ?*anyopaque, max_width: ?f32) Size {
        const self: *const FakeText = @ptrCast(@alignCast(ctx.?));
        const n: f32 = @floatFromInt(self.chars);
        const word: f32 = @floatFromInt(@max(1, self.word));
        const per_line: f32 = if (max_width) |m| @max(word, @floor(m / 10)) else n;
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

test "fit-content: an auto-sized item that is not stretched is at most as wide as the space it has" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var ft: FakeText = .{ .chars = 25 };
    const root = try t.add(null, .{ .direction = .column, .width = .{ .px = 100 }, .height = .{ .px = 300 }, .align_items = .start });
    const a = try textLeaf(&t, root, &ft, .{});
    const box = try t.add(root, .{ .padding = .all(5) });
    const b = try textLeaf(&t, box, &ft, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 100, 60), t.rect(a));
    try expectRect(r(0, 60, 100, 70), t.rect(box));
    try expectRect(r(5, 5, 90, 60), t.rect(b));
}

test "fit-content does not shrink an item whose content fits, and a row item takes what the main axis gives it" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var short: FakeText = .{ .chars = 3, .word = 3 };
    var long: FakeText = .{ .chars = 30 };
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 100 }, .align_items = .start });
    const a = try textLeaf(&t, root, &short, .{});
    const b = try textLeaf(&t, root, &long, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    try expectRect(r(0, 0, 30, 20), t.rect(a));
    // b shrinks to the 70 left and wraps at 7 characters: 5 lines
    try expectRect(r(30, 0, 70, 100), t.rect(b));
}

test "min-content: a row of two texts shrinks each down to its longest word and wraps" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var a_text: FakeText = .{ .chars = 12, .word = 3 };
    var b_text: FakeText = .{ .chars = 12, .word = 3 };
    const root = try t.add(null, .{ .width = .{ .px = 200 }, .height = .{ .px = 100 }, .align_items = .start });
    const a = try textLeaf(&t, root, &a_text, .{});
    const b = try textLeaf(&t, root, &b_text, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    // each is 120 wide in one line; together 240 > 200, so each gets 100 and wraps to two lines
    try expectRect(r(0, 0, 100, 40), t.rect(a));
    try expectRect(r(100, 0, 100, 40), t.rect(b));
}

test "min-content: the longest word is a floor for an auto-width row item" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var a_text: FakeText = .{ .chars = 30, .word = 8 };
    var b_text: FakeText = .{ .chars = 30, .word = 8 };
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 100 }, .align_items = .start });
    const a = try textLeaf(&t, root, &a_text, .{});
    const b = try textLeaf(&t, root, &b_text, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    // 80 each is the least they get: they overflow the 100 rather than break a word
    try testing.expectApproxEqAbs(@as(f32, 80), t.rect(a).w, eps);
    try testing.expectApproxEqAbs(@as(f32, 80), t.rect(b).w, eps);
    try testing.expectApproxEqAbs(@as(f32, 80), t.rect(b).x, eps);
}

test "min-content: a container's is its children's (row: sum and gaps, column: largest) plus padding and border" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var x: FakeText = .{ .chars = 20, .word = 4 };
    var y: FakeText = .{ .chars = 20, .word = 6 };
    const row = try t.add(null, .{ .gap_x = 5, .padding = .all(2), .border = .{ .left = 1 } });
    _ = try textLeaf(&t, row, &x, .{});
    _ = try textLeaf(&t, row, &y, .{ .margin = .{ .left = 3 } });
    // 40 + 5 + (3 + 60) + padding 4 + border 1
    try testing.expectApproxEqAbs(@as(f32, 113), t.minContentWidth(row), eps);

    const col = try t.add(null, .{ .direction = .column, .padding = .all(2) });
    _ = try textLeaf(&t, col, &x, .{});
    _ = try textLeaf(&t, col, &y, .{});
    try testing.expectApproxEqAbs(@as(f32, 64), t.minContentWidth(col), eps);
}

test "min-content: an explicit width is its own min-content; a leaf without a measure is 0 plus padding" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    const fixed_node = try t.add(null, fixed(70, 10));
    try testing.expectEqual(@as(f32, 70), t.minContentWidth(fixed_node));
    const bare = try t.add(null, .{ .padding = .xy(4, 0) });
    try testing.expectEqual(@as(f32, 8), t.minContentWidth(bare));
}

test "min-content: a nested container item shrinks to its own min-content, not to zero" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var a_text: FakeText = .{ .chars = 30, .word = 7 };
    var b_text: FakeText = .{ .chars = 30, .word = 7 };
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 100 }, .align_items = .start });
    const box_a = try t.add(root, .{ .direction = .column, .padding = .all(5) });
    _ = try textLeaf(&t, box_a, &a_text, .{});
    const box_b = try t.add(root, .{ .direction = .column, .padding = .all(5) });
    _ = try textLeaf(&t, box_b, &b_text, .{});
    try t.compute(root, .{ .w = 999, .h = 999 });
    try testing.expectApproxEqAbs(@as(f32, 80), t.rect(box_a).w, eps); // 70 + 10 padding
    try testing.expectApproxEqAbs(@as(f32, 80), t.rect(box_b).w, eps);
}

test "min-content: an explicit min_width still wins, and shrink 0 is untouched" {
    var t = Tree.init(testing.allocator);
    defer t.deinit();
    var a_text: FakeText = .{ .chars = 30, .word = 8 };
    var b_text: FakeText = .{ .chars = 30, .word = 8 };
    const root = try t.add(null, .{ .width = .{ .px = 100 }, .height = .{ .px = 100 }, .align_items = .start });
    const a = try textLeaf(&t, root, &a_text, .{ .min_width = 20 });
    const b = try textLeaf(&t, root, &b_text, .{ .shrink = 0 });
    try t.compute(root, .{ .w = 999, .h = 999 });
    try testing.expectApproxEqAbs(@as(f32, 100), t.rect(b).w, eps); // shrink 0 keeps its basis: fit-content, 300 clamped to the 100 available
    try testing.expect(t.rect(a).w >= 20);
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

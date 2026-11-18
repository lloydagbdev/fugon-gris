//! Layout style of one element: plain data, no behaviour beyond a few helpers. Logical pixels.
//!
//! EXPERIMENTAL (see docs/ui-design.md). Semantics follow CSS flexbox with `box-sizing: border-box`: `width`/`height`
//! include padding and border. Not every CSS feature exists; what is missing is listed in `layout.zig`.
const std = @import("std");

/// A size along one axis.
pub const Length = union(enum) {
    /// From the content (leaf: its measure; container: its children), or stretched/grown by the parent.
    auto,
    /// Logical pixels.
    px: f32,
    /// A fraction (0.5 is half) of the parent's content box on this axis. Treated as `auto` when that is indefinite.
    frac: f32,

    pub fn pixels(v: f32) Length {
        return .{ .px = v };
    }
    pub fn fraction(v: f32) Length {
        return .{ .frac = v };
    }
};

/// Four sides, in logical pixels.
pub const Edges = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn all(v: f32) Edges {
        return .{ .top = v, .right = v, .bottom = v, .left = v };
    }
    /// `x` on left and right, `y` on top and bottom.
    pub fn xy(x: f32, y: f32) Edges {
        return .{ .top = y, .right = x, .bottom = y, .left = x };
    }
    pub fn horizontal(e: Edges) f32 {
        return e.left + e.right;
    }
    pub fn vertical(e: Edges) f32 {
        return e.top + e.bottom;
    }
};

pub const Direction = enum { row, column };

/// Placement on the cross axis.
pub const AlignItems = enum { start, center, end, stretch };

/// Distribution of free space on the main axis.
pub const Justify = enum { start, center, end, space_between, space_around, space_evenly };

pub const Display = enum {
    flex,
    /// Not laid out, not painted, takes no space; its rectangle is all zeros.
    none,
};

pub const Position = enum {
    /// In the flex flow.
    relative,
    /// Out of the flow, placed against the parent's padding box with `inset` and its own size.
    absolute,
};

/// Offsets of an absolutely positioned element from the sides of the parent's padding box (null: not set).
pub const Inset = struct {
    top: ?f32 = null,
    right: ?f32 = null,
    bottom: ?f32 = null,
    left: ?f32 = null,
};

pub const Style = struct {
    display: Display = .flex,
    position: Position = .relative,
    inset: Inset = .{},

    direction: Direction = .row,
    /// Lines wrap onto the next cross-axis line when the main axis is full. Lines are packed at the start, in order.
    wrap: bool = false,
    justify: Justify = .start,
    align_items: AlignItems = .stretch,
    /// Overrides the parent's `align_items` for this element.
    align_self: ?AlignItems = null,
    /// Space between children: `gap_x` between columns of a row (or items on a row line), `gap_y` between rows.
    gap_x: f32 = 0,
    gap_y: f32 = 0,

    grow: f32 = 0,
    shrink: f32 = 1,
    /// The starting main-axis size before growing/shrinking. `.auto` uses `width`/`height`, then the content.
    basis: Length = .auto,

    width: Length = .auto,
    height: Length = .auto,
    min_width: ?f32 = null,
    min_height: ?f32 = null,
    max_width: ?f32 = null,
    max_height: ?f32 = null,

    margin: Edges = .{},
    padding: Edges = .{},
    border: Edges = .{},
};

test "Edges helpers" {
    const e = Edges.xy(3, 5);
    try std.testing.expectEqual(@as(f32, 6), e.horizontal());
    try std.testing.expectEqual(@as(f32, 10), e.vertical());
    try std.testing.expectEqual(@as(f32, 4), Edges.all(4).left);
}

test "defaults are CSS-like: a row, stretching, shrinking, no grow" {
    const s: Style = .{};
    try std.testing.expectEqual(Direction.row, s.direction);
    try std.testing.expectEqual(AlignItems.stretch, s.align_items);
    try std.testing.expectEqual(@as(f32, 0), s.grow);
    try std.testing.expectEqual(@as(f32, 1), s.shrink);
    try std.testing.expect(s.width == .auto and s.height == .auto);
}

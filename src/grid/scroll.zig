//! Scrolling a glyph grid whose content is taller than it shows: the view (what fits and how much there is), the
//! position a pane remembers, and the scroll bar with its thumb. None of it knows what the rows are.
//!
//! The bar takes a strip along the right edge of the area; the grid is what is left (`gridIn`). The position is in
//! rows from the top and may be fractional, so that a touchpad's small steps add up; the first row shown is its
//! whole part.
const std = @import("std");
const gfx = @import("../gris.zig");
const grid = @import("grid.zig");

const Grid = grid.Grid;
const Metrics = grid.Metrics;

/// The width of the strip at the right edge of the area where the bar can be grabbed.
pub const bar_w: f32 = 10;

/// The strip along the right edge of `area` where the bar can be grabbed.
pub fn barOf(area: gfx.Rect) gfx.Rect {
    return .{ .x = area.right() - bar_w, .y = area.y, .w = bar_w, .h = area.h };
}

/// The track the thumb runs in: the bar, a little narrower than its strip.
fn trackOf(area: gfx.Rect) gfx.Rect {
    return barOf(area).insetXY(2, 0);
}

/// The grid in `area`, with the bar's strip kept off it.
pub fn gridIn(area: gfx.Rect, metrics: Metrics) Grid {
    var inner = area;
    if (inner.w > bar_w) inner.w -= bar_w;
    return Grid.in(inner, metrics);
}

/// How some content sits in an area: the grid, and how many rows the content has at that width.
pub const View = struct {
    area: gfx.Rect,
    grid: Grid,
    total: usize,

    /// The view of content whose row count depends on the grid's width (`rowsAt(cols)`, as wrapped text does).
    pub fn init(area: gfx.Rect, metrics: Metrics, comptime rowsAt: fn (cols: usize) usize) View {
        const g = gridIn(area, metrics);
        return .{ .area = area, .grid = g, .total = rowsAt(g.size.cols) };
    }

    /// The view of content with `total` rows whatever the width.
    pub fn fixed(area: gfx.Rect, metrics: Metrics, total: usize) View {
        return .{ .area = area, .grid = gridIn(area, metrics), .total = total };
    }

    /// The most rows the content can be scrolled up by.
    pub fn maxTop(v: View) f32 {
        return @floatFromInt(v.total -| v.grid.size.rows);
    }

    /// Whether there is more than the grid shows, so a bar is needed.
    pub fn overflows(v: View) bool {
        return v.total > v.grid.size.rows;
    }

    /// The thumb for a pane scrolled to `top`: as long as the share of the content that shows, at the share of the way
    /// down that `top` is. Null when everything fits and there is nothing to scroll.
    pub fn thumb(v: View, top: f32) ?gfx.Rect {
        if (!v.overflows()) return null;
        const track = trackOf(v.area);
        const total: f32 = @floatFromInt(v.total);
        const shown: f32 = @floatFromInt(v.grid.size.rows);
        const thumb_h = @max(track.w, track.h * shown / total);
        const room = track.h - thumb_h;
        const at = if (v.maxTop() > 0) room * std.math.clamp(top, 0, v.maxTop()) / v.maxTop() else 0;
        return .{ .x = track.x, .y = track.y + at, .w = track.w, .h = thumb_h };
    }

    /// The position that puts the thumb's top edge at `thumb_y`, kept inside the track.
    pub fn topFor(v: View, thumb_y: f32) f32 {
        const t = v.thumb(0) orelse return 0;
        const track = trackOf(v.area);
        const room = track.h - t.h;
        if (room <= 0) return 0;
        return std.math.clamp((thumb_y - track.y) / room, 0, 1) * v.maxTop();
    }

    /// Whether `(x, y)` is on the bar's strip.
    pub fn onBar(v: View, x: f32, y: f32) bool {
        return v.overflows() and barOf(v.area).contains(x, y);
    }
};

/// What a pane remembers of its scrolling: how far, in rows from the top.
pub const State = struct {
    top: f32 = 0,

    /// Scrolls by `rows` (down is positive), staying inside the content.
    pub fn scrollBy(s: *State, rows: f32, v: View) void {
        s.top = std.math.clamp(s.top + rows, 0, v.maxTop());
    }

    /// Scrolls to the first row (`false`) or to the last (`true`).
    pub fn scrollTo(s: *State, end: bool, v: View) void {
        s.top = if (end) v.maxTop() else 0;
    }

    /// The first row shown. A resize can leave `top` past the end, so it is clamped here too.
    pub fn first(s: State, v: View) usize {
        return @intFromFloat(@floor(std.math.clamp(s.top, 0, v.maxTop())));
    }
};

/// What the bar is drawn in.
pub const BarColors = struct { track: gfx.Color, thumb: gfx.Color };

/// Draws the bar for a pane scrolled to `top`: the track and the thumb. Nothing when everything fits.
pub fn drawBar(c: *gfx.Canvas, v: View, top: f32, colors: BarColors) void {
    const t = v.thumb(top) orelse return;
    const track = trackOf(v.area);
    c.rect(track, .{ .fill = colors.track, .radius = track.w / 2 });
    c.rect(t, .{ .fill = colors.thumb, .radius = track.w / 2 });
}

const test_cell: Metrics = .{ .w = 10, .h = 16 };

fn thirtyRows(_: usize) usize {
    return 30;
}

test "scrolling stays inside the content, and a small step adds up" {
    const v = View.init(.{ .w = 310, .h = 160 }, test_cell, thirtyRows); // 30 columns by 10 rows
    try std.testing.expectEqual(@as(usize, 30), v.grid.size.cols);
    try std.testing.expectEqual(@as(usize, 10), v.grid.size.rows);
    try std.testing.expectEqual(@as(f32, 20), v.maxTop());

    var s: State = .{};
    s.scrollBy(-5, v); // up from the top: stays
    try std.testing.expectEqual(@as(usize, 0), s.first(v));
    s.scrollBy(3, v);
    try std.testing.expectEqual(@as(usize, 3), s.first(v));
    s.scrollBy(0.5, v);
    try std.testing.expectEqual(@as(usize, 3), s.first(v));
    s.scrollBy(0.5, v);
    try std.testing.expectEqual(@as(usize, 4), s.first(v));
    s.scrollBy(10_000, v); // far down: the last page, not past it
    try std.testing.expectEqual(@as(usize, 20), s.first(v));
    s.scrollTo(false, v);
    try std.testing.expectEqual(@as(usize, 0), s.first(v));
    s.scrollTo(true, v);
    try std.testing.expectEqual(@as(usize, 20), s.first(v));
}

test "content shorter than the grid has nothing to scroll, and a stale position is clamped" {
    const v = View.fixed(.{ .w = 310, .h = 160 }, test_cell, 4);
    try std.testing.expect(!v.overflows());
    try std.testing.expect(v.thumb(0) == null);
    try std.testing.expect(!v.onBar(305, 80));
    var s: State = .{ .top = 50 }; // left over from a smaller window
    try std.testing.expectEqual(@as(usize, 0), s.first(v));
    s.scrollBy(5, v);
    try std.testing.expectEqual(@as(usize, 0), s.first(v));
}

test "the thumb is as long as the share shown, sits at the share scrolled, and maps back to a position" {
    const area: gfx.Rect = .{ .w = 310, .h = 160 };
    const v = View.fixed(area, test_cell, 30);
    const top = v.thumb(0).?;
    const bottom = v.thumb(v.maxTop()).?;
    try std.testing.expectEqual(area.y, top.y);
    try std.testing.expectApproxEqAbs(area.bottom(), bottom.bottom(), 1e-3);
    try std.testing.expect(top.h < area.h);
    for ([_]f32{ 0, 1, 4.5, v.maxTop() }) |t| {
        try std.testing.expectApproxEqAbs(t, v.topFor(v.thumb(t).?.y), 1e-3);
    }
    try std.testing.expectEqual(@as(f32, 0), v.topFor(-500)); // past either end: the end
    try std.testing.expectEqual(v.maxTop(), v.topFor(5000));
}

test "the bar's strip is off the grid and on the bar" {
    const area: gfx.Rect = .{ .x = 5, .y = 5, .w = 310, .h = 160 };
    const v = View.fixed(area, test_cell, 30);
    try std.testing.expect(v.grid.rect().right() <= barOf(area).x);
    try std.testing.expect(v.onBar(area.right() - 2, 50));
    try std.testing.expect(!v.onBar(area.x + 20, 50));
}

//! The cursor: a bar, a block or an underline on one cell. It is a rectangle on the grid, so it is placed and
//! snapped as the text is and cannot drift from it. It does not blink: that is a matter of time, which the app owns.
const std = @import("std");
const gfx = @import("../gris.zig");
const grid = @import("grid.zig");
const draw = @import("draw.zig");

const Grid = grid.Grid;
const Cell = grid.Cell;

/// What the cursor is drawn as.
pub const Shape = enum { bar, block, underline };

/// Where the cursor is and what it looks like.
pub const Cursor = struct {
    cell: Cell,
    shape: Shape = .bar,
};

/// The pixels of the cursor on `g`: a bar down the cell's left edge, the whole cell, or a line along its bottom.
/// A bar and an underline are about a seventh of a cell thick, and never less than a pixel.
pub fn rectOf(g: Grid, cursor: Cursor) gfx.Rect {
    const cell = g.cellRect(cursor.cell);
    return switch (cursor.shape) {
        .block => cell,
        .bar => .{ .x = cell.x, .y = cell.y, .w = @max(1, @round(cell.w / 7)), .h = cell.h },
        .underline => blk: {
            const t = @max(1, @round(cell.h / 7));
            break :blk .{ .x = cell.x, .y = cell.bottom() - t, .w = cell.w, .h = t };
        },
    };
}

/// Draws the cursor in `color`. Nothing when its cell is outside the grid. A block covers the glyph under it: give it
/// a colour with some transparency, or draw the glyph again in another ink over it.
pub fn drawCursor(c: *gfx.Canvas, g: Grid, cursor: Cursor, color: gfx.Color) void {
    if (cursor.cell.row >= g.size.rows or cursor.cell.col >= g.size.cols) return;
    c.rect(draw.snapRect(c, rectOf(draw.snapped(c, g), cursor)), .{ .fill = color });
}

const test_cell: grid.Metrics = .{ .w = 14, .h = 28 };

test "a block is the cell, a bar its left edge and an underline its bottom" {
    const g = Grid.in(.{ .x = 10, .y = 20, .w = 140, .h = 280 }, test_cell);
    const at: Cell = .{ .col = 2, .row = 1 };
    const cell = g.cellRect(at);

    try std.testing.expectEqual(cell, rectOf(g, .{ .cell = at, .shape = .block }));

    const bar = rectOf(g, .{ .cell = at, .shape = .bar });
    try std.testing.expectEqual(cell.x, bar.x);
    try std.testing.expectEqual(cell.h, bar.h);
    try std.testing.expectEqual(@as(f32, 2), bar.w);

    const line = rectOf(g, .{ .cell = at, .shape = .underline });
    try std.testing.expectEqual(cell.w, line.w);
    try std.testing.expectEqual(@as(f32, 4), line.h);
    try std.testing.expectEqual(cell.bottom(), line.bottom());
}

test "a bar and an underline are never thinner than a pixel" {
    const tiny = Grid.in(.{ .w = 40, .h = 40 }, .{ .w = 4, .h = 6 });
    try std.testing.expectEqual(@as(f32, 1), rectOf(tiny, .{ .cell = .{ .col = 0, .row = 0 }, .shape = .bar }).w);
    try std.testing.expectEqual(@as(f32, 1), rectOf(tiny, .{ .cell = .{ .col = 0, .row = 0 }, .shape = .underline }).h);
}

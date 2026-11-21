//! The geometry of a glyph grid: an area of the window cut into cells of one monospace font, and the
//! two ways to go between them, a cell to its pixels and a pixel to its cell.
const std = @import("std");
const gfx = @import("../gris.zig");
const cells = @import("width.zig");

/// The size of one cell, in logical pixels.
pub const Metrics = struct {
    w: f32,
    h: f32,

    /// The cells of `font`: the advance of 'M' wide, a line high.
    pub fn of(font: *const gfx.Font) Metrics {
        return .{ .w = font.cellWidth(), .h = font.lineHeight() };
    }
};

/// A size in cells.
pub const Size = struct { cols: usize, rows: usize };

/// One cell: a column and a row, counted from the grid's top left.
pub const Cell = struct { col: usize, row: usize };

/// A grid laid over an area: where it starts, how big a cell is, and how many whole cells fit.
/// What does not fit in a whole cell at the right and bottom is left over.
pub const Grid = struct {
    x: f32,
    y: f32,
    metrics: Metrics,
    size: Size,

    /// The grid that `area` holds for cells of `metrics`.
    pub fn in(area: gfx.Rect, metrics: Metrics) Grid {
        return .{ .x = area.x, .y = area.y, .metrics = metrics, .size = sizeIn(area, metrics) };
    }

    /// The pixels of `cell`. Not checked against the size: a cell outside the grid is where it would be.
    pub fn cellRect(g: Grid, cell: Cell) gfx.Rect {
        return g.spanRect(cell, 1);
    }

    /// The pixels of `n` cells in a row starting at `cell`.
    pub fn spanRect(g: Grid, cell: Cell, n: usize) gfx.Rect {
        return .{
            .x = g.x + @as(f32, @floatFromInt(cell.col)) * g.metrics.w,
            .y = g.y + @as(f32, @floatFromInt(cell.row)) * g.metrics.h,
            .w = @as(f32, @floatFromInt(n)) * g.metrics.w,
            .h = g.metrics.h,
        };
    }

    /// The pixels the whole grid covers.
    pub fn rect(g: Grid) gfx.Rect {
        return .{
            .x = g.x,
            .y = g.y,
            .w = @as(f32, @floatFromInt(g.size.cols)) * g.metrics.w,
            .h = @as(f32, @floatFromInt(g.size.rows)) * g.metrics.h,
        };
    }

    /// The cell under the point `(x, y)`, or null when it is outside the cells.
    pub fn cellAt(g: Grid, x: f32, y: f32) ?Cell {
        if (!g.rect().contains(x, y)) return null;
        return .{
            .col = @intFromFloat(@floor((x - g.x) / g.metrics.w)),
            .row = @intFromFloat(@floor((y - g.y) / g.metrics.h)),
        };
    }

    /// The cell under `(x, y)` kept inside the grid: a point outside is taken to the nearest cell, which is what a drag
    /// that leaves the grid wants. Null only when the grid has no cells.
    pub fn cellNear(g: Grid, x: f32, y: f32) ?Cell {
        if (g.size.cols == 0 or g.size.rows == 0) return null;
        const col = std.math.clamp(@floor((x - g.x) / g.metrics.w), 0, @as(f32, @floatFromInt(g.size.cols - 1)));
        const row = std.math.clamp(@floor((y - g.y) / g.metrics.h), 0, @as(f32, @floatFromInt(g.size.rows - 1)));
        return .{ .col = @intFromFloat(col), .row = @intFromFloat(row) };
    }
};

/// How many whole cells of `metrics` fit in `area`.
pub fn sizeIn(area: gfx.Rect, metrics: Metrics) Size {
    if (metrics.w <= 0 or metrics.h <= 0 or area.w <= 0 or area.h <= 0) return .{ .cols = 0, .rows = 0 };
    return .{
        .cols = @intFromFloat(@floor(area.w / metrics.w)),
        .rows = @intFromFloat(@floor(area.h / metrics.h)),
    };
}

/// How many cells `text` takes: wide glyphs two, combining marks none, the rest one (`width.zig`).
pub const columnsOf = cells.columns;

const test_cell: Metrics = .{ .w = 8, .h = 16 };

test "the grid is as many whole cells as fit" {
    const g = Grid.in(.{ .x = 10, .y = 20, .w = 100, .h = 50 }, test_cell);
    try std.testing.expectEqual(@as(usize, 12), g.size.cols);
    try std.testing.expectEqual(@as(usize, 3), g.size.rows);
    try std.testing.expectEqual(@as(usize, 0), Grid.in(.{ .w = 0, .h = 50 }, test_cell).size.cols);
    try std.testing.expectEqual(@as(usize, 0), Grid.in(.{ .w = 50, .h = 50 }, .{ .w = 0, .h = 16 }).size.cols);
}

test "a cell and its pixels map both ways" {
    const g = Grid.in(.{ .x = 10, .y = 20, .w = 100, .h = 50 }, test_cell);
    const r = g.cellRect(.{ .col = 2, .row = 1 });
    try std.testing.expectEqual(@as(f32, 26), r.x);
    try std.testing.expectEqual(@as(f32, 36), r.y);
    try std.testing.expectEqual(@as(f32, 8), r.w);
    try std.testing.expectEqual(@as(f32, 24), g.spanRect(.{ .col = 0, .row = 0 }, 3).w);

    const c = g.cellAt(r.x + 1, r.y + 1).?;
    try std.testing.expectEqual(@as(usize, 2), c.col);
    try std.testing.expectEqual(@as(usize, 1), c.row);
    const edge = g.cellAt(r.right() - 0.01, r.bottom() - 0.01).?; // the last pixel is still this cell
    try std.testing.expectEqual(@as(usize, 2), edge.col);
    try std.testing.expectEqual(@as(usize, 1), edge.row);
}

test "a point in the leftover strip is no test_cell, and cellNear keeps a point inside" {
    const g = Grid.in(.{ .x = 10, .y = 20, .w = 100, .h = 50 }, test_cell); // 12 x 3 cells, 4px and 2px left over
    try std.testing.expect(g.cellAt(g.rect().right() + 1, 30) == null);
    try std.testing.expect(g.cellAt(g.rect().x - 1, 30) == null);
    const far = g.cellNear(5000, 5000).?;
    try std.testing.expectEqual(@as(usize, 11), far.col);
    try std.testing.expectEqual(@as(usize, 2), far.row);
    const before = g.cellNear(-5000, -5000).?;
    try std.testing.expectEqual(@as(usize, 0), before.col);
    try std.testing.expectEqual(@as(usize, 0), before.row);
    try std.testing.expect(Grid.in(.{ .w = 0, .h = 0 }, test_cell).cellNear(1, 1) == null);
}

test "a glyph is a cell whatever its bytes, a wide one is two" {
    try std.testing.expectEqual(@as(usize, 4), columnsOf("←→↑↓"));
    try std.testing.expectEqual(@as(usize, 4), columnsOf("日本"));
    try std.testing.expectEqual(@as(usize, 0), columnsOf(""));
}

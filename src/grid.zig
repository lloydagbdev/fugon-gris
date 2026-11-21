//! `glyph_grid` (imported as `ggrid`): drawing and scrolling on a grid of glyphs, one glyph to a cell of a
//! monospace font. The desktop shows a good deal as glyph grids (a service's picture, a guide, a list), so
//! what they share lives here: the geometry of the cells, text drawn on them, and a scrollable view.
//!
//! It imports `gfx` only, and nothing here knows what the glyphs mean. A service's picture is made of
//! `protocol` rows; turning those into calls here is the app's job, so the protocol stays out of this module.
//!
//! - `Grid` lays cells over an area: a cell's pixels (`cellRect`, `spanRect`) and the cell under a point
//!   (`cellAt`, `cellNear`), which is how a click becomes a row and a column.
//! - `drawText` and `drawRow` put text on the grid; `drawRun` and `drawRuns` put styled runs on it, with a
//!   background and a bold or italic face; `drawCursor` puts the cursor on a cell.
//! - `scroll` is the scrollable view: `View`, `State` and the bar. It is a namespace because its names
//!   (`View`, `State`) would otherwise be too general.
const std = @import("std");
const gfx = @import("gris.zig");
const grid = @import("grid/grid.zig");
const draw = @import("grid/draw.zig");
const runs = @import("grid/runs.zig");
const cursor = @import("grid/cursor.zig");

/// The size of one cell, in logical pixels.
pub const Metrics = grid.Metrics;
/// A size in cells.
pub const Size = grid.Size;
/// One cell: a column and a row.
pub const Cell = grid.Cell;
/// A grid laid over an area.
pub const Grid = grid.Grid;

/// How many whole cells of `metrics` fit in `area`.
pub const sizeIn = grid.sizeIn;
/// How many cells a text takes.
pub const columnsOf = grid.columnsOf;
/// The cells one code point takes: 0, 1 or 2.
pub const widthOf = @import("grid/width.zig").ofCodepoint;
/// Draws text from a cell, one glyph to a cell, clipped at the grid's right edge.
pub const drawText = draw.drawText;
/// Draws text from the first cell of a row.
pub const drawRow = draw.drawRow;

/// How a run looks: foreground, background, bold and italic.
pub const Style = runs.Style;
/// The faces of one monospace family a grid is drawn with: regular, bold, italic and bold italic.
pub const Faces = runs.Faces;
/// A stretch of text in one style, placed at a column or following the run before it.
pub const Run = runs.Run;
/// Draws one run: its background, then its glyphs.
pub const drawRun = runs.drawRun;
/// Draws the runs of a row.
pub const drawRuns = runs.drawRuns;
/// A grid origin or rectangle moved to whole device pixels, as everything drawn on the grid is.
pub const snapped = draw.snapped;
pub const snapRect = draw.snapRect;

/// What the cursor is drawn as: a bar, a block or an underline.
pub const CursorShape = cursor.Shape;
/// Where the cursor is and what it looks like.
pub const Cursor = cursor.Cursor;
/// The pixels of the cursor on a grid.
pub const cursorRect = cursor.rectOf;
/// Draws the cursor.
pub const drawCursor = cursor.drawCursor;

/// Scrolling: the view, the position a pane remembers, and the scroll bar.
pub const scroll = @import("grid/scroll.zig");

test {
    _ = grid;
    _ = @import("grid/width.zig");
    _ = draw;
    _ = runs;
    _ = cursor;
    _ = scroll;
}

const red = gfx.Color.rgb(200, 30, 30);
const blue = gfx.Color.rgb(30, 30, 200);
const green = gfx.Color.rgb(30, 200, 30);
const gold = gfx.Color.rgb(220, 200, 20);
const pink = gfx.Color.rgb(230, 60, 200);

/// An app that draws styled runs and cursors on a grid of 10 columns by 5 rows of 10 x 20 pixel cells at (10, 10).
const Look = struct {
    pub fn input(_: *Look, _: *gfx.Context, _: gfx.Input) void {}

    pub fn draw(_: *const Look, f: *const gfx.Frame, c: *gfx.Canvas) void {
        c.rect(f.body, .{ .fill = f.theme.background });
        const g = Grid.in(.{ .x = 10, .y = 10, .w = 100, .h = 100 }, .{ .w = 10, .h = 20 });
        const faces = Faces.only(f.fonts.mono);
        _ = drawRuns(c, faces, g, 0, &.{
            .{ .text = "ab", .style = .{ .bg = red } },
            .{ .text = "  ", .style = .{ .bg = blue, .bold = true } }, // follows the run before; bold falls back
            .{ .text = "x", .style = .{ .bg = green }, .col = 6 },
            .{ .text = "wxyz", .style = .{ .bg = gold }, .col = 8 }, // two columns fit
        }, f.theme.text);
        drawCursor(c, g, .{ .cell = .{ .col = 2, .row = 1 }, .shape = .bar }, pink);
        drawCursor(c, g, .{ .cell = .{ .col = 3, .row = 2 }, .shape = .block }, pink);
        drawCursor(c, g, .{ .cell = .{ .col = 1, .row = 3 }, .shape = .underline }, pink);
        drawCursor(c, g, .{ .cell = .{ .col = 1, .row = 5 }, .shape = .block }, pink); // past the last row
    }
};

test "runs fill the cells they take, follow or are placed, and are cut at the edge; the cursor shapes land on their cell" {
    var app: Look = .{};
    var d = try gfx.testing.Driver(Look).init(&app, 140, 140);
    defer d.deinit();
    const w: usize = @intCast(d.e.fb.w);
    const h: usize = @intCast(d.e.fb.h);
    try std.testing.expectEqual(@as(usize, 140), w); // the pixels below are logical ones
    const frame = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(frame);
    d.step();
    try d.e.readPixels(frame);

    const bg = frame[0..4].*;
    const at = struct {
        fn px(f: []const u8, width: usize, x: usize, y: usize) [4]u8 {
            return f[(y * width + x) * 4 ..][0..4].*;
        }
    }.px;
    // the top left corner of a cell, a pixel in: a glyph does not reach it
    const corner = struct {
        fn of(col: usize, row: usize) [2]usize {
            return .{ 10 + col * 10 + 1, 10 + row * 20 + 1 };
        }
    }.of;

    const colors = [_]struct { col: usize, color: gfx.Color }{
        .{ .col = 0, .color = red },
        .{ .col = 1, .color = red },
        .{ .col = 2, .color = blue },
        .{ .col = 3, .color = blue },
        .{ .col = 6, .color = green },
        .{ .col = 8, .color = gold },
        .{ .col = 9, .color = gold },
    };
    for (colors) |e| {
        const p = corner(e.col, 0);
        try std.testing.expectEqualSlices(u8, &.{ e.color.r, e.color.g, e.color.b, 255 }, &at(frame, w, p[0], p[1]));
    }
    for ([_]usize{ 4, 5, 7 }) |col| { // gaps between the runs have no background
        const p = corner(col, 0);
        try std.testing.expectEqualSlices(u8, &bg, &at(frame, w, p[0], p[1]));
    }
    // the run that is too long stops at the grid's last column
    try std.testing.expectEqualSlices(u8, &bg, &at(frame, w, 10 + 10 * 10 + 1, 11));

    const pink_px = [4]u8{ pink.r, pink.g, pink.b, 255 };
    // a bar: the cell's left edge, not its right
    try std.testing.expectEqualSlices(u8, &pink_px, &at(frame, w, 10 + 2 * 10, 10 + 20 + 10));
    try std.testing.expectEqualSlices(u8, &bg, &at(frame, w, 10 + 2 * 10 + 8, 10 + 20 + 10));
    // a block: the middle of the cell
    try std.testing.expectEqualSlices(u8, &pink_px, &at(frame, w, 10 + 3 * 10 + 5, 10 + 2 * 20 + 10));
    // an underline: the bottom of the cell, not the top
    try std.testing.expectEqualSlices(u8, &pink_px, &at(frame, w, 10 + 10 + 5, 10 + 3 * 20 + 19));
    try std.testing.expectEqualSlices(u8, &bg, &at(frame, w, 10 + 10 + 5, 10 + 3 * 20 + 2));
    // a cursor past the last row is not drawn
    try std.testing.expectEqualSlices(u8, &bg, &at(frame, w, 10 + 10 + 5, 10 + 5 * 20 + 10));
}

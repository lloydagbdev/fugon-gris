//! Drawing glyphs on a grid: text from a cell, one glyph to a cell, clipped at the grid's right edge.
const std = @import("std");
const gfx = @import("../gris.zig");
const grid = @import("grid.zig");
const cells = @import("width.zig");

const Grid = grid.Grid;
const Cell = grid.Cell;

/// `g` with its origin moved to a whole device pixel. Glyphs are placed one by one on whole pixels; from a fractional
/// origin, which glyph rounds up would change as the grid moves (a pane being resized) and the gaps would crawl. From
/// a whole-pixel origin the pattern is fixed and the text moves as one piece. The cells' own size may be fractional:
/// that pattern is fixed too. Everything drawn on the grid starts from this, so text, backgrounds and the cursor
/// stay together.
pub fn snapped(c: *const gfx.Canvas, g: Grid) Grid {
    return .{ .x = c.snapX(g.x), .y = c.snapY(g.y), .metrics = g.metrics, .size = g.size };
}

/// `r` with each edge moved to a whole device pixel. Rectangles that share an edge (the backgrounds of two runs
/// side by side) still share it, so there is no gap between them and no overlap.
pub fn snapRect(c: *const gfx.Canvas, r: gfx.Rect) gfx.Rect {
    const x0 = c.snapX(r.x);
    const y0 = c.snapY(r.y);
    return .{ .x = x0, .y = y0, .w = c.snapX(r.right()) - x0, .h = c.snapY(r.bottom()) - y0 };
}

/// Draws `text` from `cell`, a glyph in each following cell (two for a wide glyph, none for a mark, which is drawn on the
/// glyph before it), in `ink`. The grid's origin is moved to a whole device
/// pixel first, so resizing the pane around it does not make the glyphs shake. Glyphs past the grid's last column are
/// not drawn. Returns how many cells the text took, counting the ones cut off, so the next text can follow it.
/// A space is a cell that draws nothing.
pub fn drawText(c: *gfx.Canvas, font: *gfx.Font, g: Grid, cell: Cell, text: []const u8, ink: gfx.Color) usize {
    const taken = grid.columnsOf(text);
    if (cell.row >= g.size.rows or cell.col >= g.size.cols) return taken;
    const at = snapped(c, g);
    const baseline = font.baselineIn(at.cellRect(cell), .center);
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    var col = cell.col;
    var last_x: ?f32 = null; // where the glyph before began, for a mark that rides on it
    while (it.nextCodepointSlice()) |glyph| {
        const cp = std.unicode.utf8Decode(glyph) catch glyph[0];
        const w = cells.ofCodepoint(cp);
        if (w == 0) {
            if (last_x) |x| c.textAt(font, glyph, x, baseline, ink);
            continue;
        }
        defer col += w;
        if (col >= g.size.cols) break;
        const x = at.cellRect(.{ .col = col, .row = cell.row }).x;
        last_x = x;
        if (glyph[0] == ' ') continue;
        c.textAt(font, glyph, x, baseline, ink);
    }
    return taken;
}

/// Draws `text` from the first cell of `row`.
pub fn drawRow(c: *gfx.Canvas, font: *gfx.Font, g: Grid, row: usize, text: []const u8, ink: gfx.Color) usize {
    return drawText(c, font, g, .{ .col = 0, .row = row }, text, ink);
}

/// An app that draws a row of glyphs on a grid whose origin is `ox`, for the test below.
const Shaky = struct {
    ox: f32 = 0,

    pub fn input(_: *Shaky, _: *gfx.Context, _: gfx.Input) void {}

    pub fn draw(app: *const Shaky, f: *const gfx.Frame, c: *gfx.Canvas) void {
        c.rect(f.body, .{ .fill = f.theme.background });
        // a cell that is not a whole number of pixels wide, whatever the font's advance is
        const g = Grid.in(.{ .x = app.ox, .y = 10, .w = 400, .h = 40 }, .{ .w = 8.4, .h = 16.3 });
        _ = drawRow(c, f.fonts.mono, g, 0, "glyph grid text", f.theme.text);
    }
};

test "moving the grid by less than a pixel moves the text as one piece, not glyph by glyph" {
    const width = 240;
    const height = 48;
    var app: Shaky = .{};
    var d = try gfx.testing.Driver(Shaky).init(&app, width, height);
    defer d.deinit();
    const w: usize = @intCast(d.e.fb.w);
    const h: usize = @intCast(d.e.fb.h);
    const frame = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(frame);
    const first = try std.testing.allocator.alloc(u8, w * h * 4);
    defer std.testing.allocator.free(first);

    app.ox = 20;
    d.step();
    try d.e.readPixels(first);

    var step: usize = 1;
    while (step < 10) : (step += 1) {
        app.ox = 20 + @as(f32, @floatFromInt(step)) / 10;
        d.step();
        try d.e.readPixels(frame);
        // every glyph moved by the same whole number of pixels: the picture is the first one, shifted
        var shifted_by: ?usize = null;
        for ([_]usize{ 0, 1 }) |dx| {
            if (sameShifted(first, frame, w, h, dx)) shifted_by = dx;
        }
        try std.testing.expect(shifted_by != null);
    }
}

/// Whether `b` is `a` moved `dx` pixels to the right.
fn sameShifted(a: []const u8, b: []const u8, w: usize, h: usize, dx: usize) bool {
    for (0..h) |y| {
        for (dx..w) |x| {
            const pa = a[(y * w + x - dx) * 4 ..][0..4];
            const pb = b[(y * w + x) * 4 ..][0..4];
            if (!std.mem.eql(u8, pa, pb)) return false;
        }
    }
    return true;
}

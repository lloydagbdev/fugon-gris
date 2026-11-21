//! Styled runs: a stretch of text in one style, drawn on the grid as the protocol's rows are, a run after the run
//! before it or placed at a column. The style is what a class means once the app has turned it into colours and
//! weights; this module does not know about classes.
const std = @import("std");
const gfx = @import("../gris.zig");
const grid = @import("grid.zig");
const draw = @import("draw.zig");

const Grid = grid.Grid;
const Cell = grid.Cell;

/// How a run looks. A colour left null is the default one the caller gives to `drawRun`/`drawRuns` for the
/// foreground, and nothing for the background.
pub const Style = struct {
    fg: ?gfx.Color = null,
    bg: ?gfx.Color = null,
    bold: bool = false,
    italic: bool = false,
};

/// The faces of one monospace family a grid is drawn with. They must all have the same cell width as `regular`,
/// which is the one that sets the grid's `Metrics`. Load the others with `Context.loadSystemFont` from the same
/// family and size; one that is missing falls back to the nearest face that is there.
pub const Faces = struct {
    regular: *gfx.Font,
    bold: ?*gfx.Font = null,
    italic: ?*gfx.Font = null,
    bold_italic: ?*gfx.Font = null,

    /// Only the regular face: bold and italic runs are drawn in it.
    pub fn only(regular: *gfx.Font) Faces {
        return .{ .regular = regular };
    }

    /// The face for a style: the exact one, else bold or italic alone, else the regular one.
    pub fn pick(f: Faces, bold: bool, italic: bool) *gfx.Font {
        if (bold and italic) return f.bold_italic orelse f.bold orelse f.italic orelse f.regular;
        if (bold) return f.bold orelse f.regular;
        if (italic) return f.italic orelse f.regular;
        return f.regular;
    }
};

/// A stretch of text in one style. `col` places it at a column; without one it follows the run before it.
pub const Run = struct {
    text: []const u8,
    style: Style = .{},
    col: ?usize = null,
};

/// Draws `text` from `cell` in `style`: the background behind the cells it takes (cut off at the grid's edge), then the
/// glyphs in the style's face, in its foreground or `ink`. Returns how many cells it took.
pub fn drawRun(
    c: *gfx.Canvas,
    faces: Faces,
    g: Grid,
    cell: Cell,
    text: []const u8,
    style: Style,
    ink: gfx.Color,
) usize {
    const taken = grid.columnsOf(text);
    if (cell.row >= g.size.rows or cell.col >= g.size.cols) return taken;
    if (style.bg) |bg| {
        const shown = @min(taken, g.size.cols - cell.col);
        const span = draw.snapped(c, g).spanRect(cell, shown);
        c.rect(draw.snapRect(c, span), .{ .fill = bg });
    }
    return draw.drawText(c, faces.pick(style.bold, style.italic), g, cell, text, style.fg orelse ink);
}

/// Draws `runs` on `row`: each from its own column if it has one, else from where the one before ended. Returns the
/// column after the last run.
pub fn drawRuns(c: *gfx.Canvas, faces: Faces, g: Grid, row: usize, runs: []const Run, ink: gfx.Color) usize {
    var col: usize = 0;
    for (runs) |r| {
        if (r.col) |at| col = at;
        col += drawRun(c, faces, g, .{ .col = col, .row = row }, r.text, r.style, ink);
    }
    return col;
}

test "the face of a style is the exact one, else the nearest that is loaded" {
    const a: *gfx.Font = @ptrFromInt(@alignOf(gfx.Font) * 1);
    const b: *gfx.Font = @ptrFromInt(@alignOf(gfx.Font) * 2);
    const i: *gfx.Font = @ptrFromInt(@alignOf(gfx.Font) * 3);
    const bi: *gfx.Font = @ptrFromInt(@alignOf(gfx.Font) * 4);

    const all: Faces = .{ .regular = a, .bold = b, .italic = i, .bold_italic = bi };
    try std.testing.expectEqual(a, all.pick(false, false));
    try std.testing.expectEqual(b, all.pick(true, false));
    try std.testing.expectEqual(i, all.pick(false, true));
    try std.testing.expectEqual(bi, all.pick(true, true));

    const bold_only: Faces = .{ .regular = a, .bold = b };
    try std.testing.expectEqual(b, bold_only.pick(true, true)); // no bold italic: the bold one
    try std.testing.expectEqual(a, bold_only.pick(false, true)); // no italic: regular

    const plain = Faces.only(a);
    try std.testing.expectEqual(a, plain.pick(true, true));
}

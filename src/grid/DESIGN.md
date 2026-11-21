# glyph_grid: what is in it, and what is still open

`glyph_grid` (imported as `ggrid`) holds what every glyph grid in the desktop shares: the geometry of the cells, text
drawn on them, and a scrollable view. It was lifted out of the `gui` example's guide, the first thing drawn that way. It
imports `gfx` only. A service's picture is made of `protocol` rows, and turning those into calls here is the app's job,
which keeps the protocol out of it. This note lists the open questions and the pieces left for later.

## Cell width

Settled in `protocol` (`width.zig`, stated in `PROTOCOL.md`): a wide glyph (CJK, kana, Hangul, picture emoji) takes two
cells, a combining mark or zero-width character none, the rest one. This package does not import `protocol`, so
`src/glyph_grid/width.zig` is a copy of that file, and a test in `desktop/painter.zig` compares the two over every code
point. `columnsOf`, `drawText` and `drawRun` follow it; a mark is drawn on the glyph before it. A block cursor on a wide
glyph still covers one cell.

## Styles and the cursor: in, with what is left

A run is text in a `Style` (foreground, background, bold, italic), placed at a column or following the run before it,
which is how the protocol's rows are shaped. `drawRun` fills the background behind the cells the run takes, cut off at
the grid's edge, then draws the glyphs. The cursor is a bar, a block or an underline on one cell. Backgrounds and the
cursor are snapped to whole device pixels edge by edge, so two runs side by side leave no gap and overlap nowhere.

What is left open:

- Bold and italic need faces. `Faces` holds a regular, a bold, an italic and a bold italic face of one family, and a
  style that has no face of its own falls back to the nearest one that is loaded. The app has to load them
  (`Context.loadSystemFont`), at the regular face's size. Nothing checks that they share its cell width; a family
  that does not would draw misaligned, and a face from another file is a fallback glyph problem as much as a style
  one. No synthetic bold or slant is attempted.
- A block cursor covers the glyph under it. The app can give it some transparency or draw that glyph again in another
  ink over it. A helper that does the second would need to know the cell's text, which the grid does not keep.
- The cursor does not blink. That is time, which the app owns, so it only has to ask for a redraw.
- Underline, strikethrough and reverse video are not styles yet. They are one rectangle or a swap of two colours each, and
  can be added when a class asks for them.

## Mouse and the keyboard in cell terms

`cellAt` and `cellNear` turn a point into a row and a column, which is what a service wants for a click or a drag. The desktop sends a press, the drag (each new cell the held button
enters, kept at the edge by `cellNear` when the pointer leaves the grid) and the release to a service pane. Left to
settle: whether the wheel is sent to the service or scrolls the host's own scrollback, and whether a service may prefer
to hear nothing from a drag that left the grid.

## Scrollback

`scroll` knows nothing about its rows. A terminal-like service will want a history that grows at the bottom and a
position that sticks to the end while new rows arrive, and lets go when the user scrolls up. That is a small policy on
top of `State` (follow the end or not), and is not in it yet.

## Selection and copying

Selecting cells and reading the text under them needs the grid to give back the glyphs of a range of cells, not only
draw them. It depends on where the text lives: with the app, which has the rows, or in the grid. Probably the app.

## Drawing speed

`drawText` puts each glyph down with its own call. That is fine for a guide. A full-screen picture redrawn on every
patch may want a run at a time, or only the rows that changed, with the grid asked to redraw a row range. This is worth
measuring on a real picture before it is designed.

## Text layout stays out

The guide wraps its text to the grid's width (`nextRow`, `Rows`), and a service sends rows already laid out. Wrapping is
the content's concern, so it stays in the guide. If a second content needs wrapping it can be lifted out then.

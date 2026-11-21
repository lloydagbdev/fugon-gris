//! The macOS glyph rasterizer: PLACEHOLDER, not written. It will meet the `Rasterizer` of
//! `rasterizer.zig` (init / deinit, loadFace, releaseFace, metrics, glyphIndex, glyphAdvance, rasterize,
//! freeBitmap, and findFamily / findFallback) with CoreText, through an Objective-C or C shim like
//! `ft_shim.c`, and select it in `rasterizer.zig` next to `is_windows`. Bitmaps are RGB coverage as for
//! the other backends; macOS draws no subpixel text, so it returns grayscale repeated into three channels.

//! EXPERIMENTAL: a framework for prototyping desktop apps on top of gris (docs/ui-design.md).
//!
//! Not part of gris's stable interface and not used by fugon, which depends only on the `gris` module. It may change at any time.
pub const Color = @import("gris").Color;
pub const Rect = @import("gris").Rect;
pub const style = @import("style.zig");
pub const layout = @import("layout.zig");
pub const text = @import("text.zig");
pub const entity = @import("entity.zig");
pub const hit = @import("hit.zig");
pub const element = @import("element.zig");
pub const paint = @import("paint.zig");
pub const app = @import("app.zig");
pub const widgets = @import("widgets.zig");

test {
    _ = style;
    _ = layout;
    _ = text;
    _ = entity;
    _ = hit;
    _ = element;
    _ = paint;
    _ = app;
    _ = widgets;
}

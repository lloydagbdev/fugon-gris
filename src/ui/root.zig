//! EXPERIMENTAL: a framework for prototyping desktop apps on top of gris (docs/ui-design.md).
//!
//! Not part of gris's stable interface and not used by fugon, which depends only on the `gris` module. It may change at any time.
pub const style = @import("style.zig");
pub const layout = @import("layout.zig");

test {
    _ = style;
    _ = layout;
}

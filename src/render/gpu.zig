//! The one place that names a GPU backend. Everything above imports `gpu`, never `gl/`, so Metal (macOS)
//! or Direct3D 11 (Windows) can be added by writing a backend with the same two types and extending the
//! switch below.
//! No runtime dispatch, no interface object: the backend is chosen when the program is compiled.
//!
//! The contract a backend meets:
//!
//!   `Renderer`  begin / end, setClip / clearClip, createTexture / updateTexture / freeTexture, fillRect,
//!               drawLcd, drawCoverage, drawRoundRect, drawSegment, applyOpacity, roundCorners
//!   `Surface`   create(alloc, Native, w, h), destroy, resize, begin / end, setClear, setCapture,
//!               readPixels, describe; a `renderer` field; `opacity` and `corner_radius` applied at the
//!               end of each frame
//!   `Texture`   an opaque handle (do not assume 0 means "none"; the atlas does today, see font/atlas.zig)
//!   `Format`    r8 | rgba8
//!   `Color`     the backend's float colour (`paint.Color` is converted by the canvas)
const builtin = @import("builtin");

const backend = switch (builtin.os.tag) {
    // PLACEHOLDER: the Metal files declare the contract and panic; the macOS window and fonts are
    // missing too (window/cocoa.zig, font/coretext.zig), and `build/gfx.zig` refuses a macOS target
    // until they exist.
    .macos => struct {
        const renderer = @import("metal/renderer.zig");
        const surface = @import("metal/surface.zig");
    },
    else => struct {
        const renderer = @import("gl/renderer.zig");
        const surface = @import("gl/surface.zig");
    },
};

/// The backend renderer: batches quads and draws shapes and text.
pub const Renderer = backend.renderer.Renderer;
/// An opaque backend texture handle.
pub const Texture = backend.renderer.Texture;
/// A texture format: r8 coverage or rgba8 colour.
pub const Format = backend.renderer.Format;
/// The backend float colour; `paint.Color` is converted by the canvas.
pub const Color = backend.renderer.Color;
/// A drawable surface: a window, or an offscreen target when headless.
pub const Surface = backend.surface.Surface;
/// What the surface draws into on this platform.
pub const Native = backend.surface.Native;

test {
    _ = backend.renderer;
    _ = backend.surface;
}

//! The Metal surface: PLACEHOLDER for the macOS backend, not written. The contract is
//! `gpu.zig`'s: a `Surface` wraps a CAMetalLayer (or an offscreen texture for
//! `Native.headless`) and owns a `Renderer`; a frame is `begin` ... draw ... `end`, and
//! `readPixels` reads the last frame back for the headless tests. Every body panics.
const std = @import("std");
const renderer_mod = @import("renderer.zig");

/// The Metal renderer this surface owns.
pub const Renderer = renderer_mod.Renderer;
/// The float RGBA colour used for clearing.
pub const Color = renderer_mod.Color;
/// What this surface draws into: a Cocoa layer or a headless texture.
pub const Native = @import("../../platform/native.zig").Native;

/// Why a Metal surface could not be created or read back.
pub const Error = error{
    /// The window handed over is not one this backend can draw into.
    UnsupportedPlatform,
    /// `readPixels` without `setCapture`, or at a size that is not the last frame's.
    ReadbackUnsupported,
};

/// A drawable Metal surface placeholder: same contract as the GL surface.
pub const Surface = struct {
    renderer: Renderer,
    /// Applied at the end of each frame (the window's translucency and rounded corners).
    opacity: f32 = 1.0,
    corner_radius: f32 = 0,

    /// Heap-allocated: the glyph atlas keeps a pointer to the renderer.
    pub fn create(alloc: std.mem.Allocator, native: Native, w: c_int, h: c_int) !*Surface {
        _ = .{ alloc, native, w, h };
        @panic("TODO: metal");
    }
    pub fn destroy(self: *Surface) void {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn setClear(self: *Surface, color: Color) void {
        _ = .{ self, color };
        @panic("TODO: metal");
    }
    pub fn resize(self: *Surface, w: c_int, h: c_int) void {
        _ = .{ self, w, h };
        @panic("TODO: metal");
    }
    pub fn begin(self: *Surface) bool {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn end(self: *Surface) void {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn setCapture(self: *Surface, on: bool) void {
        _ = .{ self, on };
        @panic("TODO: metal");
    }
    pub fn readPixels(self: *Surface, out: []u8) Error!void {
        _ = .{ self, out };
        @panic("TODO: metal");
    }
    pub fn describe(self: *const Surface, buf: []u8) []const u8 {
        _ = .{ self, buf };
        @panic("TODO: metal");
    }
};

test "the Metal surface declares what the GL surface does" {
    const gl = @import("../gl/surface.zig");
    inline for (comptime std.meta.declarations(gl.Surface)) |d| {
        if (!@hasDecl(Surface, d)) @compileError("metal Surface lacks `" ++ d ++ "`");
    }
}

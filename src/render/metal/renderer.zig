//! The Metal renderer: PLACEHOLDER for the macOS backend, not written. It declares the
//! contract that `gpu.zig` lists, with the same names and signatures as `gl/renderer.zig`, so
//! the day it is written the rest of `gfx` does not change. Every body panics.
//!
//! Plan: a small Objective-C shim (like `font/ft_shim.c`) owns the MTLDevice, command queue
//! and encoders; the MSL shaders are compiled at run time from source
//! (`newLibraryWithSource`), so the build needs no Xcode `metal` tool. Keep the four draw modes
//! of the GL shaders (gray, lcd, rounded_rect, segment) and the visible behaviour: the same
//! coverage falloff and the same text blend. macOS has no subpixel text smoothing since
//! Mojave, so `drawLcd` may have to draw grayscale there.
//!
//! Coordinates are device pixels with the origin at the top left, y down (Metal's fragment
//! position is already y down).
const std = @import("std");

/// A float RGBA colour in the form the Metal shaders will use.
pub const Color = struct { r: f32, g: f32, b: f32, a: f32 = 1.0 };

/// An opaque handle. The GL backend uses a `u32` and `font/atlas.zig` treats 0 as "none";
/// Metal will use a table index and must keep that working, or the atlas stops assuming it
/// (see `gpu.zig`).
pub const Texture = u32;

/// What a texture holds per pixel: one coverage byte, or RGBA.
pub const Format = enum { r8, rgba8 };

/// The Metal renderer placeholder: same contract as the GL renderer.
pub const Renderer = struct {
    pub const coverage_max_w: u32 = 4096;
    pub const coverage_max_h: u32 = 512;

    pub fn init(alloc: std.mem.Allocator) !Renderer {
        _ = alloc;
        @panic("TODO: metal");
    }
    pub fn deinit(self: *Renderer) void {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn begin(self: *Renderer, w: c_int, h: c_int) void {
        _ = .{ self, w, h };
        @panic("TODO: metal");
    }
    pub fn end(self: *Renderer) void {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn setClip(self: *Renderer, x: f32, y: f32, w: f32, h: f32) void {
        _ = .{ self, x, y, w, h };
        @panic("TODO: metal");
    }
    pub fn clearClip(self: *Renderer) void {
        _ = self;
        @panic("TODO: metal");
    }
    pub fn createTexture(self: *Renderer, w: u32, h: u32, format: Format) !Texture {
        _ = .{ self, w, h, format };
        @panic("TODO: metal");
    }
    pub fn updateTexture(
        _: *Renderer,
        tex: Texture,
        x: u32,
        y: u32,
        w: u32,
        h: u32,
        format: Format,
        pixels: [*]const u8,
    ) void {
        _ = .{ tex, x, y, w, h, format, pixels };
        @panic("TODO: metal");
    }
    pub fn freeTexture(_: *Renderer, tex: Texture) void {
        _ = tex;
        @panic("TODO: metal");
    }
    pub fn fillRect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, color: Color) void {
        _ = .{ self, x, y, w, h, color };
        @panic("TODO: metal");
    }
    pub fn drawLcd(
        self: *Renderer,
        tex: Texture,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        uv: [4]f32,
        color: Color,
    ) void {
        _ = .{ self, tex, x, y, w, h, uv, color };
        @panic("TODO: metal");
    }
    pub fn drawCoverage(
        self: *Renderer,
        x: i32,
        y: i32,
        w: u32,
        h: u32,
        pixels: []const u8,
        color: Color,
    ) void {
        _ = .{ self, x, y, w, h, pixels, color };
        @panic("TODO: metal");
    }
    pub fn drawRoundRect(
        self: *Renderer,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        border: f32,
        color: Color,
    ) void {
        _ = .{ self, x, y, w, h, radius, border, color };
        @panic("TODO: metal");
    }
    pub fn drawSegment(
        self: *Renderer,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        width: f32,
        round_caps: bool,
        color: Color,
    ) void {
        _ = .{ self, x0, y0, x1, y1, width, round_caps, color };
        @panic("TODO: metal");
    }
    pub fn applyOpacity(self: *Renderer, opacity: f32) void {
        _ = .{ self, opacity };
        @panic("TODO: metal");
    }
    pub fn roundCorners(self: *Renderer, radius: f32) void {
        _ = .{ self, radius };
        @panic("TODO: metal");
    }
};

test "the Metal renderer declares what the GL renderer does, so the backends stay interchangeable" {
    const gl = @import("../gl/renderer.zig");
    inline for (comptime std.meta.declarations(gl.Renderer)) |d| {
        if (!@hasDecl(Renderer, d)) @compileError("metal Renderer lacks `" ++ d ++ "`");
    }
    inline for (.{ "Color", "Texture", "Format" }) |name| {
        if (!@hasDecl(@This(), name)) @compileError("metal renderer lacks `" ++ name ++ "`");
    }
}

//! A window icon: RGBA pixels at one or more sizes, and the conversions each platform needs.
//! Pure (no window system), so the conversions are tested without one.
const std = @import("std");

/// One size of an icon: `rgba` is `w * h * 4` bytes, row by row from the top, straight (not premultiplied) alpha.
pub const Icon = struct {
    w: u32,
    h: u32,
    rgba: []const u8,

    /// Whether the pixel data matches the size and the size is one a window system takes (non-zero, at most `max_side`).
    pub fn valid(i: Icon) bool {
        if (i.w == 0 or i.h == 0 or i.w > max_side or i.h > max_side) return false;
        return i.rgba.len == @as(usize, i.w) * i.h * 4;
    }
};

/// The most a side of an icon may be: bigger is refused (an icon is a few dozen to a few hundred pixels; the limit keeps a bad size from
/// asking for gigabytes).
pub const max_side = 1024;

/// The valid icon whose width is nearest `want` (ties go to the bigger one: scaling down is kinder than scaling up); null when none is valid.
pub fn pick(icons: []const Icon, want: u32) ?Icon {
    var best: ?Icon = null;
    for (icons) |i| {
        if (!i.valid()) continue;
        const b = best orelse {
            best = i;
            continue;
        };
        const di = if (i.w > want) i.w - want else want - i.w;
        const db = if (b.w > want) b.w - want else want - b.w;
        if (di < db or (di == db and i.w > b.w)) best = i;
    }
    return best;
}

/// X11's `_NET_WM_ICON`: for each valid icon, width, height and one ARGB word per pixel (straight alpha), as the property's 32-bit items.
/// The caller frees the result.
pub fn netWmIcon(gpa: std.mem.Allocator, icons: []const Icon) std.mem.Allocator.Error![]u32 {
    var n: usize = 0;
    for (icons) |i| {
        if (i.valid()) n += 2 + @as(usize, i.w) * i.h;
    }
    const out = try gpa.alloc(u32, n);
    var at: usize = 0;
    for (icons) |i| {
        if (!i.valid()) continue;
        out[at] = i.w;
        out[at + 1] = i.h;
        at += 2;
        var p: usize = 0;
        while (p < @as(usize, i.w) * i.h) : (p += 1) {
            const r: u32 = i.rgba[p * 4];
            const g: u32 = i.rgba[p * 4 + 1];
            const b: u32 = i.rgba[p * 4 + 2];
            const a: u32 = i.rgba[p * 4 + 3];
            out[at + p] = (a << 24) | (r << 16) | (g << 8) | b;
        }
        at += @as(usize, i.w) * i.h;
    }
    return out;
}

/// Windows wants the colour bits as BGRA, rows from the top for `CreateIcon`'s XOR mask: the same pixels with red and blue swapped.
/// The caller frees the result.
pub fn bgra(gpa: std.mem.Allocator, icon: Icon) std.mem.Allocator.Error![]u8 {
    const out = try gpa.alloc(u8, icon.rgba.len);
    var p: usize = 0;
    while (p + 3 < icon.rgba.len) : (p += 4) {
        out[p] = icon.rgba[p + 2];
        out[p + 1] = icon.rgba[p + 1];
        out[p + 2] = icon.rgba[p];
        out[p + 3] = icon.rgba[p + 3];
    }
    return out;
}

const t = std.testing;

test "pick: the nearest width, the bigger one on a tie, and nothing from invalid icons" {
    const px16 = std.mem.zeroes([16 * 16 * 4]u8);
    const px32 = std.mem.zeroes([32 * 32 * 4]u8);
    const px64 = std.mem.zeroes([64 * 64 * 4]u8);
    const set = [_]Icon{
        .{ .w = 16, .h = 16, .rgba = &px16 },
        .{ .w = 64, .h = 64, .rgba = &px64 },
        .{ .w = 32, .h = 32, .rgba = &px32 },
    };
    try t.expectEqual(@as(u32, 16), pick(&set, 16).?.w);
    try t.expectEqual(@as(u32, 32), pick(&set, 32).?.w);
    try t.expectEqual(@as(u32, 64), pick(&set, 100).?.w);
    try t.expectEqual(@as(u32, 32), pick(&set, 24).?.w); // 16 and 32 are both 8 away: the bigger
    const bad = [_]Icon{ .{ .w = 16, .h = 16, .rgba = px16[0..10] }, .{ .w = 0, .h = 4, .rgba = &.{} }, .{ .w = 2000, .h = 1, .rgba = &.{} } };
    try t.expect(pick(&bad, 16) == null);
    try t.expect(pick(&.{}, 16) == null);
}

test "netWmIcon: size words then ARGB pixels; invalid icons are left out" {
    const px = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 }; // 2x1: (r1 g2 b3 a4) (r5 g6 b7 a8)
    const set = [_]Icon{ .{ .w = 2, .h = 1, .rgba = &px }, .{ .w = 3, .h = 3, .rgba = px[0..4] } };
    const out = try netWmIcon(t.allocator, &set);
    defer t.allocator.free(out);
    try t.expectEqualSlices(u32, &.{ 2, 1, 0x04010203, 0x08050607 }, out);
}

test "bgra swaps red and blue and keeps green and alpha" {
    const px = [_]u8{ 1, 2, 3, 4 };
    const out = try bgra(t.allocator, .{ .w = 1, .h = 1, .rgba = &px });
    defer t.allocator.free(out);
    try t.expectEqualSlices(u8, &.{ 3, 2, 1, 4 }, out);
}

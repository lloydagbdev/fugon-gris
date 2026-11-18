//! Word wrapping, pure: the caller supplies how wide a run of bytes is (a `Font.measure` in the app, a fake in tests).
//!
//! EXPERIMENTAL (see docs/ui-design.md). Text is bytes: any input is accepted, invalid UTF-8 included (each byte of an
//! invalid sequence counts as one unit), and no input panics.
//!
//! Rules:
//! - `\n` always ends a line. A trailing `\n` is followed by an empty line. The empty string is one empty line.
//! - With `max_width == null` only `\n` breaks lines.
//! - Otherwise lines break at spaces (' '): the space where a line breaks, and any run of spaces after it, belongs to
//!   no line (the next line starts at the next non-space) and is not counted in the line's width. Spaces elsewhere count.
//! - A word wider than `max_width` is split between codepoints; every line holds at least one codepoint, so wrapping
//!   always makes progress, even for a `max_width` smaller than one character.
//! - `Line.start..Line.end` are byte offsets into the input, never splitting a valid UTF-8 sequence; lines are in order and do not overlap.
const std = @import("std");

/// How wide `s` is on one line, in logical pixels.
pub const Measurer = struct {
    ctx: ?*anyopaque = null,
    width: *const fn (ctx: ?*anyopaque, s: []const u8) f32,

    pub fn measure(m: Measurer, s: []const u8) f32 {
        return m.width(m.ctx, s);
    }
};

pub const Line = struct {
    start: usize,
    /// Exclusive; excludes the `\n` and the spaces a wrap swallowed.
    end: usize,
    width: f32,
};

/// Appends the lines of `s` to `out`.
pub fn wrap(gpa: std.mem.Allocator, m: Measurer, s: []const u8, max_width: ?f32, out: *std.ArrayList(Line)) !void {
    _ = gpa;
    _ = m;
    _ = s;
    _ = max_width;
    _ = out;
    @panic("TODO");
}

pub const Extent = struct { w: f32, h: f32 };

/// The widest line, and `lines.len * line_height`.
pub fn extent(lines: []const Line, line_height: f32) Extent {
    _ = lines;
    _ = line_height;
    @panic("TODO");
}

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;

/// 10 pixels per codepoint (per byte for invalid sequences, which is what the fuzz test only needs to be consistent about).
fn fakeWidth(_: ?*anyopaque, s: []const u8) f32 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (i + len <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + len])) i += len else i += 1;
        n += 1;
    }
    return @as(f32, @floatFromInt(n)) * 10;
}

const fake: Measurer = .{ .width = fakeWidth };

fn expectLines(s: []const u8, max: ?f32, want: []const [2]usize) !void {
    var out: std.ArrayList(Line) = .empty;
    defer out.deinit(testing.allocator);
    try wrap(testing.allocator, fake, s, max, &out);
    try testing.expectEqual(want.len, out.items.len);
    for (want, out.items) |w, got| {
        try testing.expectEqual(w[0], got.start);
        try testing.expectEqual(w[1], got.end);
        try testing.expectApproxEqAbs(fakeWidth(null, s[got.start..got.end]), got.width, 0.01);
    }
}

test "no max width: one line" {
    try expectLines("hello", null, &.{.{ 0, 5 }});
}

test "empty string is one empty line" {
    try expectLines("", 100, &.{.{ 0, 0 }});
    try expectLines("", null, &.{.{ 0, 0 }});
}

test "wraps at the space and drops it" {
    try expectLines("hello world", 60, &.{ .{ 0, 5 }, .{ 6, 11 } });
}

test "fills a line with as many words as fit" {
    try expectLines("a b c d", 35, &.{ .{ 0, 3 }, .{ 4, 7 } });
}

test "a run of spaces at a break belongs to no line" {
    try expectLines("a  b", 25, &.{ .{ 0, 1 }, .{ 3, 4 } });
}

test "newline always breaks, even without a max width" {
    try expectLines("ab\ncd", null, &.{ .{ 0, 2 }, .{ 3, 5 } });
    try expectLines("ab\ncd", 1000, &.{ .{ 0, 2 }, .{ 3, 5 } });
}

test "a trailing newline is followed by an empty line" {
    try expectLines("ab\n", 100, &.{ .{ 0, 2 }, .{ 3, 3 } });
}

test "a word wider than the line is split between codepoints" {
    try expectLines("abcdefghij", 35, &.{ .{ 0, 3 }, .{ 3, 6 }, .{ 6, 9 }, .{ 9, 10 } });
}

test "a max width smaller than one character still makes progress" {
    try expectLines("abc", 5, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 } });
}

test "multibyte codepoints are never split and count once" {
    // "héllo wörld": é and ö are 2 bytes each.
    try expectLines("h\xc3\xa9llo w\xc3\xb6rld", 60, &.{ .{ 0, 6 }, .{ 7, 13 } });
    try expectLines("\xc3\xa9\xc3\xa9\xc3\xa9", 25, &.{ .{ 0, 4 }, .{ 4, 6 } });
}

test "invalid UTF-8 is accepted" {
    var out: std.ArrayList(Line) = .empty;
    defer out.deinit(testing.allocator);
    try wrap(testing.allocator, fake, "\xff\xfeab \xc3", 25, &out);
    try testing.expect(out.items.len >= 1);
}

test "extent is the widest line and the lines' height" {
    const lines = [_]Line{ .{ .start = 0, .end = 3, .width = 30 }, .{ .start = 4, .end = 9, .width = 50 } };
    const e = extent(&lines, 20);
    try testing.expectApproxEqAbs(@as(f32, 50), e.w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 40), e.h, 0.01);
    const none = extent(&.{}, 20);
    try testing.expectEqual(@as(f32, 0), none.h);
}

test "any bytes: lines are ordered, disjoint, make progress and fit (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("text fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    const alphabet = "ab c\n\xc3\xa9\xff \x00";
    for (0..300) |_| {
        var buf: [64]u8 = undefined;
        const n = rnd.uintLessThan(usize, buf.len);
        for (buf[0..n]) |*b| b.* = alphabet[rnd.uintLessThan(usize, alphabet.len)];
        const max: ?f32 = if (rnd.boolean()) null else rnd.float(f32) * 120;
        var out: std.ArrayList(Line) = .empty;
        defer out.deinit(testing.allocator);
        try wrap(testing.allocator, fake, buf[0..n], max, &out);
        try testing.expect(out.items.len >= 1);
        var prev_end: usize = 0;
        for (out.items, 0..) |l, i| {
            try testing.expect(l.start >= prev_end and l.end >= l.start and l.end <= n);
            if (i > 0) try testing.expect(l.start > out.items[i - 1].start or l.end == l.start);
            prev_end = l.end;
            try testing.expect(std.math.isFinite(l.width) and l.width >= 0);
        }
    }
}

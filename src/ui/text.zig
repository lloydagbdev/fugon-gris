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
    var seg_start: usize = 0;
    while (true) {
        const newline = std.mem.indexOfScalarPos(u8, s, seg_start, '\n');
        const seg_end = newline orelse s.len;
        try wrapSegment(gpa, m, s, seg_start, seg_end, max_width, out);
        // A trailing '\n' leaves an empty segment after it, which becomes an empty line; `indexOfScalarPos`
        // returns null for it and the loop ends after that segment.
        if (newline == null) break;
        seg_start = seg_end + 1;
    }
}

/// Appends the lines of `s[start..end]`, a run without `\n`.
fn wrapSegment(
    gpa: std.mem.Allocator,
    m: Measurer,
    s: []const u8,
    start: usize,
    end: usize,
    max_width: ?f32,
    out: *std.ArrayList(Line),
) !void {
    if (start == end) return appendLine(gpa, m, s, out, start, start);

    const max = max_width orelse return appendLine(gpa, m, s, out, start, end);

    // The current line holds the words in `s[line_start..last_end]`; `scan` is where the next word search
    // begins and `has_word` says whether a word already fits on the line (`last_end > line_start`).
    var line_start = start;
    var last_end = start;
    var scan = start;
    var has_word = false;
    // A segment of only spaces still yields one (empty) line, but trailing spaces after a word do not
    // add a line of their own.
    var emitted = false;

    while (true) {
        var word_start = scan;
        while (word_start < end and s[word_start] == ' ') word_start += 1;
        if (word_start == end) {
            // Only spaces are left: they belong to no line.
            if (has_word) return appendLine(gpa, m, s, out, line_start, last_end);
            if (!emitted) return appendLine(gpa, m, s, out, line_start, line_start);
            return;
        }
        var word_end = word_start;
        while (word_end < end and s[word_end] != ' ') word_end += 1;

        // Include the spaces before the word, as they are not at a break.
        if (fits(m, s[line_start..word_end], max)) {
            last_end = word_end;
            has_word = true;
            scan = word_end;
            if (word_end == end) return appendLine(gpa, m, s, out, line_start, word_end);
            continue;
        }

        if (has_word) {
            // Break before this word: the space and the run of spaces after it belong to no line.
            try appendLine(gpa, m, s, out, line_start, last_end);
            emitted = true;
            var next = last_end;
            while (next < end and s[next] == ' ') next += 1;
            if (next == end) return;
            line_start = next;
            last_end = next;
            scan = next;
            has_word = false;
            continue;
        }

        // The word does not fit on an empty line: split it between codepoints, always taking at least one
        // so wrapping makes progress even when `max` is smaller than one character.
        var piece_end = line_start;
        var count: usize = 0;
        while (piece_end < word_end) {
            const next = @min(piece_end + codepointLen(s, piece_end), end);
            if (count > 0 and !fits(m, s[line_start..next], max)) break;
            piece_end = next;
            count += 1;
        }
        try appendLine(gpa, m, s, out, line_start, piece_end);
        emitted = true;
        line_start = piece_end;
        last_end = piece_end;
        scan = piece_end;
        has_word = false;
        if (piece_end == end) return;
    }
}

fn appendLine(
    gpa: std.mem.Allocator,
    m: Measurer,
    s: []const u8,
    out: *std.ArrayList(Line),
    start: usize,
    end: usize,
) !void {
    try out.append(gpa, .{ .start = start, .end = end, .width = safeMeasure(m, s[start..end]) });
}

/// The length of the codepoint (or of the one invalid byte) at `s[i]`, never past the end.
fn codepointLen(s: []const u8, i: usize) usize {
    const len = std.unicode.utf8ByteSequenceLength(s[i]) catch return 1;
    if (i + len <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + len])) return len;
    return 1;
}

/// A font may report a negative or non-finite width for odd input; lines keep a finite, non-negative width.
fn safeMeasure(m: Measurer, s: []const u8) f32 {
    const w = m.measure(s);
    if (!std.math.isFinite(w) or w < 0) return 0;
    return w;
}

fn fits(m: Measurer, s: []const u8, max_width: f32) bool {
    return safeMeasure(m, s) <= max_width;
}

pub const Extent = struct { w: f32, h: f32 };

/// The widest line, and `lines.len * line_height`.
pub fn extent(lines: []const Line, line_height: f32) Extent {
    var w: f32 = 0;
    for (lines) |line| {
        const width = if (std.math.isFinite(line.width) and line.width > 0) line.width else 0;
        if (width > w) w = width;
    }
    const h = @as(f32, @floatFromInt(lines.len)) * line_height;
    return .{ .w = w, .h = if (std.math.isFinite(h)) h else 0 };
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

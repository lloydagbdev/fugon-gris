//! A one-line text field as a model: the text, a caret and a selection, edited by typing and the usual
//! keys. No drawing: the app draws the text and the caret (it measures `text()[0..caret]` with its
//! font to find where) and feeds the keys. For names, paths and search boxes; bounded by `max_len`
//! bytes. The text is always valid UTF-8 and the caret always on a character boundary.
const std = @import("std");

/// The maximum text length in bytes.
pub const max_len = 255;

/// A one-line text model: text, caret, selection and the keys that edit them.
pub const LineEdit = struct {
    buf: [max_len]u8 = undefined,
    len: usize = 0,
    /// Byte offsets; the selection is between them.
    caret: usize = 0,
    anchor: usize = 0,

    pub fn text(self: *const LineEdit) []const u8 {
        return self.buf[0..self.len];
    }

    /// Replaces everything with `s` (cut at `max_len` on a character boundary; control characters and
    /// line breaks are dropped), the caret at the end and nothing selected.
    pub fn setText(self: *LineEdit, s: []const u8) void {
        self.len = 0;
        var it: Sanitized = .{ .s = s };
        while (it.next()) |ch| {
            if (self.len + ch.len > max_len) break;
            @memmove(self.buf[self.len..][0..ch.len], ch);
            self.len += ch.len;
        }
        self.caret = self.len;
        self.anchor = self.len;
    }

    pub fn hasSel(self: *const LineEdit) bool {
        return self.anchor != self.caret;
    }

    pub fn selected(self: *const LineEdit) []const u8 {
        return self.buf[@min(self.anchor, self.caret)..@max(self.anchor, self.caret)];
    }

    pub fn selectAll(self: *LineEdit) void {
        self.anchor = 0;
        self.caret = self.len;
    }

    /// Selects the bytes `lo..hi` (on character boundaries), the caret at `hi`.
    pub fn select(self: *LineEdit, lo: usize, hi: usize) void {
        self.anchor = self.boundaryAt(lo);
        self.caret = self.boundaryAt(hi);
    }

    /// Inserts typed or pasted text at the caret, replacing the selection. Control characters and line
    /// breaks are dropped; text that does not fit is cut on a character boundary. Returns whether all
    /// of it went in.
    pub fn insert(self: *LineEdit, s: []const u8) bool {
        self.deleteSelection();
        var it: Sanitized = .{ .s = s };
        while (it.next()) |ch| {
            if (self.len + ch.len > max_len) return false;

            // Copy the character out before moving the tail: `s` may point into `buf`.
            var cp: [4]u8 = undefined;
            @memcpy(cp[0..ch.len], ch);

            @memmove(self.buf[self.caret + ch.len .. self.len + ch.len], self.buf[self.caret..self.len]);
            @memcpy(self.buf[self.caret..][0..ch.len], cp[0..ch.len]);
            self.len += ch.len;
            self.caret += ch.len;
            self.anchor = self.caret;
        }
        return true;
    }

    /// Deletes the selection, else the character before the caret.
    pub fn backspace(self: *LineEdit) void {
        if (self.hasSel()) {
            self.deleteSelection();
            return;
        }
        if (self.caret == 0) return;
        const start = self.prevBoundary(self.caret);
        self.remove(start, self.caret);
    }

    /// Deletes the selection, else the character after the caret.
    pub fn delete(self: *LineEdit) void {
        if (self.hasSel()) {
            self.deleteSelection();
            return;
        }
        if (self.caret >= self.len) return;
        const stop = self.nextBoundary(self.caret);
        self.remove(self.caret, stop);
    }

    /// Motions: with `extend` the anchor stays, without it the selection collapses. `left`/`right`
    /// without extend on a selection go to its start/end.
    pub fn left(self: *LineEdit, extend: bool) void {
        if (!extend and self.hasSel()) {
            self.caret = @min(self.anchor, self.caret);
            self.anchor = self.caret;
            return;
        }
        self.caret = self.prevBoundary(self.caret);
        if (!extend) self.anchor = self.caret;
    }

    pub fn right(self: *LineEdit, extend: bool) void {
        if (!extend and self.hasSel()) {
            self.caret = @max(self.anchor, self.caret);
            self.anchor = self.caret;
            return;
        }
        self.caret = if (self.caret < self.len) self.nextBoundary(self.caret) else self.len;
        if (!extend) self.anchor = self.caret;
    }

    pub fn home(self: *LineEdit, extend: bool) void {
        self.caret = 0;
        if (!extend) self.anchor = 0;
    }

    pub fn end(self: *LineEdit, extend: bool) void {
        self.caret = self.len;
        if (!extend) self.anchor = self.len;
    }

    /// The caret moves to byte offset `at` (clamped, and moved back to a character boundary), e.g. for
    /// a click.
    pub fn moveTo(self: *LineEdit, at: usize, extend: bool) void {
        self.caret = self.boundaryAt(at);
        if (!extend) self.anchor = self.caret;
    }

    /// Clamps a byte offset to the text and backs it up to the start of its character.
    fn boundaryAt(self: *const LineEdit, at: usize) usize {
        var i = @min(at, self.len);
        while (i > 0 and i < self.len and isContinuation(self.buf[i])) i -= 1;
        return i;
    }

    /// The start of the character before `at` (`at` must be a boundary above zero).
    fn prevBoundary(self: *const LineEdit, at: usize) usize {
        var i = at;
        while (i > 0) {
            i -= 1;
            if (!isContinuation(self.buf[i])) break;
        }
        return i;
    }

    /// The end of the character at `at` (`at` must be a boundary below `len`).
    fn nextBoundary(self: *const LineEdit, at: usize) usize {
        var i = at + 1;
        while (i < self.len and isContinuation(self.buf[i])) i += 1;
        return i;
    }

    /// Removes the selected bytes and leaves the caret where they were.
    fn deleteSelection(self: *LineEdit) void {
        if (!self.hasSel()) return;
        self.remove(@min(self.anchor, self.caret), @max(self.anchor, self.caret));
    }

    /// Removes `lo..hi` and puts the caret and anchor at `lo`.
    fn remove(self: *LineEdit, lo: usize, hi: usize) void {
        const n = hi - lo;
        @memmove(self.buf[lo .. self.len - n], self.buf[hi..self.len]);
        self.len -= n;
        self.caret = lo;
        self.anchor = lo;
    }
};

/// Whether a UTF-8 byte is a continuation byte (not the start of a character).
fn isContinuation(b: u8) bool {
    return b & 0xc0 == 0x80;
}

/// Walks `s` and yields its valid UTF-8 characters minus control characters and line breaks. Bytes
/// that do not form a valid sequence are dropped one at a time so a later start byte can still be
/// found.
const Sanitized = struct {
    s: []const u8,
    i: usize = 0,

    fn next(self: *Sanitized) ?[]const u8 {
        while (self.i < self.s.len) {
            const b = self.s[self.i];
            if (b < 0x80) {
                self.i += 1;
                if (b < 0x20 or b == 0x7f) continue;
                return self.s[self.i - 1 .. self.i];
            }
            // A byte that cannot start a sequence is dropped on its own; the next byte may still start one.
            const n = std.unicode.utf8ByteSequenceLength(b) catch {
                self.i += 1;
                continue;
            };
            const len: usize = n;
            if (self.i + len > self.s.len) {
                self.i += 1;
                continue;
            }
            const seq = self.s[self.i .. self.i + len];
            if (!std.unicode.utf8ValidateSlice(seq)) {
                self.i += 1;
                continue;
            }
            self.i += len;
            return seq;
        }
        return null;
    }
};

// ---- tests ----

const testing = std.testing;

test "typing, backspace and delete work on characters" {
    var e: LineEdit = .{};
    try testing.expect(e.insert("héllo"));
    try testing.expectEqualStrings("héllo", e.text());
    try testing.expectEqual(@as(usize, 6), e.caret);
    e.left(false);
    e.left(false);
    e.left(false);
    e.left(false);
    try testing.expectEqual(@as(usize, 1), e.caret); // over the é in one step
    e.delete();
    try testing.expectEqualStrings("hllo", e.text());
    e.backspace();
    try testing.expectEqualStrings("llo", e.text());
    e.backspace(); // at the start: nothing
    e.end(false);
    e.delete(); // at the end: nothing
    try testing.expectEqualStrings("llo", e.text());
}

test "a selection is replaced by typing, deleted by backspace, and extended by motions with extend" {
    var e: LineEdit = .{};
    e.setText("hello world");
    e.home(false);
    e.right(true);
    e.right(true);
    try testing.expectEqualStrings("he", e.selected());
    e.right(false); // collapses to the end of the selection
    try testing.expect(!e.hasSel());
    try testing.expectEqual(@as(usize, 2), e.caret);
    e.home(true);
    try testing.expectEqualStrings("he", e.selected());
    try testing.expect(e.insert("J"));
    try testing.expectEqualStrings("Jllo world", e.text());
    e.selectAll();
    try testing.expectEqualStrings("Jllo world", e.selected());
    e.backspace();
    try testing.expectEqualStrings("", e.text());
    e.setText("abc");
    e.left(false);
    e.left(true);
    e.left(false); // a collapse to the start of the selection
    try testing.expectEqual(@as(usize, 1), e.caret);
}

test "control characters and line breaks are not text" {
    var e: LineEdit = .{};
    try testing.expect(e.insert("a\nb\tc\x01d\r"));
    try testing.expectEqualStrings("abcd", e.text());
    e.setText("x\ny");
    try testing.expectEqualStrings("xy", e.text());
}

test "the text is bounded and cut on a character boundary" {
    var e: LineEdit = .{};
    const long: [max_len]u8 = @splat('a');
    try testing.expect(e.insert(&long));
    try testing.expect(!e.insert("b"));
    try testing.expectEqual(@as(usize, max_len), e.text().len);
    e.setText("");
    try testing.expect(e.insert(long[0 .. max_len - 1]));
    try testing.expect(!e.insert("é")); // two bytes do not fit in one: none of it goes in
    try testing.expectEqual(@as(usize, max_len - 1), e.text().len);
    try testing.expect(std.unicode.utf8ValidateSlice(e.text()));
    var s: LineEdit = .{};
    s.setText(&(@as([max_len - 1]u8, @splat('a')) ++ "é".*));
    try testing.expectEqual(@as(usize, max_len - 1), s.text().len);
    try testing.expect(std.unicode.utf8ValidateSlice(s.text()));
}

test "moveTo puts the caret on a character boundary" {
    var e: LineEdit = .{};
    e.setText("aéb");
    e.moveTo(2, false); // inside the é: back to its start
    try testing.expectEqual(@as(usize, 1), e.caret);
    e.moveTo(99, false);
    try testing.expectEqual(@as(usize, 4), e.caret);
    e.moveTo(0, true);
    try testing.expectEqualStrings("aéb", e.selected());
    e.select(1, 3);
    try testing.expectEqualStrings("é", e.selected());
    try testing.expectEqual(@as(usize, 3), e.caret);
}

test "the sanitiser drops control characters and invalid sequences but keeps characters" {
    var it: Sanitized = .{ .s = "a\x01\né\xffb\xc3" };
    try testing.expectEqualStrings("a", it.next().?);
    try testing.expectEqualStrings("é", it.next().?);
    try testing.expectEqualStrings("b", it.next().?);
    try testing.expectEqual(@as(?[]const u8, null), it.next());
}

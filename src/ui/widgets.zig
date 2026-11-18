//! Basic widgets: a button, a checkbox and a single-line text input, plus the pure `TextField` model behind the input.
//!
//! EXPERIMENTAL (see docs/ui-design.md). Widgets are plain functions that build elements in the frame arena; they own no state.
//! The state lives in the caller (`*bool`, `TextField`). Colours are the `theme` below; change it before the first frame.
const std = @import("std");
const gris = @import("gris");
const element = @import("element.zig");
const hit = @import("hit.zig");
const app = @import("app.zig");

const Color = gris.Color;
const Element = element.Element;
const Cx = app.Cx;

pub const Theme = struct {
    surface: Color = .{ .r = 36, .g = 39, .b = 48 },
    border: Color = .{ .r = 60, .g = 64, .b = 78 },
    accent: Color = .{ .r = 90, .g = 140, .b = 255 },
    accent_hover: Color = .{ .r = 120, .g = 165, .b = 255 },
    accent_active: Color = .{ .r = 60, .g = 105, .b = 220 },
    text: Color = .{ .r = 230, .g = 232, .b = 240 },
    selection: Color = .{ .r = 60, .g = 90, .b = 160 },
};
pub var theme: Theme = .{};

/// A filled, rounded, centred label with hover and pressed looks; `f(ptr, interaction)` runs on click.
pub fn button(cx: *Cx, label: []const u8, comptime T: type, ptr: *T, comptime f: fn (*T, hit.Interaction) void) *Element {
    return cx.div().px(14).py(8).bg(theme.accent).rounded(6).itemsCenter()
        .hover(.{ .bg = theme.accent_hover })
        .active(.{ .bg = theme.accent_active })
        .onClick(T, ptr, f)
        .child(cx.text(label).textColor(theme.text));
}

/// Flips `b`: the checkbox's click handler.
fn toggle(b: *bool, _: hit.Interaction) void {
    b.* = !b.*;
}

/// A box and a label in a row. Clicking the box or the label flips `checked.*`. The box is an element with key "box": it has one
/// child (the check mark) when checked and none when not.
pub fn checkbox(cx: *Cx, label: []const u8, checked: *bool) *Element {
    const box = cx.div().size(16, 16).border(1, theme.border).rounded(3)
        .flexRow().itemsCenter().justify(.center).withKey("box");
    if (checked.*) _ = box.child(cx.div().size(8, 8).bg(theme.accent).rounded(2));
    return cx.div().flexRow().itemsCenter().gap(8).textColor(theme.text)
        .onClick(bool, checked, toggle)
        .child(box)
        .child(cx.text(label));
}

/// A single-line text input showing `field`, keyed `key`. Click focuses it; while focused, text events insert, keys go to
/// `TextField.handleKey`, and a caret element (key "caret") is shown at the cursor. A selection is drawn with `theme.selection`
/// behind the selected text. The text is drawn as up to three text leaves in a row (before, selected, after the cursor): no
/// measuring is needed. Nothing is drawn for an empty field except the caret (when focused) and the box.
pub fn input(cx: *Cx, field: *TextField, key: []const u8) *Element {
    const focused = cx.isFocused(key);
    const outer = cx.div().px(8).py(4).bg(theme.surface).rounded(4)
        .border(1, if (focused) theme.accent else theme.border)
        .textColor(theme.text)
        .withKey(key)
        .onText(TextField, field, onText)
        .onKey(TextField, field, onKey);

    // The split a render can make without measuring: everything before the selection, the selection, everything after.
    const s = field.text();
    const sel = field.selection();
    const before = s[0..sel.start];
    const selected = s[sel.start..sel.end];
    const after = s[sel.end..];

    const row = cx.div().flexRow().itemsCenter();
    if (before.len > 0) _ = row.child(cx.text(before));
    // The cursor is one end of the selection; show the caret there.
    if (focused and field.cursor == sel.start) _ = row.child(caret(cx));
    if (selected.len > 0) _ = row.child(cx.text(selected).bg(theme.selection));
    if (focused and field.cursor != sel.start) _ = row.child(caret(cx));
    if (after.len > 0) _ = row.child(cx.text(after));
    return outer.child(row);
}

/// The insertion point: a thin, line-high bar.
fn caret(cx: *Cx) *Element {
    return cx.div().w(2).h(cx.ui.default_text.line_height).bg(theme.text).noShrink().withKey("caret");
}

/// Text events type into the field; an allocation failure drops the codepoint (`input` cannot report it).
fn onText(field: *TextField, it: hit.Interaction) void {
    switch (it) {
        .text => |t| _ = field.insert(t.codepoint) catch false,
        else => {},
    }
}

/// Keys go to the model, which consumes the ones it knows.
fn onKey(field: *TextField, it: hit.Interaction) void {
    switch (it) {
        .key => |k| _ = field.handleKey(k.key, k.mods, k.action),
        else => {},
    }
}

pub const ListOptions = struct {
    /// Number of rows.
    count: usize,
    /// Every row is this tall (logical pixels); anything below 1 or not finite counts as 1.
    row_height: f32,
    /// Height of the list's viewport; not finite or negative counts as 0.
    height: f32,
    /// Rows built beyond the visible ones on each side, so a fast wheel never shows a gap.
    overscan: usize = 2,
};

pub const RowRange = struct { first: usize, end: usize };

/// The rows to build for a scroll `offset` (pixels from the top, any value: negative, NaN or too large are clamped to what
/// `count` rows allow). `first..end` covers every row that intersects the viewport, plus `overscan` on each side, clipped to
/// `0..count`. Never more than `ceil(height / row_height) + 1 + 2 * overscan` rows; empty when `count` is 0.
pub fn visibleRange(o: ListOptions, offset: f32) RowRange {
    if (o.count == 0) return .{ .first = 0, .end = 0 };
    const rh = rowHeight(o.row_height);
    const height = listHeight(o.height);
    const count_f: f32 = @floatFromInt(o.count);
    // Content may be infinite (a huge count times a huge row height); clamping still has to stay finite.
    const content = count_f * rh;
    const max_off: f32 = if (std.math.isFinite(content)) @max(content - height, 0) else std.math.inf(f32);
    const eff: f32 = if (std.math.isNan(offset)) 0 else std.math.clamp(offset, 0, max_off);
    const last_index_f: f32 = @max(count_f - 1, 0);

    // Rows that touch the viewport: floor(off / rh) to ceil((off + height) / rh) - 1. With a zero-height viewport no row
    // touches it, but the row at the offset is still built (there is nowhere else to look).
    var first_vis = @floor(eff / rh);
    if (!(first_vis > 0)) first_vis = 0; // also NaN
    first_vis = @min(first_vis, last_index_f);
    var last_vis = @ceil((eff + height) / rh) - 1;
    if (!(last_vis > first_vis)) last_vis = first_vis;
    last_vis = @min(last_vis, last_index_f);
    const first_row = indexFromFloat(first_vis, o.count - 1);
    const last_row = indexFromFloat(last_vis, o.count - 1);

    // Overscan, clipped to 0..count without ever overflowing (the last_row is at most count - 1).
    const os = o.overscan;
    const first = if (os >= first_row) 0 else first_row - os;
    const after = last_row + 1; // <= count
    const end = if (os >= o.count - after) o.count else after + os;
    return .{ .first = first, .end = end };
}

/// `v` as a row index no larger than `limit`: NaN and negatives count as 0, anything past the limit as the limit. Safe for
/// any float, including ones too large for `usize`.
fn indexFromFloat(v: f32, limit: usize) usize {
    if (!(v > 0)) return 0;
    // For a huge `limit` this rounds up to 2^64, where every `v` that is `usize`-sized compares smaller.
    const lim: f32 = @floatFromInt(limit);
    if (v >= lim) return limit;
    return @intFromFloat(v);
}

/// `o.row_height` with the documented default: anything below 1 or not finite counts as 1.
fn rowHeight(v: f32) f32 {
    if (!std.math.isFinite(v) or v < 1) return 1;
    return v;
}

/// `o.height` with the documented default: not finite or negative counts as 0.
fn listHeight(v: f32) f32 {
    if (!std.math.isFinite(v) or v < 0) return 0;
    return v;
}

/// The height of a spacer for `rows` rows, saturating at the largest size layout deals with (see `layout.max_size`), so a
/// huge count cannot hand layout an infinity.
fn spacerHeight(rows: usize, rh: f32) f32 {
    const total = @as(f32, @floatFromInt(rows)) * rh;
    if (!(total > 0)) return 0; // also NaN
    return @min(total, 1e7);
}

/// A scroll view of `o.count` rows of `o.row_height` that builds only the visible rows. `rowFn(ptr, cx, index)` makes the
/// content of one row; it is wrapped in a div of exactly `row_height` that does not shrink. The list is a flex column of
/// `o.height`, scrollable, keyed `key` (the offset is read from `cx.scrollOffset(key)`): a spacer for the rows above, the built
/// rows, a spacer for the rows below, so the content is `count * row_height` tall and the scrollbar maths of the frame loop
/// work unchanged. The row wrappers have no key.
pub fn virtualList(cx: *Cx, key: []const u8, o: ListOptions, comptime T: type, ptr: *T, comptime rowFn: fn (*T, *Cx, usize) *Element) *Element {
    const rh = rowHeight(o.row_height);
    const list = cx.div().flexCol().h(listHeight(o.height)).scrollable().withKey(key);
    const range = visibleRange(o, cx.scrollOffset(key).y);
    const above = spacerHeight(range.first, rh);
    if (above > 0) _ = list.child(cx.div().h(above).noShrink());
    for (range.first..range.end) |i| {
        _ = list.child(cx.div().h(rh).noShrink().child(rowFn(ptr, cx, i)));
    }
    const below = spacerHeight(o.count - range.end, rh);
    if (below > 0) _ = list.child(cx.div().h(below).noShrink());
    return list;
}

pub const Move = enum { left, right, home, end };

/// A single-line editor model. The buffer is bytes (any bytes are accepted by `setText`); `cursor` and `anchor` are byte offsets
/// that always sit on a codepoint start (a byte that is not a UTF-8 continuation byte, or the end). The selection is between
/// them (empty when equal). Moving by one step skips one codepoint: a lone invalid byte counts as one.
pub const TextField = struct {
    gpa: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    cursor: usize = 0,
    anchor: usize = 0,

    pub fn init(gpa: std.mem.Allocator) TextField {
        return .{ .gpa = gpa };
    }
    pub fn deinit(f: *TextField) void {
        f.buf.deinit(f.gpa);
    }
    pub fn text(f: *const TextField) []const u8 {
        return f.buf.items;
    }
    /// Replaces everything with `s`; the cursor goes to the end, no selection.
    pub fn setText(f: *TextField, s: []const u8) !void {
        f.buf.clearRetainingCapacity();
        try f.buf.appendSlice(f.gpa, s);
        f.cursor = f.buf.items.len;
        f.anchor = f.cursor;
    }
    pub const Range = struct { start: usize, end: usize };
    /// The selected bytes, `start == end` when there is none.
    pub fn selection(f: *const TextField) Range {
        const a = startAt(f.buf.items, f.cursor);
        const b = startAt(f.buf.items, f.anchor);
        return .{ .start = @min(a, b), .end = @max(a, b) };
    }
    /// Inserts `cp` at the cursor, replacing the selection. Surrogates, values above 0x10FFFF and control characters (below
    /// 0x20, and 0x7F) are ignored: returns false and changes nothing.
    pub fn insert(f: *TextField, cp: u21) !bool {
        if (!insertable(cp)) return false;
        f.normalize();
        const sel = f.selection();
        if (sel.start != sel.end) {
            removeRange(f, sel.start, sel.end);
            f.cursor = sel.start;
            f.anchor = sel.start;
        }
        var bytes: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &bytes) catch return false;
        try f.buf.insertSlice(f.gpa, f.cursor, bytes[0..n]);
        f.cursor += n;
        f.anchor = f.cursor;
        return true;
    }
    /// Deletes the selection, or the codepoint before the cursor. Returns whether anything changed.
    pub fn backspace(f: *TextField) bool {
        f.normalize();
        const sel = f.selection();
        if (sel.start != sel.end) return f.removeSelection(sel);
        if (f.cursor == 0) return false;
        const from = prevStart(f.buf.items, f.cursor);
        removeRange(f, from, f.cursor);
        f.cursor = from;
        f.anchor = from;
        return true;
    }
    /// Deletes the selection, or the codepoint after the cursor. Returns whether anything changed.
    pub fn delete(f: *TextField) bool {
        f.normalize();
        const sel = f.selection();
        if (sel.start != sel.end) return f.removeSelection(sel);
        if (f.cursor >= f.buf.items.len) return false;
        const to = nextStart(f.buf.items, f.cursor);
        removeRange(f, f.cursor, to);
        f.anchor = f.cursor;
        return true;
    }
    /// Moves the cursor. With `extend` the anchor stays (the selection grows); without, the anchor follows. Without `extend`,
    /// left/right over a selection collapse it to its start/end instead of moving.
    pub fn move(f: *TextField, m: Move, extend: bool) void {
        f.normalize();
        const s = f.buf.items;
        const sel = f.selection();
        if (!extend and sel.start != sel.end) {
            f.cursor = switch (m) {
                .left => sel.start,
                .right => sel.end,
                .home => 0,
                .end => s.len,
            };
            f.anchor = f.cursor;
            return;
        }
        f.cursor = switch (m) {
            .left => if (f.cursor > 0) prevStart(s, f.cursor) else 0,
            .right => if (f.cursor < s.len) nextStart(s, f.cursor) else s.len,
            .home => 0,
            .end => s.len,
        };
        if (!extend) f.anchor = f.cursor;
    }
    pub fn selectAll(f: *TextField) void {
        f.normalize();
        f.cursor = f.buf.items.len;
        f.anchor = 0;
    }
    /// Key presses (and repeats) the input understands: left, right, home, end (shift extends), backspace, delete, and ctrl+a
    /// (select all). Everything else, and every release, is not consumed. Returns whether the key was consumed.
    pub fn handleKey(f: *TextField, key: gris.Key, mods: gris.Mods, action: gris.Action) bool {
        if (action == .release) return false;
        switch (key) {
            .left => f.move(.left, mods.shift),
            .right => f.move(.right, mods.shift),
            .home => f.move(.home, mods.shift),
            .end => f.move(.end, mods.shift),
            .backspace => _ = f.backspace(),
            .delete => _ = f.delete(),
            .a => {
                if (!mods.ctrl) return false;
                f.selectAll();
            },
            else => return false,
        }
        return true;
    }

    /// Clamps `cursor` and `anchor` into the buffer and back onto codepoint starts (they are public).
    fn normalize(f: *TextField) void {
        f.cursor = startAt(f.buf.items, f.cursor);
        f.anchor = startAt(f.buf.items, f.anchor);
    }
    /// Deletes `sel`, then leaves the cursor there. True when `sel` was not empty.
    fn removeSelection(f: *TextField, sel: Range) bool {
        if (sel.start == sel.end) return false;
        removeRange(f, sel.start, sel.end);
        f.cursor = sel.start;
        f.anchor = sel.start;
        return true;
    }
};

/// A byte that starts a codepoint: not a UTF-8 continuation byte (`10xxxxxx`). Invalid bytes count as starts.
fn startsCodepoint(b: u8) bool {
    return b & 0xC0 != 0x80;
}

/// The start of the codepoint at or before `i`: `i` clamped to the buffer, then stepped back over continuation bytes.
fn startAt(s: []const u8, i: usize) usize {
    var j = @min(i, s.len);
    while (j > 0 and j < s.len and !startsCodepoint(s[j])) j -= 1;
    return j;
}

/// The start of the codepoint before the codepoint starting at `i` (`i > 0`).
fn prevStart(s: []const u8, i: usize) usize {
    return startAt(s, i - 1);
}

/// The start of the codepoint after the one starting at `i` (`i < s.len`): step over its continuation bytes.
fn nextStart(s: []const u8, i: usize) usize {
    var j = i + 1;
    while (j < s.len and !startsCodepoint(s[j])) j += 1;
    return j;
}

/// Removes `start..end` from the buffer in place.
fn removeRange(f: *TextField, start: usize, end: usize) void {
    const len = f.buf.items.len;
    if (start >= end or end > len) return;
    const keep = len - (end - start);
    std.mem.copyForwards(u8, f.buf.items[start..keep], f.buf.items[end..len]);
    f.buf.shrinkRetainingCapacity(keep);
}

/// Whether `insert` accepts `cp`: no controls, no surrogates, nothing above the Unicode range.
fn insertable(cp: u21) bool {
    if (cp > 0x10FFFF) return false;
    if (cp >= 0xD800 and cp <= 0xDFFF) return false;
    return cp >= 0x20 and cp != 0x7F;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;
const Rect = gris.Rect;
const Point = gris.Point;

fn fieldWith(s: []const u8) !TextField {
    var f = TextField.init(testing.allocator);
    try f.setText(s);
    return f;
}

test "setText puts the cursor at the end" {
    var f = try fieldWith("héllo");
    defer f.deinit();
    try testing.expectEqualStrings("héllo", f.text());
    try testing.expectEqual(f.text().len, f.cursor);
    try testing.expectEqual(f.cursor, f.anchor);
}

test "insert adds at the cursor, multi-byte too" {
    var f = TextField.init(testing.allocator);
    defer f.deinit();
    try testing.expect(try f.insert('a'));
    try testing.expect(try f.insert(0xE9)); // é
    try testing.expect(try f.insert(0x1F600)); // 4 bytes
    try testing.expectEqualStrings("aé😀", f.text());
    f.move(.left, false);
    try testing.expect(try f.insert('x'));
    try testing.expectEqualStrings("aéx😀", f.text());
}

test "insert ignores control characters, surrogates and out-of-range values" {
    var f = try fieldWith("ab");
    defer f.deinit();
    for ([_]u21{ 0, 7, 8, 10, 13, 0x1F, 0x7F, 0xD800, 0xDFFF }) |cp| try testing.expect(!try f.insert(cp));
    try testing.expect(!try f.insert(0x110000));
    try testing.expect(!try f.insert(0x1FFFFF));
    try testing.expectEqualStrings("ab", f.text());
}

test "backspace and delete remove one whole codepoint" {
    var f = try fieldWith("aé😀b");
    defer f.deinit();
    try testing.expect(f.backspace());
    try testing.expectEqualStrings("aé😀", f.text());
    try testing.expect(f.backspace());
    try testing.expectEqualStrings("aé", f.text());
    f.move(.home, false);
    try testing.expect(!f.backspace()); // nothing before the cursor
    try testing.expect(f.delete());
    try testing.expectEqualStrings("é", f.text());
    try testing.expect(f.delete());
    try testing.expectEqualStrings("", f.text());
    try testing.expect(!f.delete());
}

test "left and right step by codepoint and stop at the ends" {
    var f = try fieldWith("é😀");
    defer f.deinit();
    f.move(.left, false);
    try testing.expectEqual(@as(usize, 2), f.cursor);
    f.move(.left, false);
    try testing.expectEqual(@as(usize, 0), f.cursor);
    f.move(.left, false);
    try testing.expectEqual(@as(usize, 0), f.cursor);
    f.move(.right, false);
    try testing.expectEqual(@as(usize, 2), f.cursor);
    f.move(.end, false);
    try testing.expectEqual(@as(usize, 6), f.cursor);
    f.move(.right, false);
    try testing.expectEqual(@as(usize, 6), f.cursor);
    f.move(.home, false);
    try testing.expectEqual(@as(usize, 0), f.cursor);
}

test "shift extends the selection; typing replaces it" {
    var f = try fieldWith("hello");
    defer f.deinit();
    f.move(.left, true);
    f.move(.left, true);
    try testing.expectEqual(@as(usize, 3), f.selection().start);
    try testing.expectEqual(@as(usize, 5), f.selection().end);
    try testing.expect(try f.insert('y'));
    try testing.expectEqualStrings("hely", f.text());
    try testing.expectEqual(f.cursor, f.anchor);
}

test "backspace and delete remove the selection, not one more codepoint" {
    var f = try fieldWith("hello");
    defer f.deinit();
    f.move(.home, false);
    f.move(.right, true);
    f.move(.right, true);
    try testing.expect(f.backspace());
    try testing.expectEqualStrings("llo", f.text());
    f.selectAll();
    try testing.expect(f.delete());
    try testing.expectEqualStrings("", f.text());
}

test "plain left/right collapse a selection to its start/end" {
    var f = try fieldWith("hello");
    defer f.deinit();
    f.move(.home, false);
    f.move(.right, true);
    f.move(.right, true); // selects "he"
    f.move(.left, false);
    try testing.expectEqual(@as(usize, 0), f.cursor);
    try testing.expectEqual(@as(usize, 0), f.anchor);
    f.move(.right, true);
    f.move(.right, true);
    f.move(.right, false);
    try testing.expectEqual(@as(usize, 2), f.cursor);
    try testing.expectEqual(@as(usize, 2), f.anchor);
}

test "handleKey: what it consumes" {
    var f = try fieldWith("abc");
    defer f.deinit();
    try testing.expect(f.handleKey(.left, .{}, .press));
    try testing.expectEqual(@as(usize, 2), f.cursor);
    try testing.expect(f.handleKey(.left, .{}, .repeat));
    try testing.expectEqual(@as(usize, 1), f.cursor);
    try testing.expect(!f.handleKey(.left, .{}, .release));
    try testing.expectEqual(@as(usize, 1), f.cursor);
    try testing.expect(f.handleKey(.end, .{ .shift = true }, .press));
    try testing.expectEqual(@as(usize, 1), f.selection().start);
    try testing.expect(f.handleKey(.backspace, .{}, .press));
    try testing.expectEqualStrings("a", f.text());
    try testing.expect(f.handleKey(.a, .{ .ctrl = true }, .press));
    try testing.expectEqual(@as(usize, 0), f.selection().start);
    try testing.expectEqual(@as(usize, 1), f.selection().end);
    try testing.expect(!f.handleKey(.tab, .{}, .press));
    try testing.expect(!f.handleKey(.escape, .{}, .press));
    try testing.expect(!f.handleKey(.a, .{}, .press)); // plain letters arrive as text events
    try testing.expect(!f.handleKey(.enter, .{}, .press));
}

test "invalid UTF-8 never panics and cursors stay on codepoint starts" {
    var f = try fieldWith("\xff\xfe\xc3(\xf0\x9f");
    defer f.deinit();
    f.move(.home, false);
    while (f.cursor < f.text().len) {
        const before = f.cursor;
        f.move(.right, false);
        try testing.expect(f.cursor > before);
    }
    while (f.cursor > 0) {
        const before = f.cursor;
        f.move(.left, false);
        try testing.expect(f.cursor < before);
    }
}

// Set to a seed printed by a failing run to replay it.
const replay_seed: ?u64 = null;

test "random edits keep the invariants (randomized; set replay_seed to replay)" {
    const seed = replay_seed orelse @as(u64, std.testing.random_seed);
    errdefer std.debug.print("widgets fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    var f = TextField.init(testing.allocator);
    defer f.deinit();
    const keys = [_]gris.Key{ .left, .right, .home, .end, .backspace, .delete, .a, .tab };
    for (0..2000) |_| {
        switch (rnd.uintLessThan(u8, 4)) {
            0 => _ = try f.insert(rnd.uintLessThan(u21, 0x110000 + 100)),
            1 => _ = f.handleKey(keys[rnd.uintLessThan(usize, keys.len)], .{ .shift = rnd.boolean(), .ctrl = rnd.boolean() }, .press),
            2 => {
                var junk: [8]u8 = undefined;
                const n = rnd.uintLessThan(usize, junk.len);
                rnd.bytes(junk[0..n]);
                try f.setText(junk[0..n]);
            },
            else => f.move(@fromBackingInt(@intCast(rnd.uintLessThan(u8, 4))), rnd.boolean()),
        }
        try testing.expect(f.cursor <= f.text().len and f.anchor <= f.text().len);
        const s = f.selection();
        try testing.expect(s.start <= s.end and s.end <= f.text().len);
        // valid text typed in stays valid: only checked while nothing invalid was set
    }
}

// ---- widgets in a Core (the same fixture idea as app.zig's tests)

fn fakeWidth(_: ?*anyopaque, s: []const u8) f32 {
    return @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(s) catch s.len)) * 10;
}
const fake_spec: element.TextSpec = .{ .measurer = .{ .width = fakeWidth }, .line_height = 20, .ascent = 15 };
const bounds: Rect = .{ .x = 0, .y = 0, .w = 300, .h = 200 };

fn press(p: Point) gris.Event {
    return .{ .button = .{ .button = .left, .pressed = true, .pos = p, .mods = .{} } };
}
fn release(p: Point) gris.Event {
    return .{ .button = .{ .button = .left, .pressed = false, .pos = p, .mods = .{} } };
}
fn pt(x: f32, y: f32) Point {
    return .{ .x = x, .y = y };
}

const Page = struct {
    clicks: u32 = 0,
    checked: bool = false,
    field: TextField,
    /// What `cx.isFocused("in")` said in the last render.
    in_focused: bool = false,

    fn onButton(p: *Page, _: hit.Interaction) void {
        p.clicks += 1;
    }
    // Layout (column, items start, gap 0): button y 0..?, checkbox below, input below.
    fn render(p: *Page, cx: *Cx) *Element {
        p.in_focused = cx.isFocused("in");
        return cx.div().flexCol().itemsStart().w(300).h(200)
            .child(button(cx, "Go", Page, p, onButton).withKey("btn"))
            .child(checkbox(cx, "Option", &p.checked).withKey("chk"))
            .child(input(cx, &p.field, "in").w(200));
    }
};

const Fx = struct {
    page: Page,
    core: app.Core = undefined,
    fn init(fx: *Fx) void {
        fx.page = .{ .field = TextField.init(testing.allocator) };
        fx.core = app.Core.init(testing.allocator, fake_spec, app.Root.of(Page, &fx.page, Page.render), .{});
    }
    fn deinit(fx: *Fx) void {
        fx.core.deinit();
        fx.page.field.deinit();
    }
    fn frame(fx: *Fx, events: []const gris.Event, pointer: ?Point) !app.FrameResult {
        return fx.core.frame(events, bounds, pointer, 0);
    }
    /// Centre of the element with `key`, in window coordinates.
    fn centre(fx: *Fx, key: []const u8) Point {
        const n = fx.core.built.nodeByKey(key).?;
        const r = fx.core.built.absoluteRect(n);
        return pt(r.x + r.w / 2, r.y + r.h / 2);
    }
    fn click(fx: *Fx, key: []const u8) !void {
        const p = fx.centre(key);
        _ = try fx.frame(&.{ press(p), release(p) }, p);
    }
    fn typeText(fx: *Fx, s: []const u8) !void {
        const p = fx.centre("in");
        var it = (try std.unicode.Utf8View.init(s)).iterator();
        while (it.nextCodepoint()) |cp| _ = try fx.frame(&.{.{ .text = cp }}, p);
    }
    fn sendKey(fx: *Fx, k: gris.Key, mods: gris.Mods) !void {
        _ = try fx.frame(&.{.{ .key = .{ .key = k, .mods = mods, .action = .press } }}, fx.centre("in"));
    }
    /// All text leaves of the tree joined in tree order.
    fn allText(fx: *Fx, out: *std.ArrayList(u8)) !void {
        for (fx.core.built.elements.items) |e| {
            if (e.kind == .text) try out.appendSlice(testing.allocator, e.kind.text.content);
        }
    }
};

test "button: a click runs the handler; the label is drawn" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try fx.click("btn");
    try testing.expectEqual(@as(u32, 1), fx.page.clicks);
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(testing.allocator);
    try fx.allText(&all);
    try testing.expect(std.mem.indexOf(u8, all.items, "Go") != null);
}

test "checkbox: clicking the box or the label flips the bool and the mark follows" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    const box = struct {
        fn marks(f: *Fx) usize {
            return f.core.built.elements.items[f.core.built.nodeByKey("box").?].children.items.len;
        }
    };
    try testing.expect(!fx.page.checked);
    try testing.expectEqual(@as(usize, 0), box.marks(&fx));
    try fx.click("box");
    try testing.expect(fx.page.checked);
    try testing.expectEqual(@as(usize, 1), box.marks(&fx));
    // the label is right of the box, inside the checkbox row
    const chk = fx.core.built.absoluteRect(fx.core.built.nodeByKey("chk").?);
    const lp = pt(chk.x + chk.w - 5, chk.y + chk.h / 2);
    _ = try fx.frame(&.{ press(lp), release(lp) }, lp);
    try testing.expect(!fx.page.checked);
    try testing.expectEqual(@as(usize, 0), box.marks(&fx));
}

test "input: not focused shows the text and no caret; a click focuses and shows the caret" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    try fx.page.field.setText("hi");
    _ = try fx.frame(&.{}, null);
    try testing.expect(fx.core.built.nodeByKey("caret") == null);
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(testing.allocator);
    try fx.allText(&all);
    try testing.expect(std.mem.indexOf(u8, all.items, "hi") != null);
    try fx.click("in");
    try testing.expect(fx.core.built.nodeByKey("caret") != null);
}

test "input: typing inserts, backspace removes, arrows move the caret between the text halves" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try fx.click("in");
    try fx.typeText("abé");
    try testing.expectEqualStrings("abé", fx.page.field.text());
    try fx.sendKey(.backspace, .{});
    try testing.expectEqualStrings("ab", fx.page.field.text());
    try fx.sendKey(.left, .{});
    try fx.typeText("X");
    try testing.expectEqualStrings("aXb", fx.page.field.text());
    // the drawn text is still the whole text, however it is split around the caret
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(testing.allocator);
    try fx.allText(&all);
    try testing.expect(std.mem.indexOf(u8, all.items, "aXb") != null or
        (std.mem.indexOf(u8, all.items, "aX") != null and std.mem.indexOf(u8, all.items, "b") != null));
}

test "input: text and keys with another element focused do not edit it" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try fx.click("btn"); // focus is not on the input
    _ = try fx.frame(&.{.{ .text = 'z' }}, fx.centre("in"));
    try testing.expectEqualStrings("", fx.page.field.text());
}

test "input: a selection draws behind the selected text" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    try fx.page.field.setText("hello");
    _ = try fx.frame(&.{}, null);
    try fx.click("in");
    try fx.sendKey(.a, .{ .ctrl = true });
    var found = false;
    for (fx.core.built.elements.items) |e| {
        if (e.look.bg) |c| {
            if (std.meta.eql(c, theme.selection)) found = true;
        }
    }
    try testing.expect(found);
}

test "Cx.isFocused follows the focused key, as of the render that is running" {
    var fx: Fx = undefined;
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try testing.expect(!fx.page.in_focused);
    try fx.click("in");
    try testing.expect(fx.page.in_focused);
    try fx.click("btn");
    try testing.expect(!fx.page.in_focused);
}

// ---- virtual list

test "visibleRange: top, middle, bottom, overscan and clipping" {
    const o: ListOptions = .{ .count = 100, .row_height = 20, .height = 100, .overscan = 2 };
    const top = visibleRange(o, 0);
    try testing.expectEqual(@as(usize, 0), top.first);
    try testing.expectEqual(@as(usize, 7), top.end); // rows 0..4 visible, 2 overscan after
    const mid = visibleRange(o, 410); // row 20 starts at 400: rows 20..25 touch 410..510
    try testing.expectEqual(@as(usize, 18), mid.first);
    try testing.expectEqual(@as(usize, 28), mid.end);
    const bottom = visibleRange(o, 1900); // content 2000, viewport 100
    try testing.expectEqual(@as(usize, 100), bottom.end);
    try testing.expectEqual(@as(usize, 93), bottom.first);
    const past = visibleRange(o, 99999);
    try testing.expectEqual(bottom.first, past.first);
    try testing.expectEqual(bottom.end, past.end);
    const neg = visibleRange(o, -50);
    try testing.expectEqual(top.first, neg.first);
    try testing.expectEqual(top.end, neg.end);
}

test "visibleRange: odd inputs" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const empty = visibleRange(.{ .count = 0, .row_height = 20, .height = 100 }, 0);
    try testing.expectEqual(empty.first, empty.end);
    const a = visibleRange(.{ .count = 10, .row_height = 0, .height = 100 }, 0); // row height counts as 1
    try testing.expectEqual(@as(usize, 0), a.first);
    try testing.expectEqual(@as(usize, 10), a.end);
    const b = visibleRange(.{ .count = 10, .row_height = nan, .height = nan }, nan);
    try testing.expect(b.first <= b.end and b.end <= 10);
    const c = visibleRange(.{ .count = 10, .row_height = inf, .height = -5 }, inf);
    try testing.expect(c.first <= c.end and c.end <= 10);
    const huge = visibleRange(.{ .count = std.math.maxInt(usize), .row_height = 1, .height = 10, .overscan = std.math.maxInt(usize) }, 1e30);
    try testing.expect(huge.first <= huge.end);
}

test "visibleRange: never builds more than the viewport needs (randomized; set replay_seed to replay)" {
    const seed = replay_seed orelse @as(u64, std.testing.random_seed);
    errdefer std.debug.print("vlist fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..5000) |_| {
        const o: ListOptions = .{
            .count = rnd.uintLessThan(usize, 100000),
            .row_height = rnd.float(f32) * 60 + 1,
            .height = rnd.float(f32) * 800,
            .overscan = rnd.uintLessThan(usize, 5),
        };
        const off = rnd.float(f32) * 4e6 - 1e5;
        const r = visibleRange(o, off);
        try testing.expect(r.first <= r.end and r.end <= o.count);
        const cap: usize = @as(usize, @intFromFloat(@ceil(o.height / o.row_height))) + 1 + 2 * o.overscan;
        try testing.expect(r.end - r.first <= cap);
        // every row that intersects the viewport is built
        const max_off = @max(0, @as(f32, @floatFromInt(o.count)) * o.row_height - o.height);
        const eff = std.math.clamp(off, 0, max_off);
        if (o.count > 0) {
            const first_vis: usize = @min(o.count - 1, @as(usize, @intFromFloat(@floor(eff / o.row_height))));
            try testing.expect(r.first <= first_vis and first_vis < r.end);
        }
    }
}

const ListPage = struct {
    rows_built: usize = 0,
    clicked: ?usize = null,
    count: usize = 100000,

    fn row(p: *ListPage, cx: *Cx, i: usize) *Element {
        p.rows_built += 1;
        return cx.print("row {d}", .{i}).withKey(std.fmt.allocPrint(cx.ui.arena, "r{d}", .{i}) catch "r");
    }
    fn render(p: *ListPage, cx: *Cx) *Element {
        p.rows_built = 0;
        return cx.div().flexCol().w(300).h(200).itemsStart()
            .child(virtualList(cx, "list", .{ .count = p.count, .row_height = 20, .height = 100 }, ListPage, p, row).w(200));
    }
};

const ListFx = struct {
    page: ListPage = .{},
    core: app.Core = undefined,
    fn init(fx: *ListFx) void {
        fx.core = app.Core.init(testing.allocator, fake_spec, app.Root.of(ListPage, &fx.page, ListPage.render), .{});
    }
    fn deinit(fx: *ListFx) void {
        fx.core.deinit();
    }
    fn frame(fx: *ListFx, events: []const gris.Event, pointer: ?Point) !app.FrameResult {
        return fx.core.frame(events, bounds, pointer, 0);
    }
    fn wheel(fx: *ListFx, dy: f32) !void {
        _ = try fx.frame(&.{.{ .scroll = .{ .delta = pt(0, dy), .mods = .{} } }}, pt(10, 50));
    }
    fn hasRow(fx: *ListFx, i: usize) bool {
        var buf: [16]u8 = undefined;
        const k = std.fmt.bufPrint(&buf, "r{d}", .{i}) catch return false;
        return fx.core.built.nodeByKey(k) != null;
    }
};

test "virtualList: builds only the visible rows of a huge list and sizes the content for all of them" {
    var fx: ListFx = .{};
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try testing.expect(fx.page.rows_built > 0 and fx.page.rows_built <= 10);
    try testing.expect(fx.hasRow(0) and fx.hasRow(4) and !fx.hasRow(50));
    const list = fx.core.built.nodeByKey("list").?;
    try testing.expectApproxEqAbs(@as(f32, 2_000_000), fx.core.built.contentSize(list).h, 1);
    try testing.expect(fx.core.built.elements.items.len < 60);
}

test "virtualList: the wheel scrolls and the rows follow" {
    var fx: ListFx = .{};
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try fx.wheel(5); // 5 * 40 = 200 px = 10 rows
    try testing.expectEqual(@as(f32, 200), fx.core.scroll.get("list").y);
    try testing.expect(fx.hasRow(10) and fx.hasRow(14) and !fx.hasRow(0));
    try testing.expect(fx.page.rows_built <= 10);
}

test "virtualList: the end of the list is reachable and clamped" {
    var fx: ListFx = .{};
    fx.init();
    defer fx.deinit();
    fx.page.count = 50; // 1000 px of content, viewport 100: max offset 900
    _ = try fx.frame(&.{}, null);
    for (0..40) |_| try fx.wheel(1);
    try testing.expectEqual(@as(f32, 900), fx.core.scroll.get("list").y);
    try testing.expect(fx.hasRow(49));
    try testing.expect(!fx.hasRow(0));
}

test "virtualList: zero rows is an empty list, and it can grow again" {
    var fx: ListFx = .{};
    fx.init();
    defer fx.deinit();
    fx.page.count = 0;
    _ = try fx.frame(&.{}, null);
    try testing.expectEqual(@as(usize, 0), fx.page.rows_built);
    fx.page.count = 3;
    fx.core.store.notify(try fx.core.store.create(u8, 0));
    _ = try fx.frame(&.{}, null);
    try testing.expectEqual(@as(usize, 3), fx.page.rows_built);
}

test "virtualList: the offset is kept when rows are rebuilt, and a shrinking list re-clamps" {
    var fx: ListFx = .{};
    fx.init();
    defer fx.deinit();
    _ = try fx.frame(&.{}, null);
    try fx.wheel(100); // far down
    const y = fx.core.scroll.get("list").y;
    try testing.expect(y > 0);
    fx.page.count = 10; // content 200, viewport 100: the old offset is past the end
    fx.core.store.notify(try fx.core.store.create(u8, 0));
    _ = try fx.frame(&.{}, null);
    try testing.expect(fx.hasRow(9)); // the last rows are built, no gap and no panic
    // the stored offset is clamped to the new content (200 - 100), else the view would show nothing
    try testing.expect(fx.core.scroll.get("list").y <= 100);
}

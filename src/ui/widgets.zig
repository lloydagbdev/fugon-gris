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
    _ = .{ cx, label, ptr, f };
    @panic("TODO");
}

/// A box and a label in a row. Clicking the box or the label flips `checked.*`. The box is an element with key "box": it has one
/// child (the check mark) when checked and none when not.
pub fn checkbox(cx: *Cx, label: []const u8, checked: *bool) *Element {
    _ = .{ cx, label, checked };
    @panic("TODO");
}

/// A single-line text input showing `field`, keyed `key`. Click focuses it; while focused, text events insert, keys go to
/// `TextField.handleKey`, and a caret element (key "caret") is shown at the cursor. A selection is drawn with `theme.selection`
/// behind the selected text. The text is drawn as up to three text leaves in a row (before, selected, after the cursor): no
/// measuring is needed. Nothing is drawn for an empty field except the caret (when focused) and the box.
pub fn input(cx: *Cx, field: *TextField, key: []const u8) *Element {
    _ = .{ cx, field, key };
    @panic("TODO");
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
        _ = .{ f, s };
        @panic("TODO");
    }
    pub const Range = struct { start: usize, end: usize };
    /// The selected bytes, `start == end` when there is none.
    pub fn selection(f: *const TextField) Range {
        _ = f;
        @panic("TODO");
    }
    /// Inserts `cp` at the cursor, replacing the selection. Surrogates, values above 0x10FFFF and control characters (below
    /// 0x20, and 0x7F) are ignored: returns false and changes nothing.
    pub fn insert(f: *TextField, cp: u21) !bool {
        _ = .{ f, cp };
        @panic("TODO");
    }
    /// Deletes the selection, or the codepoint before the cursor. Returns whether anything changed.
    pub fn backspace(f: *TextField) bool {
        _ = f;
        @panic("TODO");
    }
    /// Deletes the selection, or the codepoint after the cursor. Returns whether anything changed.
    pub fn delete(f: *TextField) bool {
        _ = f;
        @panic("TODO");
    }
    /// Moves the cursor. With `extend` the anchor stays (the selection grows); without, the anchor follows. Without `extend`,
    /// left/right over a selection collapse it to its start/end instead of moving.
    pub fn move(f: *TextField, m: Move, extend: bool) void {
        _ = .{ f, m, extend };
        @panic("TODO");
    }
    pub fn selectAll(f: *TextField) void {
        _ = f;
        @panic("TODO");
    }
    /// Key presses (and repeats) the input understands: left, right, home, end (shift extends), backspace, delete, and ctrl+a
    /// (select all). Everything else, and every release, is not consumed. Returns whether the key was consumed.
    pub fn handleKey(f: *TextField, key: gris.Key, mods: gris.Mods, action: gris.Action) bool {
        _ = .{ f, key, mods, action };
        @panic("TODO");
    }
};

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
    try testing.expectEqualStrings("helly", f.text());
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

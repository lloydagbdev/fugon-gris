//! A popup menu as a model: the items, which one is selected, where the popup sits and which item a
//! point is over. No drawing and no input source: the app draws it (it knows the font and the colours),
//! feeds it the keys and the pointer, and gets back the `id` of the item that was chosen. A menu is a
//! flat list; a program that wants "open with" lists one item per choice.
//!
//! An item is a label, an `id` the app understands, and whether it is enabled; a separator is a thin
//! line between groups. Disabled items and separators are skipped by the keys and cannot be chosen.
const std = @import("std");
const geom = @import("../../geom.zig");

const Rect = geom.Rect;
const Point = geom.Point;

/// The most items a menu holds; `add` past it returns false.
pub const max_items = 24;

/// One menu item: id, label, enabled flag, separator flag and shortcut hint.
pub const Item = struct {
    /// What the app does when this is chosen; any value (separators ignore it).
    id: u32 = 0,
    /// Borrowed: it must outlive the menu's use.
    label: []const u8 = "",
    enabled: bool = true,
    separator: bool = false,
    /// A hint drawn at the right edge, such as a shortcut. Borrowed.
    hint: []const u8 = "",
};

/// The sizes the app draws with, in logical pixels.
pub const Metrics = struct {
    /// The height of an item and of a separator.
    item_h: f32,
    sep_h: f32,
    /// The popup's width.
    width: f32,
};

/// What a click did.
pub const Click = union(enum) {
    /// An enabled item was chosen; the menu has closed.
    chosen: u32,
    /// A click on the popup that chose nothing (a separator or a disabled item): the menu stays.
    inside,
    /// A click outside the popup: the menu has closed, and the click is the app's to handle.
    outside,
};

/// A popup menu model: items, selection, placement and hit-testing.
pub const Menu = struct {
    items: [max_items]Item = undefined,
    len: usize = 0,
    /// Index of the selected item (keyboard or pointer), or null.
    selected: ?usize = null,
    is_open: bool = false,
    /// Where the popup was asked to appear (usually the pointer).
    origin: Point = .{ .x = 0, .y = 0 },

    /// Removes every item and closes the menu.
    pub fn clear(self: *Menu) void {
        self.len = 0;
        self.selected = null;
        self.is_open = false;
    }

    /// Appends an item; false if the menu is full.
    pub fn add(self: *Menu, item: Item) bool {
        if (self.len == max_items) return false;
        self.items[self.len] = item;
        self.len += 1;
        return true;
    }

    pub fn addSeparator(self: *Menu) bool {
        return self.add(.{ .separator = true });
    }

    /// Opens the menu at `at` with the first enabled item selected (none if there is none). Does
    /// nothing if there are no items.
    pub fn show(self: *Menu, at: Point) void {
        if (self.len == 0) return;
        self.origin = at;
        self.is_open = true;
        self.selected = self.firstSelectable();
    }

    pub fn hide(self: *Menu) void {
        self.is_open = false;
    }

    /// Moves the selection `delta` enabled items down (negative: up), skipping separators and disabled
    /// items and wrapping round. With nothing selected, down selects the first and up the last.
    pub fn move(self: *Menu, delta: i32) void {
        if (self.firstSelectable() == null) return;
        const steps: i64 = if (delta < 0) -@as(i64, delta) else @as(i64, delta);
        const forward = delta > 0;
        var n: i64 = 0;
        while (n < steps) : (n += 1) self.step(forward);
    }

    /// Chooses the selected item: returns its id and closes the menu; null (and the menu stays) if
    /// nothing is selected.
    pub fn activate(self: *Menu) ?u32 {
        if (!self.is_open) return null;
        const i = self.selected orelse return null;
        if (i >= self.len or !selectable(self.items[i])) return null;
        self.is_open = false;
        return self.items[i].id;
    }

    /// The popup's rectangle in `bounds` (the window): at `origin`, width `m.width`, as high as its
    /// items; moved left if it would pass the right edge, and above `origin` if it would pass the
    /// bottom edge and fits there (else against the bottom edge); never outside `bounds`.
    pub fn placement(self: *const Menu, m: Metrics, bounds: Rect) Rect {
        const w = m.width;
        const h = self.height(m);

        var x = self.origin.x;
        if (x + w > bounds.right()) x = bounds.right() - w;
        x = @max(x, bounds.x);

        var y = self.origin.y;
        if (y + h > bounds.bottom()) {
            if (self.origin.y - h >= bounds.y) {
                y = self.origin.y - h;
            } else {
                y = bounds.bottom() - h;
            }
        }
        y = @max(y, bounds.y);

        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// The rectangle of item `i`, inside `placement`.
    pub fn itemRect(self: *const Menu, m: Metrics, bounds: Rect, i: usize) Rect {
        const popup = self.placement(m, bounds);
        if (i >= self.len) return .{ .x = popup.x, .y = popup.y, .w = popup.w, .h = 0 };

        var y = popup.y;
        for (self.items[0..i]) |item| y += itemHeight(m, item);
        const h = itemHeight(m, self.items[i]);
        return .{ .x = popup.x, .y = y, .w = popup.w, .h = h };
    }

    /// The item under `p`; null outside the popup. A separator or a disabled item is returned (the
    /// caller checks `enabled`).
    pub fn itemAt(self: *const Menu, m: Metrics, bounds: Rect, p: Point) ?usize {
        for (0..self.len) |i| {
            const r = self.itemRect(m, bounds, i);
            if (r.contains(p.x, p.y)) return i;
        }
        return null;
    }

    /// The pointer moved to `p`: selects the enabled item under it (nothing changes over a separator,
    /// a disabled item or outside).
    pub fn hover(self: *Menu, m: Metrics, bounds: Rect, p: Point) void {
        const i = self.itemAt(m, bounds, p) orelse return;
        if (selectable(self.items[i])) self.selected = i;
    }

    /// A left click at `p`; see `Click`.
    pub fn click(self: *Menu, m: Metrics, bounds: Rect, p: Point) Click {
        if (!self.is_open) return .outside;
        const i = self.itemAt(m, bounds, p) orelse {
            self.hide();
            return .outside;
        };
        if (!selectable(self.items[i])) return .inside;
        self.selected = i;
        self.hide();
        return .{ .chosen = self.items[i].id };
    }

    /// The height of the whole popup: item heights plus separator heights.
    fn height(self: *const Menu, m: Metrics) f32 {
        var h: f32 = 0;
        for (self.items[0..self.len]) |item| h += itemHeight(m, item);
        return h;
    }

    /// The index of the first item the keys can land on, or null when none can.
    fn firstSelectable(self: *const Menu) ?usize {
        for (self.items[0..self.len], 0..) |item, i| {
            if (selectable(item)) return i;
        }
        return null;
    }

    /// Moves one selectable item forward or back, wrapping; from nothing selected it starts at the
    /// first or last.
    fn step(self: *Menu, forward: bool) void {
        const n = self.len;
        if (n == 0) return;
        if (self.selected) |cur| {
            if (cur < n) {
                var k: usize = 1;
                while (k <= n) : (k += 1) {
                    const i = if (forward) (cur + k) % n else (cur + n - k) % n;
                    if (selectable(self.items[i])) {
                        self.selected = i;
                        return;
                    }
                }
                return;
            }
        }
        var k: usize = 0;
        while (k < n) : (k += 1) {
            const i = if (forward) k else n - 1 - k;
            if (selectable(self.items[i])) {
                self.selected = i;
                return;
            }
        }
    }
};

/// Whether an item can be selected and chosen: not a separator and not disabled.
fn selectable(item: Item) bool {
    return !item.separator and item.enabled;
}

/// The height an item takes in the popup.
fn itemHeight(m: Metrics, item: Item) f32 {
    return if (item.separator) m.sep_h else m.item_h;
}

// ---- tests ----

const testing = std.testing;

const metrics: Metrics = .{ .item_h = 20, .sep_h = 6, .width = 120 };
const window: Rect = .{ .x = 0, .y = 0, .w = 400, .h = 300 };

fn sample() Menu {
    var m: Menu = .{};
    _ = m.add(.{ .id = 1, .label = "Open" });
    _ = m.add(.{ .id = 2, .label = "Open with", .enabled = false });
    _ = m.addSeparator();
    _ = m.add(.{ .id = 3, .label = "Rename" });
    _ = m.add(.{ .id = 4, .label = "Delete", .hint = "Del" });
    return m;
}

test "items are added up to the limit, and clear empties and closes" {
    var m: Menu = .{};
    for (0..max_items) |i| try testing.expect(m.add(.{ .id = @intCast(i), .label = "x" }));
    try testing.expect(!m.add(.{ .label = "one more" }));
    try testing.expectEqual(@as(usize, max_items), m.len);
    m.show(.{ .x = 1, .y = 1 });
    try testing.expect(m.is_open);
    m.clear();
    try testing.expectEqual(@as(usize, 0), m.len);
    try testing.expect(!m.is_open);
    m.show(.{ .x = 1, .y = 1 }); // nothing to show
    try testing.expect(!m.is_open);
}

test "showing selects the first enabled item; the keys skip what cannot be chosen and wrap" {
    var m = sample();
    m.show(.{ .x = 10, .y = 10 });
    try testing.expect(m.is_open);
    try testing.expectEqual(@as(?usize, 0), m.selected);
    m.move(1); // over the disabled item and the separator
    try testing.expectEqual(@as(?usize, 3), m.selected);
    m.move(1);
    try testing.expectEqual(@as(?usize, 4), m.selected);
    m.move(1); // wraps
    try testing.expectEqual(@as(?usize, 0), m.selected);
    m.move(-1);
    try testing.expectEqual(@as(?usize, 4), m.selected);
    m.move(-2);
    try testing.expectEqual(@as(?usize, 0), m.selected);
    var d: Menu = .{};
    _ = d.add(.{ .id = 1, .label = "off", .enabled = false });
    d.show(.{ .x = 0, .y = 0 });
    try testing.expectEqual(@as(?usize, null), d.selected); // nothing can be chosen
    try testing.expectEqual(@as(?u32, null), d.activate());
}

test "activate returns the id of the selected item and closes" {
    var m = sample();
    m.show(.{ .x = 10, .y = 10 });
    m.move(1);
    try testing.expectEqual(@as(?u32, 3), m.activate());
    try testing.expect(!m.is_open);
    try testing.expectEqual(@as(?u32, null), m.activate());
}

test "the popup sits at the pointer, and keeps inside the window" {
    var m = sample();
    const h = 20 + 20 + 6 + 20 + 20; // four items and a separator
    m.show(.{ .x = 50, .y = 60 });
    var r = m.placement(metrics, window);
    try testing.expectEqual(Rect{ .x = 50, .y = 60, .w = 120, .h = h }, r);
    m.show(.{ .x = 380, .y = 60 }); // past the right edge: moved left
    r = m.placement(metrics, window);
    try testing.expectEqual(@as(f32, 280), r.x);
    m.show(.{ .x = 50, .y = 290 }); // past the bottom edge: above the pointer
    r = m.placement(metrics, window);
    try testing.expectEqual(@as(f32, 290 - h), r.y);
    m.show(.{ .x = 50, .y = 40 });
    var tall: Rect = .{ .x = 0, .y = 0, .w = 400, .h = 100 };
    // too high to fit above or below: against the bottom edge, never above the window
    m.show(.{ .x = 50, .y = 40 });
    r = m.placement(metrics, tall);
    try testing.expect(r.y >= 0 and r.bottom() <= 100 + 0.001);
    tall.h = 50; // the window is smaller than the popup: it starts at the top
    r = m.placement(metrics, tall);
    try testing.expectEqual(@as(f32, 0), r.y);
}

test "items have rectangles, a point finds its item, and separators are thin" {
    var m = sample();
    m.show(.{ .x = 50, .y = 60 });
    const first = m.itemRect(metrics, window, 0);
    try testing.expectEqual(Rect{ .x = 50, .y = 60, .w = 120, .h = 20 }, first);
    const sep = m.itemRect(metrics, window, 2);
    try testing.expectEqual(@as(f32, 6), sep.h);
    try testing.expectEqual(@as(f32, 60 + 20 + 20), sep.y);
    try testing.expectEqual(@as(?usize, 0), m.itemAt(metrics, window, .{ .x = 60, .y = 70 }));
    // disabled items are found
    try testing.expectEqual(@as(?usize, 1), m.itemAt(metrics, window, .{ .x = 60, .y = 90 }));
    try testing.expectEqual(@as(?usize, 2), m.itemAt(metrics, window, .{ .x = 60, .y = 101 }));
    try testing.expectEqual(@as(?usize, 4), m.itemAt(metrics, window, .{ .x = 169, .y = 60 + 66 + 5 }));
    try testing.expectEqual(@as(?usize, null), m.itemAt(metrics, window, .{ .x = 49, .y = 70 }));
    // the right edge is outside
    try testing.expectEqual(@as(?usize, null), m.itemAt(metrics, window, .{ .x = 170, .y = 70 }));
    try testing.expectEqual(@as(?usize, null), m.itemAt(metrics, window, .{ .x = 60, .y = 59 }));
}

test "hover selects the enabled item under the pointer and ignores the rest" {
    var m = sample();
    m.show(.{ .x = 50, .y = 60 });
    m.hover(metrics, window, .{ .x = 60, .y = 60 + 46 + 5 }); // "Rename"
    try testing.expectEqual(@as(?usize, 3), m.selected);
    m.hover(metrics, window, .{ .x = 60, .y = 90 }); // the disabled one
    try testing.expectEqual(@as(?usize, 3), m.selected);
    m.hover(metrics, window, .{ .x = 5, .y = 5 }); // outside
    try testing.expectEqual(@as(?usize, 3), m.selected);
}

test "a click chooses an enabled item, does nothing on a disabled one, and closes outside" {
    var m = sample();
    m.show(.{ .x = 50, .y = 60 });
    const on_disabled = m.click(metrics, window, .{ .x = 60, .y = 90 });
    try testing.expect(on_disabled == .inside);
    try testing.expect(m.is_open);
    const on_sep = m.click(metrics, window, .{ .x = 60, .y = 101 });
    try testing.expect(on_sep == .inside);
    const chosen = m.click(metrics, window, .{ .x = 60, .y = 60 + 46 + 5 });
    try testing.expectEqual(@as(u32, 3), chosen.chosen);
    try testing.expect(!m.is_open);
    m.show(.{ .x = 50, .y = 60 });
    try testing.expect(m.click(metrics, window, .{ .x = 300, .y = 200 }) == .outside);
    try testing.expect(!m.is_open);
}

test "moving with nothing selected starts at the nearest end" {
    var m = sample();
    m.show(.{ .x = 50, .y = 60 });
    m.selected = null;
    m.move(1);
    try testing.expectEqual(@as(?usize, 0), m.selected);
    m.selected = null;
    m.move(-1);
    try testing.expectEqual(@as(?usize, 4), m.selected);
    m.selected = null;
    m.move(-2);
    try testing.expectEqual(@as(?usize, 3), m.selected);
    m.selected = null;
    m.move(0);
    try testing.expectEqual(@as(?usize, null), m.selected);
}

//! A left-button drag that carries something: a divider, a titlebar, a text selection. `begin` it on
//! the press, then call `step` once per frame; it says whether the pointer is still being held, is past
//! the slop circle, or has let go. Between frames `what` and `moved` are readable, so `draw` can show
//! the drag in progress.
//!
//! Travel is measured from the press (`Pointer.press_x/y`), not from the pointer's per-frame `moved` flag.
const std = @import("std");
const Pointer = @import("../../input/pointer.zig").Pointer;
const Point = @import("../../geom.zig").Point;

/// What one frame of a drag turned out to be.
pub fn Step(comptime T: type) type {
    return union(enum) {
        /// Nothing is being dragged.
        idle,
        /// The button is down and the pointer is still inside the slop circle.
        held: T,
        /// The button is down and the pointer has left the slop circle (it stays so for the rest of the
        /// drag).
        dragging: T,
        /// The button went up. `moved` says whether it was a drag or a click.
        dropped: struct { what: T, moved: bool },
        /// The button is no longer down but no release was seen (focus lost, say).
        cancelled: T,
    };
}

/// A left-button drag carrying a value of type `T`: begin it on the press, then call `step` once per
/// frame until it drops or cancels. Travel is measured from the press, not from the pointer's
/// per-frame motion.
pub fn Drag(comptime T: type) type {
    return struct {
        const Self = @This();

        what: ?T = null,
        /// The pointer has left the slop circle around the press.
        moved: bool = false,

        /// Starts a drag; call on the frame the button went down (`pointer.left.pressed`).
        pub fn begin(self: *Self, what: T) void {
            self.what = what;
            self.moved = false;
        }

        /// Drops it without a result (Escape).
        pub fn cancel(self: *Self) void {
            self.what = null;
            self.moved = false;
        }

        /// Whether a drag is in progress (begun and not yet dropped or cancelled).
        pub fn active(self: *const Self) bool {
            return self.what != null;
        }

        /// How far the pointer is from where the button went down.
        pub fn delta(p: Pointer) Point {
            return .{ .x = p.x - p.press_x, .y = p.y - p.press_y };
        }

        /// Call once per frame. `slop` is the travel from the press, in pixels, before the drag counts
        /// as moved.
        pub fn step(self: *Self, p: Pointer, slop: f32) Step(T) {
            const what = self.what orelse return .idle;
            if (!self.moved and @abs(p.x - p.press_x) + @abs(p.y - p.press_y) > slop) self.moved = true;
            if (p.left.released) {
                const moved = self.moved;
                self.cancel();
                return .{ .dropped = .{ .what = what, .moved = moved } };
            }
            if (!p.left.down) {
                self.cancel();
                return .{ .cancelled = what };
            }
            return if (self.moved) .{ .dragging = what } else .{ .held = what };
        }
    };
}

test "a drag is held inside the slop circle, then dragging, then dropped" {
    var d: Drag(u8) = .{};
    var p: Pointer = .{};
    try std.testing.expect(d.step(p, 4) == .idle);

    p.press_x = 10;
    p.press_y = 10;
    p.x = 10;
    p.y = 10;
    p.left = .{ .down = true, .pressed = true };
    d.begin(7);
    try std.testing.expectEqual(@as(u8, 7), d.step(p, 4).held);

    p.left = .{ .down = true };
    p.x = 12;
    try std.testing.expectEqual(@as(u8, 7), d.step(p, 4).held);
    p.x = 20;
    try std.testing.expectEqual(@as(u8, 7), d.step(p, 4).dragging);
    p.x = 11; // coming back does not undo it
    try std.testing.expectEqual(@as(u8, 7), d.step(p, 4).dragging);

    p.left = .{ .released = true };
    const done = d.step(p, 4).dropped;
    try std.testing.expectEqual(@as(u8, 7), done.what);
    try std.testing.expect(done.moved);
    try std.testing.expect(!d.active());
    try std.testing.expect(d.step(p, 4) == .idle);
}

test "a release inside the slop circle is a click, and a lost button cancels" {
    var d: Drag(u8) = .{};
    var p: Pointer = .{ .x = 5, .y = 5, .press_x = 5, .press_y = 5 };
    d.begin(1);
    p.left = .{ .released = true };
    try std.testing.expect(!d.step(p, 4).dropped.moved);

    d.begin(2);
    p.left = .{};
    try std.testing.expectEqual(@as(u8, 2), d.step(p, 4).cancelled);
    try std.testing.expect(!d.active());
}

test "a press on the frame the pointer arrived is not a drag until it travels" {
    var d: Drag(u8) = .{};
    var p: Pointer = .{};
    p.beginFrame();
    p.moveTo(10, 10);
    p.applyButton(.left, true, 10, 10, 0);
    d.begin(1);
    try std.testing.expect(p.moved); // raw motion says moved ...
    try std.testing.expectEqual(@as(u8, 1), d.step(p, 4).held); // ... the drag does not
}

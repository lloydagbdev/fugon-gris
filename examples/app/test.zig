//! A headless test: clicks and keys reach the app without a window.
const std = @import("std");
const gris = @import("gris");

const App = struct {
    clicks: u32 = 0,

    pub fn input(app: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| {
                if (k.key == .escape and k.action == .press) cx.quit();
            },
            .button => |b| {
                if (b.button != .left or !b.pressed) return;
                if (buttonRect(cx.width, cx.height).contains(b.x, b.y)) app.clicks += 1;
            },
            else => {},
        }
    }

    pub fn draw(_: *const App, _: *const gris.Frame, _: *gris.Canvas) void {}
};

fn buttonRect(w: f32, h: f32) gris.Rect {
    return (gris.Rect{ .w = w, .h = h }).centered(160, 48);
}

test "a click on the button counts, a click outside does not" {
    var app: App = .{};
    var d = try gris.testing.Driver(App).init(&app, 320, 200);
    defer d.deinit();

    const center = buttonRect(320, 200).center();
    d.click(center.x, center.y); // inside
    try std.testing.expectEqual(@as(u32, 1), app.clicks);

    d.click(10, 10); // outside
    try std.testing.expectEqual(@as(u32, 1), app.clicks);

    d.key(.escape, .{});
    d.step();
    try std.testing.expect(d.cx().quit_requested);
}

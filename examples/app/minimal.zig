//! The smallest `gris` app: one window, one colour, Esc quits.
const std = @import("std");
const gris = @import("gris");

const App = struct {
    pub fn input(_: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| {
                if (k.key == .escape and k.action == .press) cx.quit();
            },
            else => {},
        }
    }

    pub fn draw(_: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        c.rect(g.body, .{ .fill = g.theme.background });
    }
};

/// Runs the minimal example.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try gris.run(App, &app, init, .{
        .title = "minimal",
        .width = 480,
        .height = 320,
        .max_frames = gris.debug.framesArg(init.minimal.args, init.gpa),
    });
}

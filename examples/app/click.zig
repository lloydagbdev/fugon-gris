//! A clickable button: one rectangle, hit-testing in `input`, hover in `draw`.
const std = @import("std");
const gris = @import("gris");

const App = struct {
    hits: u32 = 0,

    pub fn input(app: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| {
                if (k.key == .escape and k.action == .press) cx.quit();
            },
            .button => |btn| {
                if (btn.button != .left or !btn.pressed) return;
                if (buttonRect(cx.width, cx.height).contains(btn.x, btn.y)) {
                    app.hits += 1;
                    cx.requestRedraw();
                }
            },
            else => {},
        }
    }

    pub fn draw(app: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        const t = g.theme;
        const r = buttonRect(g.body.w, g.body.h);
        const hover = r.contains(g.pointer.x, g.pointer.y);

        c.pushClip(g.body);
        c.rect(g.body, .{ .fill = t.background });
        c.rect(r, .{ .fill = if (hover) t.accent else t.panel, .stroke = t.border, .radius = 8 });

        var buf: [64]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, "clicked {d}", .{app.hits}) catch "";
        c.pushClip(r);
        c.textIn(
            g.fonts.sans,
            label,
            r,
            .{ .h = .center, .v = .center },
            if (hover) t.background else t.text,
        );
        c.popClip();

        const footer = g.body.pad(0, 0, 0, 8).placed(g.body.w, 24, .start, .end);
        c.pushClip(footer);
        c.textIn(g.fonts.sans, "Esc quits", footer, .{ .h = .center, .v = .center }, t.text_dim);
        c.popClip();
        c.popClip();
    }
};

/// The button's rectangle: centered, 160 x 48 logical pixels.
fn buttonRect(w: f32, h: f32) gris.Rect {
    return (gris.Rect{ .w = w, .h = h }).centered(160, 48);
}

/// Runs the click example.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try gris.run(App, &app, init, .{
        .title = "click",
        .width = 480,
        .height = 320,
        .max_frames = gris.debug.framesArg(init.minimal.args, init.gpa),
    });
}

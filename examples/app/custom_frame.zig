//! A window with custom decoration: the app draws the title bar, controls and border with `gris.chrome`.
//!
//! `Config.frame = .custom` asks for a frameless window. The bar's controls act through
//! `Titlebar.step`; the app reserves the small status chip so it is a widget, not a drag area, and
//! draws the border last.
const std = @import("std");
const gris = @import("gris");

const App = struct {
    bar: gris.chrome.Titlebar = .{ .style = .{ .separator = true } },
    /// The bar's height this frame: 0 when the system frame is in use.
    bar_h: f32 = 0,
    /// The custom chip on the bar, in window coordinates.
    chip: gris.Rect = .{},
    live: bool = true,
    clicks: u32 = 0,

    pub fn input(app: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| {
                if (k.key == .escape and k.action == .press) cx.quit();
            },
            .button => |b| {
                if (b.button != .left or !b.pressed) return;
                if (app.bar_h > 0 and app.chip.contains(b.x, b.y)) {
                    app.live = !app.live;
                    cx.requestRedraw();
                } else if (contentRect(cx.width, cx.height, app.bar_h).contains(b.x, b.y)) {
                    app.clicks += 1;
                    cx.requestRedraw();
                }
            },
            else => {},
        }
    }

    pub fn update(app: *App, cx: *gris.Context) void {
        app.bar_h = app.bar.height(cx);
        if (app.bar_h > 0) {
            // Reserve the chip before `step`, so the pointer reaches the widget instead of the drag area.
            const l = gris.chrome.layout(cx.width, app.bar.style.height, cx.isMaximized());
            app.chip = chipRect(l);
            _ = app.bar.reserve(app.chip);
        } else {
            app.chip = .{};
        }
        if (app.bar.step(cx) == .close) cx.quit();
    }

    pub fn draw(app: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        const t = g.theme;
        c.rect(g.body, .{ .fill = t.background });

        // Everything below the bar belongs to the app.
        const content = g.body.pad(0, app.bar_h, 0, 0);
        c.pushClip(content);

        const card = content.inset(24);
        c.rect(card, .{ .fill = t.panel, .stroke = t.border, .radius = 10 });

        var rows = card;
        rows.skipTop(24);
        const title = rows.takeTop(24);
        rows.skipTop(8);
        const hint = rows.takeTop(24);

        c.pushClip(title);
        c.textIn(g.fonts.sans, "Custom window decoration", title, .{
            .h = .center,
            .v = .center,
        }, t.text);
        c.popClip();

        var buf: [160]u8 = undefined;
        const line = std.fmt.bufPrint(
            &buf,
            "clicks: {d}   drag the bar to move · double-click to maximize",
            .{app.clicks},
        ) catch "";
        c.pushClip(hint);
        c.textIn(g.fonts.sans, line, hint, .{ .h = .center, .v = .center }, t.text_dim);
        c.popClip();
        c.popClip();

        if (app.bar_h > 0) {
            app.bar.draw(c, t, g.fonts.sans, "fgn: custom frame");

            // The reserved chip: the app paints it, the bar only keeps it out of the drag area.
            const chip_text = if (app.live) "live" else "paused";
            c.rect(app.chip, .{
                .fill = if (app.live) t.success else t.panel_hover,
                .radius = app.chip.h / 2,
            });
            c.pushClip(app.chip);
            c.textIn(
                g.fonts.sans,
                chip_text,
                app.chip,
                .{ .h = .center, .v = .center },
                if (app.live) t.background else t.text_dim,
            );
            c.popClip();

            // Last, over everything: the hairline around a frameless window.
            app.bar.drawBorder(c, t, g.body);
        }
    }
};

fn contentRect(w: f32, h: f32, bar_h: f32) gris.Rect {
    return (gris.Rect{ .w = w, .h = h }).pad(0, bar_h, 0, 0);
}

fn chipRect(l: gris.chrome.Layout) gris.Rect {
    const inner = l.caption.insetXY(10, 5);
    return inner.placed(72, inner.h, .start, .start);
}

/// Runs the custom decoration example.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try gris.run(App, &app, init, .{
        .title = "custom decoration",
        .width = 720,
        .height = 480,
        .frame = .custom,
        .max_frames = gris.debug.framesArg(init.minimal.args, init.gpa),
    });
}
